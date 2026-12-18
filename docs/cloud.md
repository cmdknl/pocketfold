# Using Pocket Fold without your own server (proposal)

Thinking ahead, nothing decided. Today you need three things: a computer that stays on, herdr and
Claude Code on it, and Tailscale on it and on the phone. This note looks at what each piece
would take to remove, and what the App Store asks of an app like this.

## What can't move

The backend has to run **next to the sessions**. It talks to herdr's local socket and reads
Claude Code's transcripts and the terminal screen (for pending prompts). So "in the cloud" can
mean two different things:

1. **The sessions stay on the user's computer**, and only the connection goes through us: a relay
   instead of Tailscale.
2. **The sessions move to us**: we host herdr, Claude Code and the backend per user.

## Options

### A. Easier self-hosting (keep Tailscale)

Nothing in the cloud. Make the current setup a five-minute job:

- Prebuilt binaries (Linux x86_64/arm64, macOS) on GitHub releases, or a Homebrew/AUR package.
- `pocketfold setup`: asks for the Tailscale login and project folders, writes the config,
  runs `tailscale serve`, and optionally installs the user service (`docs/always-on.md`).
- macOS support tested, since many Claude Code users run it on a Mac.
- The app explains Tailscale on its setup screen, with a link to install it.

Cost to us: none. It still needs an always-on computer and Tailscale, which limits who'll do it.

### B. A relay (sessions stay at home, no Tailscale)

The backend dials out to a relay we host. The phone connects to the relay. No inbound ports, no
Tailscale.

```
phone ──TLS──▶ relay (ours) ◀──TLS, outbound── pocketfold on the user's computer
```

What it takes:

- **Pairing:** the backend shows a QR code once, and the app scans it. That exchanges keys
  and replaces the Tailscale login as identity. Unpairing a phone from the computer must be easy.
- **End-to-end encryption:** transcripts contain secrets, even after redaction. The relay should
  only pass sealed messages it can't read (keys from pairing, for example Noise or HPKE). Then
  "we can't see your code" is a property of the design, not a promise.
- **Accounts on the relay:** only enough to route a phone to its computer (pairing ids). No
  email needed.
- **Push notifications:** "a session needs you" when the app is closed. This needs a server
  with an APNs key anyway, so it fits in the relay. Payloads stay content-free ("Claude needs
  input in my-app"), as `docs/architecture.md` already requires.
- **The backend** gets a relay transport next to the local listener. The API stays the same,
  carried over one WebSocket.
- **Running it:** a small always-on service (one region is fine to start), with monitoring,
  abuse limits and a status page. Costs are low per user: it mostly carries small JSON.

Still needs the user's own computer, on and running herdr. Removes the hardest step (Tailscale)
for people who don't already use it. A Tailscale mode stays for those who do.

### C. Hosted sessions (no computer of their own)

We run a container or VM per user with herdr, Claude Code and the backend, plus their repos.

What it takes, beyond B:

- **Isolation:** one VM (Firecracker-style microVM, or a Fly Machine) per user. Claude Code runs
  arbitrary commands, so containers sharing a kernel aren't enough.
- **Repo access:** GitHub sign-in and app installation, cloning, pushing, and branch handling.
- **Claude credentials:** the user's own API key, stored encrypted and used only in their VM. Using
  people's Claude subscriptions on our servers needs checking against Anthropic's terms before
  it's considered.
- **Storage and lifecycle:** persistent disks per user, sleeping idle VMs, waking them on a
  prompt, backups.
- **Billing**, because each user costs real compute. That brings payments, in-app purchase rules
  and support.
- **Security work** of a different order: we'd hold users' code and keys.

This is a hosting company more than an app, and it competes head-on with Claude Code on the web
(claude.ai/code), which already runs sessions in the cloud and has an iOS app. Not recommended.

## What the App Store asks (any option)

- **App Review needs to try it** without a server or Tailscale. That means a demo mode inside the
  app (canned data, like the backend's `--demo`, but bundled), plus clear notes for the reviewer.
  The current "Use local demo" points at 127.0.0.1 and won't work for them.
- **No personal defaults:** the setup screen pre-fills the author's own host. It should be empty
  with a placeholder.
- **Privacy:** a privacy policy URL and the privacy labels. With A or B it collects nothing,
  which is simple to state.
- **Third-party names:** check with herdr's maintainers about using the name and describing it as
  a herdr companion. Don't use Anthropic's or Claude's marks in the app's name or icon.
- **Licence:** decided: open source under the MIT licence (see `LICENSE`).
- **Encryption export question:** HTTPS only (and standard E2E in B) counts as exempt, but it has
  to be answered in App Store Connect.

## Suggested order

1. **A now:** release builds, `setup` command, a tested macOS path, and the App Store items above
   (bundled demo, empty setup screen, privacy policy, licence). That's enough for TestFlight with
   friends who already use Tailscale.
2. **B if there's demand** beyond Tailscale users. Pairing and end-to-end encryption first, push
   notifications as the first reason to have the relay at all.
3. **C not planned.**
