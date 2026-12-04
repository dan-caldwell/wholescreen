# Changelog

## [1.0.1] - 2026-12-04

### Fixed

- `wholescreen stop`, `wholescreen restart`, and stopping the app with a signal (such as
  `kill`) left it running for good once it had given the Dock and the menu bar back, so
  `./install.sh` could not replace a running copy. The app waited for an answer that
  could not reach it until it stopped waiting. Quitting from the menu bar, and logging
  out, were not affected.

## [1.0.0] - 2026-12-04

The first public release. Wholescreen was called Keyboard Desktop before this, in a
private repository.

### Added

- A mode that lays the Mac out like a games console: every window fills the screen, the
  Dock and the menu bar are put away, and a tap of ⌥ raises a control center where every
  action is one key.
- A home screen of favorite apps, all apps and saved groups; split view for two windows;
  window groups; a scratchpad that remembers the window (and the page) each thought was
  jotted in; search and an address field; asking Claude about the window on screen.
- `wholescreen` command: `start`, `on`, `off`, `toggle`, `status`, `stop`, `restart`,
  `quit`, `permissions`, `doctor`, `settings`, `login`, `demo`, `version`.
- `install.sh` builds from source, installs to `~/Applications`, and can make a local
  signing certificate and a login item; it replaces an installed Keyboard Desktop, and
  Wholescreen brings over its settings, scratchpad and groups.
- Releases are built for Apple silicon and Intel, with an app icon.

### Fixed (from Keyboard Desktop)

- The Dock and the menu bar are given back whenever the app stops (including on a
  restart, a logout or SIGTERM), when it falls over, and the next time it starts after a
  run that was killed. Quitting waits for them to come back.
- Leaving and quickly entering again no longer records the hidden Dock as how the user
  had it.
- "Whole page", a new window, and letter keys in `toggle-key` use the keys that type those
  letters on the keyboard layout in use, not their places on a US keyboard (on a French
  keyboard, "Whole page" used to press ⌘Q).
- Leaving without Accessibility (taken away while on) keeps the record of the windows'
  sizes for when they can be put back.
- A page is not fetched again for Claude when its address looks like a one-time or
  secret link (sign-in, password reset, signed download).
- Pictures of windows are not taken while the display is asleep or the screen is locked.
