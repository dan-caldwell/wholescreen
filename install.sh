#!/usr/bin/env bash
# Build Wholescreen from this checkout and put it in place for the current user. Safe to
# re-run: run it again after `git pull` to update.
#
#   ./install.sh               the same as: ./install.sh app
#   ./install.sh app login     any combination of steps, run in the order given
#
# Steps:
#   app          build the app, put it in ~/Applications, and put the `wholescreen`
#                command on your PATH by way of ~/.local/bin. A running copy is stopped,
#                replaced and started again, and comes back in the state it was in.
#   login        start the app when you log in. It does nothing until you enter, unless
#                you were in it when you logged out.
#   certificate  make a certificate in your login keychain to sign the app with, so that
#                macOS takes every build for the same app and what you have allowed it
#                (Accessibility, Screen Recording) stays allowed. Once is enough.
#   uninstall    take all of that away again. Your settings, scratchpad and groups
#                (~/Library/Application Support/Wholescreen) are left alone.
#
# No sudo, and nothing outside your home directory. WHOLESCREEN_APPS_DIR puts the app
# somewhere other than ~/Applications.

set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APPS="${WHOLESCREEN_APPS_DIR:-$HOME/Applications}"
APP="$APPS/Wholescreen.app"
BIN="$APP/Contents/MacOS/wholescreen"
LINK="$HOME/.local/bin/wholescreen"
LABEL="org.caldwell.Wholescreen"
CERTIFICATE="Wholescreen Local Signing"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

running() { pgrep -qf "$BIN"; }

# Who macOS takes an app to be: what it holds every later copy to. For one signed with a
# certificate that is the certificate; for one signed ad hoc it is that very build.
signer() { codesign -d -r- "$1" 2>/dev/null | sed -n 's/^designated => //p'; }

# Wholescreen was called Keyboard Desktop before 1.0. If that is installed, it is left
# properly (so the Dock, the menu bar and the windows' sizes come back), stopped, and
# moved to the Trash. Its settings, scratchpad and groups come over the first time
# Wholescreen starts. Prints "login" if it was set to start at login.
retire_keyboard_desktop() {
    local old="$HOME/Applications/KeyboardDesktop.app" agent="$HOME/Library/LaunchAgents/org.caldwell.KeyboardDesktop.plist"
    local bin="$old/Contents/MacOS/keyboard-desktop"
    [[ -d $old ]] || return 0
    log "Replacing Keyboard Desktop (Wholescreen's old name)" >&2
    if pgrep -qf "$bin"; then
        # Left first, and given a moment while still running: that app gives the Dock
        # and the menu bar back in a program of its own, which quitting at once can cut off.
        "$bin" off >/dev/null 2>&1 && sleep 2
        "$bin" quit >/dev/null 2>&1 || pkill -f "$bin" || true
        for _ in {1..50}; do pgrep -qf "$bin" || break; sleep 0.1; done
    fi
    if [[ -f $agent ]]; then
        launchctl bootout "gui/$(id -u)/org.caldwell.KeyboardDesktop" 2>/dev/null || true
        rm -f "$agent"
        echo login
    fi
    if [[ -L $HOME/.local/bin/keyboard-desktop ]]; then rm -f "$HOME/.local/bin/keyboard-desktop"; fi
    mkdir -p "$HOME/.Trash"
    mv "$old" "$HOME/.Trash/KeyboardDesktop $(date +%Y-%m-%d\ %H.%M.%S).app"
    log "Moved KeyboardDesktop.app to the Trash" >&2
    warn "macOS knows Wholescreen as a new app: allow it Accessibility (and Screen Recording) once more. Keyboard Desktop's entries can go: tccutil reset Accessibility org.caldwell.KeyboardDesktop; tccutil reset ScreenCapture org.caldwell.KeyboardDesktop"
}

