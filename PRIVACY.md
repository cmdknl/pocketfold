# Privacy

Last changed: 18 December 2026.

Pocket Fold lets you follow and answer the Claude Code sessions on your own computer from your
phone. This page says what happens to your data. The short version: it stays between your phone and
your computer. We, the people who make Pocket Fold, receive none of it.

This page covers the three parts of Pocket Fold: the app for iPhone and iPad, Pocket Fold for Mac,
and the `pocketfold` server program for Mac and Linux.

## What we collect

Nothing. Pocket Fold has no accounts, no analytics, no advertising and no crash reporting of its
own. There is no Pocket Fold server anywhere: the only server is the one you run on your own
computer.

## Where your data goes

- **Between your phone and your computer, and nowhere else.** The app talks only to the computers
  you added yourself. The connection runs over your own Tailscale network and is encrypted (HTTPS).
- **Your sessions stay on your computer.** The server program reads your Claude Code sessions there
  and passes them to your phone when you look at them. It listens only on your own Tailscale
  network, and only for the Tailscale logins you allowed during setup. Before it passes text on, it
  masks things that look like passwords and keys.
- **Photos you choose to send** from the phone go to your own computer, so Claude Code can read
  them there. They are kept in a temporary folder on that computer.

## What is stored, and where

- **On the phone:** the list of computers you added (their names and addresses) and your settings,
  such as the theme. Conversations are not saved on the phone; they are held in memory while you
  look at them.
- **On your computer:** the server's settings (which logins and folders you allowed), your stats and
  quests, and a log file. All of it is in your own home folder and stays there.

Removing the app from the phone removes what it stored. On the computer, `pocketfold uninstall`
removes the server's files and asks about each part.

## What the phone app may use

- **The camera,** only to scan the pairing code your computer shows. No picture is kept or sent.
- **Your photo library,** only for the photos you pick yourself, through the system's own picker.
  The app cannot see the rest.

## Other parties

Pocket Fold relies on services you already use. Each has its own privacy policy.

- **Tailscale** carries the connection between your devices. Pocket Fold sees which Tailscale login
  a request comes from, to check it against the logins you allowed. It does not send that anywhere.
- **Apple** delivers the phone app. If you leave a tip, Apple handles the payment; we see that a tip
  was given, not who gave it, and no payment details. If you agreed on your device to share
  analytics with app developers, Apple may show us anonymous crash and usage numbers.
- **GitHub** hosts the downloads. The install line, the Mac download and `pocketfold update` fetch
  files from GitHub, which sees those requests like any download.
- **Claude Code and herdr** run on your computer under your own accounts. Pocket Fold only shows
  what they do and passes on what you type. It does not talk to Anthropic itself.

## Children

Pocket Fold is a tool for software developers. It is not aimed at children and collects nothing
from anyone.

## Changes

If this page changes, the date at the top changes with it, and the history of this file in the
repository shows what was changed.

## Questions

Open an issue at <https://github.com/cmdknl/pocketfold/issues>. Please do not put private details
in an issue: issues are public.
