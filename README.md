# Wholescreen

[![CI](https://github.com/dan-caldwell/wholescreen/actions/workflows/ci.yml/badge.svg)](https://github.com/dan-caldwell/wholescreen/actions/workflows/ci.yml)

A mode for your Mac that lays it out like a games console. Every window fills the
screen, the Dock and the menu bar are put away, and nothing else is on screen until you
ask: a tap of **⌥** raises the control center, where every action is a single key.

It is a mode, not a replacement for anything. Leaving it puts the Dock, the menu bar and
your windows' sizes back as they were.

![The home screen: favorite apps in a grid, with the selected app's open windows on the right](docs/images/home.jpg)

## Why

A desktop keeps everything in view and one click away: the Dock, the menu bar, tabs,
badges, other windows. That is what it was built for, and it is also why it is so easy to
drift from one thing to the next. A console does the opposite: one thing fills the
screen, and switching is something you ask for. Wholescreen brings that to the Mac,
without taking anything away from the apps you already use.

## Install

Wholescreen needs **macOS 15 or later**, on Apple silicon or Intel.

### From source (recommended)

Building needs Xcode or its command line tools (`xcode-select --install`).

```bash
git clone https://github.com/dan-caldwell/wholescreen.git
cd wholescreen
./install.sh certificate   # once: a certificate to sign your builds with (see below)
./install.sh               # build it, put it in ~/Applications, and `wholescreen` on your PATH
wholescreen start          # start the app; then ⌘⇧Esc to enter
```

`./install.sh login` starts it when you log in (and again, should it ever fall over).
Run `./install.sh` again after `git pull`
to update: a running copy is stopped, replaced and started again in the state it was in.
No sudo, and nothing is put outside your home directory. `./install.sh help` lists
everything it does.

**Why the certificate:** macOS ties what an app has been allowed (Accessibility, Screen
Recording) to who signed it. `./install.sh certificate` makes a code-signing certificate
in your login keychain ("Wholescreen Local Signing"; its key can be used by `codesign`
and cannot be exported). Every build is then signed with it, so macOS treats each build as
the same app and what you allowed once stays allowed. The first time it is used, macOS
asks for your login password to let `codesign` use the key: choose **Always Allow**.
Without it, builds are signed ad hoc, and each one has to be allowed again.

### From a release

Download `Wholescreen-<version>.zip` from
[Releases](https://github.com/dan-caldwell/wholescreen/releases), unzip it, move
**Wholescreen.app** to Applications and open it.

Unless the release notes say it is notarized, macOS will say it cannot check the app the
first time you open it. Choose **Done**, then open System Settings → Privacy & Security
and choose **Open Anyway**. Because such a build is signed ad hoc, macOS asks for
Accessibility and Screen Recording again after each update; building from source avoids
that.

For the command line, link the program inside the app onto your PATH:

```bash
mkdir -p ~/.local/bin && ln -sf /Applications/Wholescreen.app/Contents/MacOS/wholescreen ~/.local/bin/wholescreen
```

To start it when you log in, add it in System Settings → General → Login Items.

## Getting started

| | |
| --- | --- |
| Enter or leave | **⌘⇧Esc** from anywhere, or the grid icon in the menu bar |
| The control center | Tap **⌥** |
| Leave | ⌘⇧Esc, or **⌥** then **Q** twice |
| From a terminal | `wholescreen on`, `off`, `toggle`, `status` (see [Command line](#command-line)) |

The app has to be running for any of that. Running, it does nothing until you enter. If
you were in it when you logged out, it comes back at the next login.

### What macOS has to be asked for

The first time you enter, a window says what is needed and has a button for each:

| | |
| --- | --- |
| **Accessibility** | Needed. It is how one app moves, sizes, raises and closes the windows of another, and how a tap of ⌥ is heard from anywhere. |
| **Screen & System Audio Recording** | Optional. Pictures of your windows on their cards, and one to show Claude when you [ask about a window](#asking-claude). Without it the cards show icons. Takes effect the next time the app starts. |
| **Automation** | Asked for by macOS the first time each comes up: System Events (to put the Dock and the menu bar away), your browser (for the address of a page), the login window (the shut down dialog). |

`wholescreen doctor` says what has been allowed and what it can see of your apps.

## The control center

![The control center: open windows as cards, with a row of actions underneath](docs/images/control-center.jpg)

Tap **⌥** from any window:

| Key | |
| --- | --- |
| ← ↑ ↓ → | Move between open windows (most recent first); ↓ from the last row reaches the actions |
| ↵ | Go to the selected window |
| S | Put the selected window beside the current one; on either pane, make it full screen again |
| T | On a window of an app [kept in full screen](#browsers): bring its toolbar back, or put it away |
| Space, then G | Mark windows, then put them away as a named group |
| X | Close the selected window |
| N | Scratchpad: jot a thought, ↵, and you are back where you were |
| / | Search open windows, groups, installed apps, or the web |
| L | Go to a web address, or search the web |
| A | Ask Claude about the window on screen |
| H | Home |
| B | Hold notifications, or stop holding them (once [set up](#notifications)) |
| P | Play or pause whatever is playing |
| O | Sleep, restart, shut down |
| Tab | The other pane, or the previous window |
| Esc | Back to what you were doing |

Tapping ⌥ twice is the same flip as Tab, without stopping to look.

Nothing else is bound, so the app in front keeps every shortcut of its own, and the
system's (⌘Tab, the volume keys, ⌃⌘Q to lock) still work. A tap is ⌥ pressed and let go
with nothing in between: ⌥ with a letter, or held for a click or a drag, is not a tap.
The [settings](#settings) can make it one side's ⌥ only, or another key.

The window count turns amber above six windows (`soft-limit`): a nudge to put some away
as a group.

## Home

Home is a grid of apps with three pages: your favorites (followed by anything else that is
running, and the scratchpad), every installed app by name, and your groups. The selected
app is described on the right, with its open windows underneath.

| Key | |
| --- | --- |
| ← ↑ ↓ → | Choose. Page Up, Page Down, Home and End move further |
| ↵ | Open it, or go back to its most recent window |
| N | A new window of it |
| Tab, Shift+Tab | The next page, the previous page |
| F | Make it a favorite, or stop it being one |
| M | Move a favorite: carry it with the arrows, ↵ to leave it there, Esc to put it back |
| + − | Larger tiles (fewer in a row), smaller tiles |
| W | Its open windows: ← → to choose one, ↵ to go to it, ↑ to come back |
| / L | Search, and the address field |
| Esc | Back to the window you were in |

Until you change them, the favorites are the apps you keep in the Dock. The first F or M
writes the list to the settings, and from then on it is yours.

## Scratchpad

![The scratchpad: a field to jot a thought, and the thoughts waiting underneath](docs/images/scratchpad.png)

**N** in the control center opens a field for a stray thought. Type it, press ↵, and you
are back in your window. **Tab** there shows the thoughts waiting.

A thought remembers the window it was jotted in, and ↵ on it goes back there. A browser
window moves on to other pages, so for one the page's address is kept as well: if the
window is no longer on that page, ↵ opens the page again in it, and if the window has
been closed, wherever an address opens.

The address is asked of the browser itself, which Safari, Chrome and the browsers built
on Chrome will answer (macOS asks you first whether Wholescreen may control the browser).
Firefox does not answer, so a thought jotted there keeps its window and not its page.
Private windows are not asked. `page-addresses` in the settings turns it off.

## Asking Claude

**A** in the control center puts a question to Claude about the window you were in: type
it and press ↵, or press ↵ on nothing for a summary. The answer comes up over the window,
a few words at a time. ↑ ↓ scroll it, C copies it, Esc closes it (or stops it).

It uses [Claude Code](https://code.claude.com), the command-line program, so it runs on
your Claude login and plan, with no API key. If you have the Claude desktop app, the copy
of Claude Code that comes with it is found and used. Claude Code needs to be logged in
once:

```bash
wholescreen login
```

Nothing is sent until you press ↵ on a question. Then what goes is:

- **A picture of the window**, as it is drawn, at up to 2000 pixels across (if the app has
  Screen Recording). That is what you are looking at and no more: of a long page, one
  screen.
- **For a web page, its address and its text**, when the page can be fetched again from
  your Mac. That is without your browser's login, so it works for pages anyone can read
  and not for ones behind a login or a paywall; the text is only used if the page that
  comes back has the title the window has. `ask-fetch-page` in the settings turns it off.
- **The whole page as your browser has it**, if you choose the second line, "Whole page".
  That reads it the one way every app allows from outside, by selecting all of it and
  copying, so it works behind a login too and leaves the page selected. What was on the
  clipboard is put back afterwards.

A page is somebody else's writing, and may be written to be read by a model. So Claude
is run with no tools at all: it can answer wrongly because of what a page says, and can
do nothing else. Which model answers is Claude Code's choice unless `ask-model` names one.

## Browsers

The address field is the control center's: **L**, an address or some words to search
for, ↵. With a browser on screen it opens there, in a new tab in front of the page that was
showing. The second line opens it in a new window instead, which is also what happens when
no browser is on screen. Each window is a card in the control center, so pages you want
to move between are better off as windows than as tabs.

A browser can also be shown as the page and nothing else, which on a Mac means the
system's full screen: name the app in `fullscreen-apps` in the settings (`"Google
Chrome"`), and in Chrome untick View → Always Show Toolbar in Full Screen. A window of
such an app is put into full screen the first time it is in front, and taken out again
when you leave. **T** in the control center brings one window's toolbar back (by taking it
out of full screen) and puts it away again; leaving full screen by hand does the same and
is remembered for that window. It is off until you ask for it, because a full screen
window lives on a space of its own, and going to and from it is the system's slide
between spaces (or a fade, with Reduce Motion on).

## Notifications

macOS lets no app see another's notifications, so there is no list of them here. What it
does have is Focus. Make two shortcuts in the Shortcuts app, each with the one action
"Set Focus" (one turning Do Not Disturb on, one turning it off), and name them in the
settings:

```json
"focus-on-shortcut": "Quiet on",
"focus-off-shortcut": "Quiet off"
```

The first is then run when you enter and the second when you leave, and **B** in the
control center switches between them. What arrived meanwhile is in Notification Center.

## Settings

`~/Library/Application Support/Wholescreen/settings.json`, written with its defaults the
first time the app runs and read again whenever it is saved. `wholescreen settings`
prints where it is; the menu bar icon shows it in the Finder. A key that is missing has
its default, so the file only needs what you have changed.

| Key | Default | |
| --- | --- | --- |
| `summon-key` | `"option"` | The key whose tap raises the control center: `option`, `left-option`, `right-option`, `cmd`, `left-cmd`, `right-cmd`, `control`, `fn`. Empty for none |
| `toggle-key` | `"cmd+shift+escape"` | Enter or leave, from anywhere |
| `start-on-login` | `true` | Go back in after logging in, if you were in it (the app itself has to start at login: `./install.sh login` or Login Items) |
| `hide-dock-and-menu-bar` | `true` | Put them away while it is on |
| `fullscreen-apps` | `""` | Apps to keep in full screen, by name, comma-separated (see [Browsers](#browsers)) |
| `focus-on-shortcut`, `focus-off-shortcut` | `""` | See [Notifications](#notifications) |
| `home-apps` | `""` | Favorites by bundle identifier, comma-separated. Empty for the apps in the Dock; `none` for none. The home screen writes this |
| `grid-columns` | `8` | Apps in a row on the home screen, 4 to 12. The home screen writes this too |
| `animation-time` | `0.5` | How long the animations take, as a part of their full length: `1` for all of it, `0` for none |
| `search-url` | `"https://duckduckgo.com/?q=%s"` | Web search address; `%s` is the search |
| `page-addresses` | `true` | Keep the address of the page a thought is jotted on |
| `ask-fetch-page` | `true` | When asking Claude about a web page, fetch the page for its text |
| `ask-model` | `""` | A model name Claude Code knows, such as `haiku`, `sonnet` or `opus` |
| `claude-command` | `""` | The Claude Code program. Empty to use `claude` if it is installed, or else the copy that comes with the Claude desktop app |
| `soft-limit` | `6` | The window count turns amber above this many |
| `idle-minutes` | `30` | A window counts as idle after this long (idle windows are marked when you save a group) |

The scratchpad and the groups are kept next to it, in `state.json`.

## Command line

| | |
| --- | --- |
| `wholescreen start` | Start the app (it does nothing until you enter) |
| `wholescreen on`, `off`, `toggle` | Enter, leave, or either |
| `wholescreen status` | Whether it is on, and what it thinks is on screen (`--json` for all of it) |
| `wholescreen quit` | Leave and stop the app |
| `wholescreen stop` | Stop the app without leaving: it goes straight back in when next started |
| `wholescreen restart` | Stop the app and start it again, in the state it was in |
| `wholescreen permissions` | Show what macOS has to be asked for, and whether it has said yes |
| `wholescreen doctor` | What it can see of this Mac: permissions, Claude Code, your apps |
| `wholescreen settings` | Where the settings file is |
| `wholescreen login` | Log Claude Code in |
| `wholescreen demo` | The layers over pretend windows, to look at without handing your desktop over |
| `wholescreen version` | The version |

## Troubleshooting

**It stopped answering the keyboard.** ⌘⇧Esc does not go through the layers, so it leaves
whatever they are doing. From a terminal, or over `ssh` from another machine,
`wholescreen off` does the same. If the app itself has hung, `pkill -9 -f
Wholescreen.app` stops it. Nothing is put back by that, but it is all on record: start
the app again (`wholescreen start`) and it goes back in, or gives the Dock and the menu
bar back if it is not to go back in; leave, and your windows' sizes come back too.

**The Dock or the menu bar stayed hidden.** Wholescreen gives them back whenever it stops,
and if it falls over, as it goes down. Should they ever stay away, starting the app again
gives them back. Or, by hand:

```bash
osascript -e 'tell application "System Events" to tell dock preferences to set {autohide, autohide menu bar} to {false, false}'
```

**It cannot be entered.** `wholescreen status` says why. Usually it is Accessibility:
`wholescreen permissions` shows the window with a button for it.

**macOS keeps asking for permission after every build.** The builds are signed ad hoc.
Run `./install.sh certificate` once, then `./install.sh`. To clear out entries for old
builds: `tccutil reset Accessibility org.caldwell.Wholescreen` (and the same with
`ScreenCapture`), then `wholescreen permissions`.

**The cards show icons, not pictures.** Screen Recording has not been allowed, or was
allowed since the app started: `wholescreen restart`.

**A window is missing from the control center.** An app only lists its windows on the
space in front, so windows left on other spaces join the first time that space is. It is
simplest to keep everything on one space.

**Something else.** The app keeps a log, `~/Library/Logs/Wholescreen.log`: when it
started, when it was entered and left, how it stopped, and anything it had to say in
between. If it ever falls over, the signal and where it happened are written there on the
way down. A run whose last line is not "stopping" or "fell over" was killed from outside.
Please include the end of it when you [open an issue](https://github.com/dan-caldwell/wholescreen/issues).

## What a Mac will not let it do

- **Title bars stay.** Nothing on a Mac can take another app's title bar away. Windows
  fill the screen with theirs; an app kept in full screen has none (see
  [Browsers](#browsers)).
- **Pictures, not live windows.** The cards show a picture of each window, taken again
  about once a second while they are on screen.
- **Notifications are held by a Focus**, not kept in a list (see
  [Notifications](#notifications)).
- **Play and pause, but not what is playing.** macOS keeps that to itself.
- **A new window is ⌘N.** There is no asking a Mac app for another window, so N on the
  home screen brings the app forward and presses ⌘N for it, which is a new window nearly
  everywhere.
- **Windows on another space turn up when you go there** (see
  [Troubleshooting](#troubleshooting)).

And one thing it does not do yet:

- **One display.** The home screen and the control center are drawn on the main
  display. Windows on another display are filled to that display, but the layers stay
  on the main one.

## Privacy

Wholescreen runs on your Mac and sends nothing anywhere by itself. The one exception is
[asking Claude](#asking-claude), and only when you press ↵ on a question. What it can
reach and why is in [SECURITY.md](SECURITY.md).

## Uninstall

```bash
./install.sh uninstall
```

That stops the app and removes it, its login item and the `wholescreen` command. Your
settings, scratchpad and groups stay in `~/Library/Application Support/Wholescreen`
until you delete them.

## Moving from Keyboard Desktop

Wholescreen was called Keyboard Desktop before 1.0. `./install.sh` takes care of the
change: it leaves and stops Keyboard Desktop, moves it to the Trash, and carries over its
login item. The first time Wholescreen starts it brings over the settings, scratchpad and
groups. macOS sees Wholescreen as a new app, so allow it Accessibility and Screen
Recording once more.

## Contributing

Bug reports and pull requests are welcome. [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)
explains how it is put together, how to run the tests and the demo, and how a release is
made.

## License

[MIT](LICENSE)
