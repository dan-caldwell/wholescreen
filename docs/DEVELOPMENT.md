# Working on Wholescreen

It is a Swift package with no dependencies. `swift build` and `swift test` work from the
top of the repo; `./build.sh` puts the result together as `build/Wholescreen.app`, and
`./install.sh` builds it and puts it in place (a running copy is stopped, replaced and
started again, and comes back in the state it was in).

## How it is put together

| | |
| --- | --- |
| `Sources/WholescreenCore/` | Everything that can be reasoned about without a screen, as a library |
| `Desktop.swift` | The model (what is on screen, groups, scratchpad) and what to ask of the windows to match it |
| `Controller.swift` | The home screen, control center and scratchpad: what each shows, and their keys |
| `Scene.swift` | What a layer shows, as plain values, and the arithmetic of where things go |
| `Session.swift`, `State.swift`, `Settings.swift` | One run: its settings, what it remembers between runs, starting and stopping |
| `System.swift` | The one protocol through which all of that talks to the Mac |
| `Fake.swift` | A Mac that is only pretend, for the tests and the demo |
| `Sources/wholescreen/` | The Mac itself, as the app |
| `MacSystem.swift`, `AX.swift`, `Private.swift` | Other apps' windows, by way of the Accessibility API; the Dock and the menu bar |
| `Overlay.swift`, `Views.swift` | The window the layers are in and the keys that reach it, and how they look (SwiftUI) |
| `Hotkeys.swift` | The tap of ⌥, and ⌘⇧Esc |
| `Pages.swift`, `Capture.swift`, `Claude.swift` | A page's address and text, pictures of windows, and asking Claude |
| `App.swift`, `IPC.swift`, `main.swift` | Putting it together, and the `wholescreen` command |
| `Journal.swift` | The log, and what happens if the app falls over |
| `Migration.swift` | Bringing over what Keyboard Desktop (the old name) kept |

The app and the command are one program. Started with no arguments (as it is when it is
opened as an app) it is Wholescreen; started with a word, it is the command, which talks
to the running app over a named Mach port (`org.caldwell.Wholescreen.control`).

`Private.swift` uses two private symbols, looked up at run time with fallbacks:
`_AXUIElementGetWindow` (the window number behind an Accessibility element, the only way
to tie the two together) and a way to picture the app's own window for `shot`. That is
fine for an app distributed outside the App Store, and is why there will not be an App
Store version.

## The tests

```bash
swift test
```

`Tests/WholescreenCoreTests` drive the model and the keys over the pretend Mac, one walk
through each part, the way a person would. `Tests/AppTests` cover the parts of the app
that need neither a screen nor anyone's permission: reading a page, the browser
scripts, the summon key, the keyboard layout, the migration.

## The demo

To look at the layers without handing your desktop over, there is a demo over the same
pretend windows, and a way to run it where it cannot be seen at all: its layers are drawn
behind the desktop picture and never take the keyboard.

```bash
wholescreen demo                           # on screen: ⌥ for the control center, Q twice there to end it
wholescreen demo --hidden &                # or out of sight, driven from here:
wholescreen key ArrowRight --demo          # a key, by the name a browser would give it
wholescreen summon --demo                  # a tap of the summon key
wholescreen type 'ma' --demo               # into whichever field has the keyboard
wholescreen shot /tmp/home.png --demo      # a picture of the layers as they are
wholescreen status --json --demo
wholescreen quit --demo
```

Without `--demo` the same commands go to the real thing. The two do not hear each other,
so the demo can be run while Wholescreen is on. To try a change before installing it,
run the demo from the build: `swift build && .build/debug/wholescreen demo --hidden`.

The pictures in the README are taken this way (`docs/images/`), shrunk to half size.

## Signing

macOS ties what an app has been allowed to who signed it. `./install.sh certificate`
makes a self-signed code-signing certificate in your login keychain ("Wholescreen Local
Signing"), and `build.sh` signs with it when it is there, so every local build is the
same app as far as macOS is concerned. `WHOLESCREEN_SIGN_IDENTITY` names another
certificate. A "Developer ID Application" certificate gets the hardened runtime, the
entitlement in `Resources/Wholescreen.entitlements` (Apple events) and a timestamp, which
is what notarizing needs.

## The Dock and the menu bar

They are lasting settings of the user's, so the one thing Wholescreen must never do is
leave them put away. How they were is on record (`state.json`, `chrome`) from the moment
they are put away until they are given back, and they are given back:

- whenever the app stops (`applicationShouldTerminate` waits up to 3 seconds for System
  Events to answer);
- when it falls over, by a program started from the signal handler (`Journal.swift`), made
  ready beforehand;
- when it starts and is not going back in (`Session.resume`), for anything a run that was
  killed left on record.

`DesktopTests.testARunThatEndedBadlyGivesTheDockBack` walks through the last of those.

## Making a release

1. Put the new version in `Sources/wholescreen/Version.swift`.
2. Add a section for it at the top of `CHANGELOG.md` (`## [1.0.1] - 2027-01-15`).
3. Commit, then tag and push: `git tag v1.0.1 && git push origin main v1.0.1`.

The Release workflow checks that the tag, `Version.swift` and the changelog agree, runs
the tests, builds the app for Apple silicon and Intel, and publishes
`Wholescreen-<version>.zip` with its SHA-256 as a GitHub release, with the changelog's
section as its notes.

It signs with a Developer ID certificate and notarizes when the repository has these
secrets, and otherwise publishes an ad hoc build and says so in the notes:

| Secret | |
| --- | --- |
| `DEVELOPER_ID_P12` | The "Developer ID Application" certificate and its key, exported as a .p12, base64-encoded |
| `DEVELOPER_ID_P12_PASSWORD` | The .p12's password |
| `NOTARY_APPLE_ID` | The Apple ID to notarize with |
| `NOTARY_TEAM_ID` | Its team ID |
| `NOTARY_PASSWORD` | An app-specific password for that Apple ID |

## Swift 6

The package builds in the Swift 5 language mode (tools version 5.10) with no warnings.
Under `-strict-concurrency=complete` the app target (not the core) has warnings, almost
all of them AppKit calls from classes that are only ever used on the main thread but are
not yet marked `@MainActor`. Marking `AppDelegate`, `MacSystem`, `Overlay`, `Capture`,
`DemoStage`, `SummonKey` and `HotKey` `@MainActor` is the way to Swift 6 mode.
