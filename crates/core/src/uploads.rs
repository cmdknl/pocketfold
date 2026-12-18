//! Images sent from the phone, kept until Claude has read them.
//!
//! They live in one folder the backend owns, under `$XDG_RUNTIME_DIR` (a RAM disk), with random
//! names: the phone never picks a path. Sessions started from the phone may read that folder
//! without asking, so nothing else may be written there.

use std::collections::HashMap;
use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

use pocket_api::AgentId;

use crate::{Result, ServiceError};

/// Largest image accepted.
pub const MAX_IMAGE_BYTES: usize = 10 * 1024 * 1024;
/// Most images in one prompt.
pub const MAX_IMAGES_PER_PROMPT: usize = 5;
/// The folder never holds more than this; the oldest uploads go first.
const MAX_TOTAL_BYTES: u64 = 100 * 1024 * 1024;
/// An upload that was never sent with a prompt.
const UNSENT_TTL: Duration = Duration::from_secs(60 * 60);
/// An upload that was sent but not (yet) read.
const SENT_TTL: Duration = Duration::from_secs(24 * 60 * 60);

pub struct Uploads {
    dir: PathBuf,
    files: Mutex<HashMap<String, Upload>>,
    saved: AtomicU64,
}

struct Upload {
    path: PathBuf,
    size: u64,
    created: Instant,
    /// Save order, for evicting the oldest.
    seq: u64,
    /// The session it was sent to.
    agent: Option<AgentId>,
}

/// What [`Uploads::sweep`] needs to know about one sent upload.
pub struct SentUpload<'a> {
    pub path: &'a Path,
    pub agent: &'a str,
}

impl Uploads {
    /// Creates the folder (user-only) and empties it: uploads don't survive a restart.
    pub fn open(dir: PathBuf) -> io::Result<Self> {
        fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(&dir)?;
        for entry in fs::read_dir(&dir)? {
            let path = entry?.path();
            if path.is_file() {
                fs::remove_file(path)?;
            }
        }
        Ok(Self {
            dir,
            files: Mutex::new(HashMap::new()),
            saved: AtomicU64::new(0),
        })
    }

    pub fn dir(&self) -> &Path {
        &self.dir
    }

    /// Stores an image. `content_type` must match what the bytes are.
    pub fn save(&self, content_type: &str, bytes: &[u8]) -> Result<String> {
        if bytes.len() > MAX_IMAGE_BYTES {
            return Err(ServiceError::BadRequest(format!(
                "images must be at most {} MB",
                MAX_IMAGE_BYTES / (1024 * 1024)
            )));
        }
        let ext = sniff(bytes)
            .ok_or_else(|| ServiceError::BadRequest("not a PNG, JPEG, GIF or WebP image".into()))?;
        let declared = content_type.split(';').next().unwrap_or_default().trim();
        if mime(ext) != declared {
            return Err(ServiceError::BadRequest(format!(
                "content type is {declared}, but the image is {}",
                mime(ext)
            )));
        }
        let id = random_id()?;
        let path = self.dir.join(format!("{id}.{ext}"));
        let size = bytes.len() as u64;

        let mut files = self.files.lock().map_err(|_| poisoned())?;
        self.make_room(&mut files, size);
        let written = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&path)
            .and_then(|mut f| f.write_all(bytes));
        if let Err(e) = written {
            let _ = fs::remove_file(&path);
            return Err(ServiceError::Upstream(format!(
                "saving an image failed: {e}"
            )));
        }
        files.insert(
            id.clone(),
            Upload {
                path,
                size,
                created: Instant::now(),
                seq: self.saved.fetch_add(1, Ordering::Relaxed),
                agent: None,
            },
        );
        Ok(id)
    }

    /// The paths of `ids`, for a prompt to `agent` (`None`: a session that doesn't exist yet).
    /// An image can go to one session only.
    pub fn paths(&self, ids: &[String], agent: Option<&str>) -> Result<Vec<PathBuf>> {
        let files = self.files.lock().map_err(|_| poisoned())?;
        ids.iter()
            .map(|id| {
                let upload = files
                    .get(id)
                    .ok_or_else(|| ServiceError::BadRequest(format!("unknown image {id}")))?;
                match (&upload.agent, agent) {
                    (None, _) => Ok(upload.path.clone()),
                    (Some(owner), Some(agent)) if owner == agent => Ok(upload.path.clone()),
                    _ => Err(ServiceError::BadRequest(format!(
                        "image {id} was sent to another session"
                    ))),
                }
            })
            .collect()
    }

    /// Marks `ids` as sent to `agent`.
    pub fn sent(&self, ids: &[String], agent: &str) {
        let Ok(mut files) = self.files.lock() else {
            return;
        };
        for id in ids {
            if let Some(upload) = files.get_mut(id) {
                upload.agent = Some(agent.to_owned());
            }
        }
    }

    /// Deletes expired uploads, and sent ones that `keep` says are done with.
    pub fn sweep(&self, mut keep: impl FnMut(SentUpload<'_>) -> bool) {
        let Ok(mut files) = self.files.lock() else {
            return;
        };
        files.retain(|_, upload| {
            let age = upload.created.elapsed();
            let retain = match &upload.agent {
                None => age < UNSENT_TTL,
                Some(agent) => {
                    age < SENT_TTL
                        && keep(SentUpload {
                            path: &upload.path,
                            agent,
                        })
                }
            };
            if !retain {
                remove(&upload.path);
            }
            retain
        });
    }

    /// Deletes the oldest uploads until `incoming` more bytes fit under the cap.
    fn make_room(&self, files: &mut HashMap<String, Upload>, incoming: u64) {
        let mut total: u64 = files.values().map(|u| u.size).sum();
        while total + incoming > MAX_TOTAL_BYTES {
            let Some(oldest) = files
                .iter()
                .min_by_key(|(_, u)| u.seq)
                .map(|(id, _)| id.clone())
            else {
                break;
            };
            if let Some(upload) = files.remove(&oldest) {
                remove(&upload.path);
                total -= upload.size;
            }
        }
    }
}

