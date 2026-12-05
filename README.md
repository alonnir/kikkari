# Kikkari

This repository serves one page: an encrypted copy of the game, behind a password screen.
Nothing here is readable without a password.

## Releasing

1. Put the new readable page at `src/index.html`. That folder is git-ignored.
2. Run `bash release.sh`. It encrypts the page, checks it, opens a local preview, and asks before publishing.

Other commands:

- `bash release.sh build` builds and checks without publishing.
- `bash release.sh link` prints a personal link that opens the game without a password.
- `bash release.sh rotate` makes a new master key.

## Passwords

The page is encrypted under a long random master key that nobody types. It is kept in the macOS Keychain as `kikkari-gate`.

The passwords people type are listed in `src/passwords.json` (git-ignored). They are not case-sensitive, and a password can name the theme the game starts in:

    { "word": {}, "another": { "theme": "art deco" } }

Themes: `bauhaus`, `art deco`, `de stijl`. To add or remove a password, edit the list and release again.

A device that ticked "keep me in" holds the master key, so taking a password off the list does not lock that device out. `bash release.sh rotate`, followed by a release, does: every remembered device and every old link then has to start again with a password.

Short passwords keep out passers-by and search engines, nothing more: the encrypted page is public, so anyone can try passwords against it for as long as they like.

## Rules

- This repository is public. Never commit `src/` or any other readable copy of the game or of the password list. `release.sh` and the pre-commit hook both refuse it, and both hold the list of files allowed here.
- `release.sh` commits to `main`, the branch GitHub Pages serves.
- Keep `.staticrypt.json`. It holds the salt; without it, remembered devices and personal links stop working.
- Agents: do not commit or push here unless the owner asks. Changes to the kit itself go on a `claude/<slug>` branch as usual and never include `src/`.
