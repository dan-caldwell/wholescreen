# Security and privacy

Wholescreen asks macOS for a lot: it moves other apps' windows, hears a key from
anywhere, and can take pictures of windows. This is what it does with that, and what it
does not.

## What it is allowed, and why

| | |
| --- | --- |
| Accessibility | To move, size, raise and close other apps' windows, read their titles, and hear a tap of the summon key from anywhere. To tell a tap of that key from a shortcut it notices other keys being pressed while it is on, but it does not record or keep what you type. |
| Screen & System Audio Recording (optional) | Pictures of your windows for their cards in the control center, taken while a layer is showing and kept in memory only. A picture of the window in front when you ask Claude about it. |
| Automation: System Events | To put the Dock and the menu bar away, and give them back. |
| Automation: your browser | To ask which page each window is on (for the scratchpad, and for asking Claude). Private windows are not asked. |
| Automation: the login window | To show the system's shut down dialog. |

## What leaves your Mac

Nothing, unless you ask Claude about a window. Then, and only after you press ↵ on a
question:

- the question, a picture of the window, and for a web page its address, go to Claude
  Code, which sends them to Anthropic under your own Claude login;
- for a web page, the page is fetched once more from your Mac, without your browser's
  cookies, to send its text along. Addresses that look like one-time or secret links
  (sign-in, password reset, signed downloads) are not fetched. `ask-fetch-page: false` in
  the settings turns this off;
- with "Whole page", the page's text as your browser has it, read by selecting all of it
  and copying. What was on the clipboard is put back afterwards, but a clipboard manager
  may keep a copy of the page's text.

Claude Code is run with no tools, no MCP servers and no session saved, in an empty folder
of its own, so that whatever a page says, it can only make for a wrong answer.

Search (`/` and `L`) opens your search engine (`search-url`, DuckDuckGo by default) in
your browser, as typing there would.

## What it keeps

In `~/Library/Application Support/Wholescreen/` (readable by you only): the settings,
and `state.json` with your scratchpad, groups, and the windows' sizes from before they
were filled to the screen. The log, `~/Library/Logs/Wholescreen.log`, records when it
started, entered, left and stopped, and errors (such as an app that would not open, or
an address that could not be opened); not window titles, page text or scratchpad
contents.

## Reporting a problem

Please report security problems privately, through
[GitHub's private vulnerability reporting](https://github.com/dan-caldwell/wholescreen/security/advisories/new),
rather than in a public issue.
