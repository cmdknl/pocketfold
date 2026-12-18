//! Gitleaks-style secret redaction. Errs on the side of redacting obvious credentials
//! while leaving ordinary prose and code readable.

use std::borrow::Cow;
use std::sync::LazyLock;

use regex::{Captures, Regex};

const MASK: &str = "[REDACTED]";

struct Rule {
    re: Regex,
    replace: fn(&Captures) -> String,
}

fn rule(pattern: &str, replace: fn(&Captures) -> String) -> Rule {
    Rule {
        // Patterns are compile-time constants covered by tests; failure is a programming bug.
        re: Regex::new(pattern).expect("valid redaction regex"),
        replace,
    }
}

fn mask(_: &Captures) -> String {
    MASK.to_owned()
}

/// Keeps capture group 1 (a prefix such as `Bearer `) and masks the rest.
fn keep_prefix(c: &Captures) -> String {
    format!("{}{MASK}", &c[1])
}

static RULES: LazyLock<Vec<Rule>> = LazyLock::new(|| {
    vec![
        // Private key blocks; an unterminated block (e.g. cut-off output) is masked to the end.
        rule(
            r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----(?s:.*?)-----END [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----",
            |_| "[REDACTED PRIVATE KEY]".to_owned(),
        ),
        rule(
            r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----(?s:.*)",
            |_| "[REDACTED PRIVATE KEY]".to_owned(),
        ),
        // Credentials in URLs: scheme://user:pass@host
        rule(r"\b([a-zA-Z][a-zA-Z0-9+.\-]*://[^/\s:@]+:)[^/\s@]+@", |c| {
            format!("{}{MASK}@", &c[1])
        }),
        // JWTs.
        rule(
            r"\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}",
            mask,
        ),
        // AWS access key ids and secret keys.
        rule(r"\b(?:AKIA|ASIA|ABIA|ACCA|A3T[A-Z0-9])[A-Z0-9]{16}\b", mask),
        rule(
            r#"(?i)(aws.{0,20}?secret.{0,20}?["']?\s*[:=]\s*["']?)[A-Za-z0-9/+=]{40}"#,
            keep_prefix,
        ),
        // GitHub tokens.
        rule(r"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{36,}\b", mask),
        rule(r"\bgithub_pat_[A-Za-z0-9_]{22,}", mask),
        // Anthropic / OpenAI style keys (sk-ant-…, sk-proj-…, sk-…).
        rule(r"\bsk-[A-Za-z0-9_\-]{20,}", mask),
        // Slack tokens and webhooks.
        rule(r"\bxox[abposr]-[A-Za-z0-9-]{10,}", mask),
        rule(r"https://hooks\.slack\.com/services/[A-Za-z0-9/_]+", mask),
        // Other common providers.
        rule(r"\bAIza[0-9A-Za-z_\-]{35}", mask),
        rule(r"\b(?:sk|rk)_live_[0-9A-Za-z]{16,}", mask),
        rule(r"\bnpm_[A-Za-z0-9]{36}\b", mask),
        rule(r"\bglpat-[A-Za-z0-9_\-]{20,}", mask),
        // Authorization headers.
        rule(r"(?i)(\bbearer\s+)[A-Za-z0-9._~+/\-]{16,}=*", keep_prefix),
        rule(
            r"(?i)(\bauthorization\s*[:=]\s*(?:basic|token)\s+)[A-Za-z0-9._~+/\-]{8,}=*",
            keep_prefix,
        ),
        // key = value assignments for secret-looking keys (env files, JSON, YAML, CLI flags).
        rule(
            r#"(?i)(\b[A-Za-z0-9_.\-]*(?:password|passwd|passphrase|secret|token|api[_-]?key|apikey|access[_-]?key|private[_-]?key|credentials?)[A-Za-z0-9_.\-]*["']?\s*[:=]\s*)("[^"\n]*"|'[^'\n]*'|[^\s"',;&)]+)"#,
            assignment,
        ),
    ]
});

/// Masks the value of a `secret_key = value` assignment unless it clearly is not a secret
/// (too short, a number, a placeholder/type name, an env reference, or code).
fn assignment(c: &Captures) -> String {
    let whole = &c[0];
    let raw = &c[2];
    let quoted = raw.starts_with(['"', '\'']);
    let value = raw.trim_matches(['"', '\'']);
    let lower = value.to_ascii_lowercase();
    let benign = value.chars().count() < 6
        || value
            .bytes()
            .all(|b| b.is_ascii_digit() || b == b'.' || b == b'_')
        || value.starts_with(['=', '>', '$', '<', '{', '[', '(', '%', '*'])
        || value.contains('(')
        || value.chars().all(|ch| ch == '*' || ch == 'x' || ch == '.')
        || (!quoted && value.ends_with(':'))
        || matches!(
            lower.as_str(),
            "null"
                | "none"
                | "true"
                | "false"
                | "undefined"
                | "string"
                | "number"
                | "boolean"
                | "optional"
                | "required"
                | "redacted"
                | "[redacted]"
                | "secret"
                | "password"
                | "changeme"
                | "example"
        );
    if benign || value.contains(MASK) {
        whole.to_owned()
    } else {
        let q = if quoted { &raw[..1] } else { "" };
        format!("{}{q}{MASK}{q}", &c[1])
    }
}

/// Redacts credentials from `text`. Returns the input unchanged when nothing matches.
pub fn redact(text: &str) -> String {
    let mut out = Cow::Borrowed(text);
    for rule in RULES.iter() {
        if rule.re.is_match(&out) {
            let replaced = rule.re.replace_all(&out, |c: &Captures| (rule.replace)(c));
            out = Cow::Owned(replaced.into_owned());
        }
    }
    out.into_owned()
}

#[cfg(test)]
mod tests {
    use super::redact;

    fn assert_redacts(input: &str, secret: &str) {
        let out = redact(input);
        assert!(!out.contains(secret), "not redacted: {out}");
        assert!(out.contains("REDACTED"), "no marker: {out}");
    }

    // Secrets are assembled at runtime so the source tree holds no scanner-triggering literals.
    fn rep(s: &str, n: usize) -> String {
        s.repeat(n)
    }

    #[test]
    fn redacts_known_token_shapes() {
        let cases = [
            format!("key AKIA{} here", rep("Q", 16)),
            format!("export GH=ghp_{}", rep("a1", 18)),
            format!("github_pat_{}", rep("Ab1_", 8)),
            format!("ANTHROPIC_API_KEY sk-ant-api03-{}", rep("xY9-", 10)),
            format!("openai sk-proj-{}", rep("Zz8", 10)),
            format!("slack xoxb-1234-{}", rep("abc", 6)),
            format!("curl -H 'Authorization: Bearer {}'", rep("tok3n", 6)),
            format!(
                "eyJ{}.eyJ{}.{}",
                rep("hbGc", 4),
                rep("zdWI", 4),
                rep("sig_", 4)
            ),
            format!("AIza{}", rep("B", 35)),
        ];
        for case in &cases {
            let out = redact(case);
            assert!(out.contains("[REDACTED]"), "missed: {case} -> {out}");
        }
    }

    #[test]
    fn redacts_private_keys_terminated_and_cut() {
        let body = rep("MIIEvQIBADANBgkqhkiG9w0BAQEFAASC", 3);
        let full =
            format!("a\n-----BEGIN RSA PRIVATE KEY-----\n{body}\n-----END RSA PRIVATE KEY-----\nz");
        let out = redact(&full);
        assert!(!out.contains(&body));
        assert!(out.starts_with("a\n[REDACTED PRIVATE KEY]\nz"));
        let cut = format!("-----BEGIN OPENSSH PRIVATE KEY-----\n{body}");
        assert_eq!(redact(&cut), "[REDACTED PRIVATE KEY]");
    }

    #[test]
    fn redacts_assignments_and_url_credentials() {
        assert_redacts("DB_PASSWORD=hunter2hunter2", "hunter2hunter2");
        assert_redacts(r#"{"client_secret": "s3cr3tvalue"}"#, "s3cr3tvalue");
        assert_redacts("api_key: 'abcdef123456'", "abcdef123456");
        assert_redacts("postgres://admin:pa55word@db.local:5432/x", "pa55word");
        assert_eq!(
            redact("postgres://admin:pa55word@db.local/x"),
            "postgres://admin:[REDACTED]@db.local/x"
        );
        assert_eq!(redact("PASSWORD=\"hunter22\""), "PASSWORD=\"[REDACTED]\"");
    }

    #[test]
    fn leaves_normal_text_alone() {
        let benign = [
            "The password reset flow sends a token to the user.",
            "fn token(&self) -> Option<&str> { None }",
            "let token = get_token(cfg);",
            r#""output_tokens":250,"max_tokens": 32000"#,
            "password: string;",
            "token=${GITHUB_TOKEN}",
            "if secret == other {",
            "https://example.com/path?q=1",
            "Read /home/user/project/src/main.rs (120 lines)",
            "git@github.com:owner/repo.git",
            "sk-learn is a library",
        ];
        for text in benign {
            assert_eq!(redact(text), text);
        }
    }
}
