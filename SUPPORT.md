# Support

Pocket Fold is a small free project. There is no help desk, but there are good places to look and
one place to ask.

## Getting started

- **The app guides you.** On first launch it walks through three steps: Tailscale, your computer,
  and scanning the pairing code.
- **On a Mac:** get [Pocket Fold for Mac](https://github.com/cmdknl/pocketfold/releases/latest/download/PocketFold.dmg),
  move it to Applications, open it and follow its four steps.
- **On Linux, or in a terminal on a Mac:** see [docs/install.md](docs/install.md).

You need Claude Code running in [herdr](https://github.com/herdrdev/herdr) on the computer, and
Tailscale on both the computer and the phone, signed in to the same account.

## No computer at hand?

On the app's first screen, tap **"No computer at hand? Try the demo ▸"**. It shows made-up sessions
so you can see what the app does. Nothing is sent anywhere.

## When it doesn't connect

The app says where the connection stops and what to check, in order. The usual causes:

1. **Tailscale is off on the phone,** or signed in to another account than the computer.
2. **The computer is asleep or off.**
3. **The server isn't running.** On a Mac, click the sheep in the menu bar: it says what is wrong.
   In a terminal: `pocketfold status`.
4. **The phone's Tailscale login isn't allowed.** On a Mac: "Settings…" under the sheep. In a
   terminal: `pocketfold setup`, and add the login.

More in [docs/install.md](docs/install.md), under troubleshooting.

## Updating

- **The phone app** updates through the App Store.
- **Pocket Fold for Mac:** download it again and replace the app in Applications. Your settings and
  pairing stay.
- **The terminal install:** `pocketfold update`.

## Removing it

- **Phone:** delete the app.
- **Mac app:** choose "Quit Pocket" from the sheep menu, then run the copy of the program inside
  the app once to remove the service and settings:
  `"/Applications/Pocket Fold.app/Contents/MacOS/pocketfold" uninstall`, and delete the app.
- **Terminal install:** `pocketfold uninstall`. It asks about each part.

## Asking a question or reporting a problem

Open an issue at <https://github.com/cmdknl/pocketfold/issues>. It helps to say:

- what you did and what you saw, in the app's own words;
- the versions: the phone app's (on its App Store page, under Version History), and
  `pocketfold version` on the computer;
- whether the computer is a Mac or Linux.

Issues are public. Leave out your computer's name, your Tailscale network's name and anything from
your sessions you would not want others to read.

## Security problems

Please do not report a security problem in a public issue. Use "Report a vulnerability" under the
repository's Security tab, which reaches the maintainers privately.

## Tips

Pocket Fold is free and stays free. If you enjoy it, the phone app has "Feed the sheep" at the
bottom of Settings.

See also: [Privacy](PRIVACY.md).
