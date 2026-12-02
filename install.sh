#!/bin/zsh
# Installs SiteHours as a root LaunchDaemon:   sudo ./install.sh
# Builds as you, opens the setup page in your browser (starting from what is
# installed), checks the result, installs, starts, and waits for the first
# self test. Run it again to change your sites and hours; sites added with
# `sitehours add` stay. With a file, `sudo ./install.sh my.json` skips the page.
set -u

SRC="${0:A:h}"
CONFIG="${1:-}"
LABEL=io.github.pm920.sitehours
BIN=/usr/local/bin/sitehours
HOME_DIR="/Library/Application Support/SiteHours"
DAEMON="/Library/LaunchDaemons/$LABEL.plist"

die() { print -r -- "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Run it with sudo: sudo ./install.sh"
USER_NAME=${SUDO_USER:-}
[[ -n $USER_NAME && $USER_NAME != root ]] || die "Run it with sudo from your own account, not as root."
[[ -z $CONFIG || -f $CONFIG ]] || die "No config at $CONFIG."
if profiles status -type enrollment 2>/dev/null | grep -q 'MDM enrollment: Yes'; then
  die "This Mac is managed by an organisation (MDM). SiteHours writes Chrome's managed policy and /etc/hosts, which would fight with that. Not installed."
fi
USER_HOME=$(dscl . -read "/Users/$USER_NAME" NFSHomeDirectory | awk '{print $2}')

print "Building..."
( cd "$SRC" && sudo -H -u "$USER_NAME" swift build -c release -q ) || die "Build failed. The Xcode Command Line Tools are needed: xcode-select --install"
BUILT="$SRC/.build/release/sitehours"
if [[ -z $CONFIG ]]; then
  CONFIG="$SRC/config.json"
  sudo -u "$USER_NAME" "$BUILT" setup "$CONFIG" "$SRC/setup/index.html" || die "Nothing installed."
fi
CONFIG="${CONFIG:A}"
"$BUILT" check "$CONFIG" || die "Not installed."

# A running copy goes first. bootout returns before the old daemon has exited,
# and bootstrapping meanwhile fails with "5: Input/output error".
launchctl bootout "system/$LABEL" 2>/dev/null
for w in {1..40}; do launchctl print "system/$LABEL" >/dev/null 2>&1 || break; sleep 0.5; done

mkdir -p /usr/local/bin "$HOME_DIR"
install -o root -g wheel -m 755 "$BUILT" "$BIN"
chown root:wheel "$HOME_DIR"; chmod 755 "$HOME_DIR"
install -o root -g wheel -m 644 "$CONFIG" "$HOME_DIR/config.json"
print -r -- "$USER_NAME" > "$HOME_DIR/user"; chmod 644 "$HOME_DIR/user"
rm -f "$HOME_DIR/status.json" "$HOME_DIR/pause-request"
sudo -u "$USER_NAME" mkdir -p "$USER_HOME/Library/Application Support/SiteHours"

cat > "$DAEMON" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$BIN</string><string>run</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$HOME_DIR/log.txt</string>
  <key>StandardErrorPath</key><string>$HOME_DIR/log.txt</string>
</dict></plist>
PL
chown root:wheel "$DAEMON"; chmod 644 "$DAEMON"
launchctl bootstrap system "$DAEMON" || die "launchctl could not start SiteHours."

print "Installed. Waiting for the trusted time and the first self test..."
for w in {1..90}; do
  grep -q '"selfTest":"ok"' "$HOME_DIR/status.json" 2>/dev/null && grep -q '"trustedTime"' "$HOME_DIR/status.json" && break
  sleep 1
done
print
"$BIN" status
print
print "Quit Chrome once (Cmd+Q) and open it again, so it reads its new policy."