step_app() {
    command -v swift >/dev/null || die "Building needs Swift: install Xcode, or the command line tools with: xcode-select --install"
    local major
    major="$(sw_vers -productVersion | cut -d. -f1)"
    (( major >= 15 )) || die "Wholescreen needs macOS 15 or later (this is $(sw_vers -productVersion))."
    log "Building Wholescreen"
    "$REPO/build.sh"
    local built="$REPO/build/Wholescreen.app"

    local retired
    retired="$(retire_keyboard_desktop)"

    # The same build, signed by the same hand, is already the app that is there.
    if [[ -d $APP ]] && cmp -s "$built/Contents/Resources/build-hash" "$APP/Contents/Resources/build-hash" \
        && [[ "$(signer "$built")" == "$(signer "$APP")" ]]; then
        log "$APP is already this build"
    else
        local was_running=0 stranger=0
        if [[ -d $APP && "$(signer "$built")" != "$(signer "$APP")" ]]; then stranger=1; fi
        if running; then
            # A build macOS takes for another app has to be allowed again before it can
            # walk back in. So leave properly first: the Dock, the menu bar and the
            # windows' sizes come back now, not later.
            if (( stranger )); then "$BIN" off >/dev/null 2>&1 || true; fi
            "$BIN" stop >/dev/null 2>&1 || pkill -f "$BIN" || true
            for _ in {1..50}; do running || break; sleep 0.1; done
            was_running=1
        fi
        mkdir -p "$APPS"
        rm -rf "$APP"
        cp -R "$built" "$APP"
        log "Installed $APP"
        if (( stranger )); then
            warn "macOS takes this build for a different app from the last one: what that one was allowed (Accessibility, Screen Recording) has to be allowed again."
            warn "Forget the old entries, then allow the new build:  tccutil reset Accessibility $LABEL; tccutil reset ScreenCapture $LABEL; wholescreen permissions"
            if codesign -dv "$APP" 2>&1 | grep -q "Signature=adhoc"; then
                warn "It is signed ad hoc, so this happens with every build. To be asked only once: ./install.sh certificate"
            fi
        fi
        if (( was_running )) || [[ -n $retired ]]; then open -g "$APP"; fi
    fi

    mkdir -p "$(dirname "$LINK")"
    ln -sfn "$BIN" "$LINK"
    log "Linked $LINK"
    case ":$PATH:" in
        *":$HOME/.local/bin:"*) ;;
        *) warn "$HOME/.local/bin is not on your PATH. Add it, or run $LINK by its full name." ;;
    esac
    if [[ $retired == login ]]; then step_login; fi
    log "Start it with: wholescreen start   (then Cmd+Shift+Escape, or wholescreen on, to enter)"
}

step_login() {
    [[ -x $BIN ]] || die "Install the app first: ./install.sh app"
    mkdir -p "$(dirname "$AGENT")"
    cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$BIN</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <!-- Started again if it falls over: the next start gives back what it left away. -->
    <key>KeepAlive</key>
    <dict>
        <key>Crashed</key>
        <true/>
    </dict>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
</dict>
</plist>
PLIST
    # (Loading it starts it, unless it is running already: then that one is the one
    # the agent will be looking after from the next login.)
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    if running; then
        log "Wrote $AGENT; the app starts with your next login"
    else
        launchctl bootstrap "gui/$(id -u)" "$AGENT"
        log "Wrote $AGENT and started the app"
    fi
}

step_certificate() {
    if security find-certificate -c "$CERTIFICATE" >/dev/null 2>&1; then
        log "Your keychain already has the certificate \"$CERTIFICATE\""
        return
    fi
    local keychain work pass
    keychain="$(security login-keychain | sed -E 's/^[[:space:]]*"//; s/"[[:space:]]*$//')"
    work="$(mktemp -d)"
    chmod 700 "$work"
    trap 'rm -rf "$work"' RETURN
    # A certificate that says what it is for and nothing else: signing code, as itself.
    cat > "$work/request.cnf" <<CNF
[req]
distinguished_name = name
x509_extensions = use
prompt = no
[name]
CN = $CERTIFICATE
[use]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF
    # (The system's own openssl: the keychain cannot read what a newer one writes.)
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$work/request.cnf" \
        -keyout "$work/key.pem" -out "$work/certificate.pem" 2>/dev/null
    # The key travels to the keychain in a file that is locked with a word made up for
    # the trip, and is gone again a moment later. In the keychain it cannot be taken out
    # again (-x), and codesign is the one program let near it.
    pass="$(/usr/bin/openssl rand -hex 16)"
    /usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/certificate.pem" -name "$CERTIFICATE" \
        -out "$work/identity.p12" -passout "pass:$pass"
    security import "$work/identity.p12" -k "$keychain" -f pkcs12 -P "$pass" -x -T /usr/bin/codesign >/dev/null
    log "Made the certificate \"$CERTIFICATE\" in your login keychain (good for ten years)"
    log "The first time it is used, macOS asks for your login password to let codesign sign with it: choose Always Allow"
    log "Now build and install with it: ./install.sh"
}

step_uninstall() {
    if running; then "$BIN" quit >/dev/null 2>&1 || pkill -f "$BIN" || true; fi
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    rm -f "$AGENT"
    if [[ -L $LINK ]]; then rm -f "$LINK"; fi
    rm -rf "$APP"
    log "Removed the app, its login item and the wholescreen command"
    log "What macOS allowed it can go too: tccutil reset Accessibility $LABEL; tccutil reset ScreenCapture $LABEL"
    if security find-certificate -c "$CERTIFICATE" >/dev/null 2>&1; then
        log "The certificate \"$CERTIFICATE\" is still in your login keychain; Keychain Access can delete it"
    fi
    log "Settings, scratchpad and groups are still in ~/Library/Application Support/Wholescreen"
}

[[ $(uname) == Darwin ]] || die "Wholescreen is for macOS."
if (( $# == 0 )); then set -- app; fi
for step in "$@"; do
    case "$step" in
        app) step_app ;;
        login) step_login ;;
        certificate) step_certificate ;;
        uninstall) step_uninstall ;;
        -h|--help|help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//' ;;
        *) die "unknown step: $step (see ./install.sh help)" ;;
    esac
done
