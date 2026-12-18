# Sending an image from the phone to a session (request 6)

Researched 2026-11-10 against Claude Code 2.1.319 and herdr 0.9.1, on throwaway sessions in
`~/code/web-shop` started in manual mode, the way the backend starts them. Test images had text
drawn on them, so Claude could only answer by actually looking. The backend side is built as
proposed below (2026-11-10, branch `backend-images`); the app side is not.

## How an image reaches Claude

**A file path in the prompt works.** herdr types text, so the image has to be on the PC first. Given
"What text is in this image? /path/probe.png", Claude calls `Read` on the path, sees the image and
answers ("OTTER 7351, yellow on purple"). Typing the path does not turn it into an `[Image #1]`
attachment the way dragging a file into the terminal does; it stays plain text, and the `Read` call
does the work. That is fine: the result is the same.

| Format | Result |
|---|---|
| PNG | Read |
| JPEG, also 4032×3024 and 6 MB | Read (`Read` scales it down itself) |
| HEIC (what the iPhone camera saves) | **Not supported**: "the Read tool doesn't support HEIC" |

So the app converts HEIC to JPEG before upload. Screenshots are already PNG.

## The permission prompt

**In manual mode, reading a file outside the project folder asks first:**

```
 Read file
╌╌╌╌╌
 Read(/…/uploads/abc.png)
╌╌╌╌╌
 Do you want to proceed?
 ❯ 1. Yes
   2. Yes, allow reading from /…/uploads during this session
   3. No
```

Option 2 makes later images in that session read without asking. The phone can answer this prompt
like any other, but `parse_pending` doesn't know "Read file" yet, so `tool` and `subject` are null
and the app falls back to the raw screen. Adding it (`tool: Read`, `subject`: the path) is part of
the build.

**A read-only rule for the uploads folder removes the prompt, and nothing else.** Started with
`--permission-mode manual --allowedTools "Read(//run/user/1000/pocketfold/uploads/**)"` (`//` marks
an absolute path), a session read an image there with no prompt, and still asked before reading an
image in another folder. This is narrower than `--add-dir`, which also removes the prompt but makes
the folder a working directory: edits there would then be allowed in accept-edits mode. New sessions
from the phone get the rule in their start arguments. Sessions started on the PC don't, and ask
once ("Yes, allow reading from … during this session").

The same rule could go in `~/.claude/settings.json` to cover sessions started on the PC too. Not
proposed: the user prefers not to widen the global config.

Saving uploads inside the project folder would also avoid the prompt, but would leave files in the
user's repos. Not proposed.

## What the chat shows

The transcript records the image inside the `Read` tool result (`{"type":"image","source":{"type":
"base64","media_type":"image/png",…}}`). The API already turns that into a tool result with the text
`[image]`, so the phone shows the user's prompt (with the path), a Read call, `[image]` and Claude's
answer. The picture itself isn't shown; that would need an endpoint that serves the image, and is
left out.

## Design (backend built)

**Backend**

- `POST /v0/agents/{id}/images`: the raw image as the body, `Content-Type` `image/png`, `image/jpeg`,
  `image/gif` or `image/webp`. The backend checks the file's first bytes match the type, caps it at
  10 MB (this route only; prompts keep the 128 KiB body limit) and saves it as
  `$XDG_RUNTIME_DIR/pocketfold/uploads/<random id>.<ext>`, readable by the user only. Returns `{id}`.
  `$XDG_RUNTIME_DIR` (`/run/user/1000`) is a RAM disk private to the user (3.1 GB, mode 700): uploads
  never reach the SSD and are gone after a reboot or logout.
- `POST /v0/agents/{id}/prompt {text, images?: [id]}`: the backend appends the saved paths to the
  text, so the phone never sends or sees a path. Unknown ids are a 400. Text may be empty when there
  are images.
- Same for the first prompt of `POST /v0/agents`.
- New sessions start with the read-only rule above, so they read images without asking.
- An upload is deleted once Claude has read it (the transcript shows a `Read` result for its path),
  when its session closes, and after 24 hours at the latest. The folder is capped at 100 MB, oldest
  first, and emptied when the backend starts.
- Claude Code keeps its own copy: the image is stored in the session transcript under
  `~/.claude/projects/`, like any image pasted into Claude Code. That is Claude Code's history, removed
  with the transcript (`cleanupPeriodDays`, 30 days by default), not something the backend manages.
- `parse_pending` learns "Read file".
- Logs keep their rule: no image content, and no paths beyond the id.

**App**

- A photo button in the composer: pick from Photos or Files. HEIC becomes JPEG, and anything over
  about 2000 px on the long side is scaled down before upload (Claude scales down anyway, so this
  only saves time on mobile data).
- Upload first, then send the prompt with the ids. Show a thumbnail in the composer until sent.
- In the chat, a user message's upload path can show as an "image" chip instead of the long path.

## Tested on the built backend (2026-11-10)

On a second backend instance, against real sessions in Setup:

- A session started from the phone with an image read it without asking ("OTTER 7351") and the
  file was deleted about 10 s later. A prompt with only an image (a 6 MB photo) was answered the same.
- An image Claude was told not to open stayed until its session was closed, then went within 30 s.
- A session started like one on the PC, without the rule, stopped at the Read prompt; `/pending`
  gave `tool: Read` and the path as `subject`. Answering "1" through `/respond` let Claude read it,
  and the file went about 7 s later.
- A PNG sent as `image/jpeg`, a HEIC file and an unknown id were refused with 400.

The prompt Claude gets is the text followed by `(Image: <path>)`, or `Image: <path>` alone. The
chat on the phone shows that text as is.

One backend per machine: a backend empties the upload folder when it starts, so a second instance
(such as a test on another port) deletes the first one's unsent images.

## Risks

- An image is content the phone sends to the PC's disk. The type check, size cap, random file names
  and the fixed folder keep that narrow: the phone never chooses a path.
- Claude reads the image as part of its turn, so text in an image is as much an instruction as a
  typed prompt. That is the same trust as typing, from the same allowed login.