/// The file type from its first bytes.
fn sniff(bytes: &[u8]) -> Option<&'static str> {
    if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some("png")
    } else if bytes.starts_with(&[0xff, 0xd8, 0xff]) {
        Some("jpg")
    } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        Some("gif")
    } else if bytes.len() >= 12 && &bytes[..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        Some("webp")
    } else {
        None
    }
}

fn mime(ext: &str) -> &'static str {
    match ext {
        "png" => "image/png",
        "jpg" => "image/jpeg",
        "gif" => "image/gif",
        _ => "image/webp",
    }
}

fn random_id() -> Result<String> {
    let mut bytes = [0u8; 16];
    getrandom::fill(&mut bytes).map_err(|e| ServiceError::Upstream(e.to_string()))?;
    Ok(bytes.iter().map(|b| format!("{b:02x}")).collect())
}

fn remove(path: &Path) {
    if let Err(e) = fs::remove_file(path)
        && e.kind() != io::ErrorKind::NotFound
    {
        tracing::warn!(error = %e, "deleting an image failed");
    }
}

fn poisoned() -> ServiceError {
    ServiceError::Upstream("upload lock poisoned".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    const PNG: &[u8] = b"\x89PNG\r\n\x1a\nrest";

    fn uploads() -> (tempfile::TempDir, Uploads) {
        let dir = tempfile::tempdir().expect("tempdir");
        let uploads = Uploads::open(dir.path().join("uploads")).expect("open");
        (dir, uploads)
    }

    #[test]
    fn opening_empties_the_folder_and_keeps_it_private() {
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("uploads");
        fs::create_dir(&path).expect("mkdir");
        fs::write(path.join("old.png"), PNG).expect("write");
        let uploads = Uploads::open(path.clone()).expect("open");
        assert_eq!(fs::read_dir(&path).expect("read").count(), 0);
        let id = uploads.save("image/png", PNG).expect("save");
        let file = path.join(format!("{id}.png"));
        use std::os::unix::fs::PermissionsExt;
        let mode = fs::metadata(&file).expect("meta").permissions().mode();
        assert_eq!(mode & 0o777, 0o600);
    }

    #[test]
    fn only_images_of_the_declared_type() {
        let (_dir, uploads) = uploads();
        assert!(uploads.save("image/png", PNG).is_ok());
        assert!(uploads.save("image/png; charset=x", PNG).is_ok());
        assert!(
            uploads
                .save("image/jpeg", &[0xff, 0xd8, 0xff, 0xe0])
                .is_ok()
        );
        assert!(uploads.save("image/jpeg", PNG).is_err());
        assert!(uploads.save("image/png", b"<svg/>").is_err());
        assert!(uploads.save("image/heic", b"\0\0\0\x18ftypheic").is_err());
        let webp = b"RIFF\0\0\0\0WEBPVP8 ";
        assert!(uploads.save("image/webp", webp).is_ok());
    }

    #[test]
    fn an_image_goes_to_one_session() {
        let (_dir, uploads) = uploads();
        let id = uploads.save("image/png", PNG).expect("save");
        let ids = [id.clone()];
        let paths = uploads.paths(&ids, Some("a")).expect("paths");
        assert!(paths[0].ends_with(format!("{id}.png")));
        uploads.sent(&ids, "a");
        assert!(uploads.paths(&ids, Some("a")).is_ok());
        assert!(uploads.paths(&ids, Some("b")).is_err());
        assert!(uploads.paths(&ids, None).is_err());
        assert!(uploads.paths(&["nope".into()], Some("a")).is_err());
    }

    #[test]
    fn sweeping_deletes_what_the_caller_is_done_with() {
        let (_dir, uploads) = uploads();
        let read = uploads.save("image/png", PNG).expect("save");
        let unread = uploads.save("image/png", PNG).expect("save");
        let unsent = uploads.save("image/png", PNG).expect("save");
        uploads.sent(std::slice::from_ref(&read), "a");
        uploads.sent(std::slice::from_ref(&unread), "a");
        let read_path = uploads
            .paths(std::slice::from_ref(&read), Some("a"))
            .expect("p")[0]
            .clone();
        uploads.sweep(|u| u.path != read_path);
        assert!(!read_path.exists());
        assert!(uploads.paths(&[read], Some("a")).is_err());
        assert!(uploads.paths(&[unread], Some("a")).is_ok());
        assert!(uploads.paths(&[unsent], None).is_ok());
    }

    #[test]
    fn the_folder_stays_under_its_cap() {
        let (dir, uploads) = uploads();
        let mut big = PNG.to_vec();
        big.resize(MAX_IMAGE_BYTES, 0);
        let first = uploads.save("image/png", &big).expect("save");
        for _ in 0..10 {
            uploads.save("image/png", &big).expect("save");
        }
        assert!(uploads.paths(&[first], None).is_err());
        let total: u64 = fs::read_dir(dir.path().join("uploads"))
            .expect("read")
            .map(|e| e.expect("entry").metadata().expect("meta").len())
            .sum();
        assert!(total <= MAX_TOTAL_BYTES);
        let mut too_big = big;
        too_big.push(0);
        assert!(uploads.save("image/png", &too_big).is_err());
    }
}
