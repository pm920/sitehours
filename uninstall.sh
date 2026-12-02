#!/bin/zsh
# Removes SiteHours completely:   sudo ./uninstall.sh
# This is the only way off. It needs your admin password on purpose: nothing
# can stop you, but you have to mean it.
set -u

LABEL=io.github.pm920.sitehours
HOME_DIR="/Library/Application Support/SiteHours"

[[ $EUID -eq 0 ]] || { print "Run it with sudo: sudo ./uninstall.sh" >&2; exit 1; }
USER_NAME=$(cat "$HOME_DIR/user" 2>/dev/null)

# On SIGTERM the daemon writes everything shut once more; edit only after that.
launchctl bootout "system/$LABEL" 2>/dev/null
for w in {1..40}; do pgrep -qx sitehours || break; sleep 0.5; done

rm -f "/Library/LaunchDaemons/$LABEL.plist" /usr/local/bin/sitehours
sed -i '' '/^# >>> SiteHours: /,/^# <<< SiteHours$/d' /private/etc/hosts
pfctl -a com.apple/sitehours -F rules 2>/dev/null
[[ -f "$HOME_DIR/pf-token" ]] && pfctl -X "$(cat "$HOME_DIR/pf-token")" 2>/dev/null
if [[ -n $USER_NAME ]]; then
  rm -f "/Library/Managed Preferences/$USER_NAME/com.google.Chrome.plist"
  USER_HOME=$(dscl . -read "/Users/$USER_NAME" NFSHomeDirectory | awk '{print $2}')
  rm -rf "$USER_HOME/Library/Application Support/SiteHours"
fi
rm -rf "$HOME_DIR"
killall cfprefsd 2>/dev/null
dscacheutil -flushcache; killall -HUP mDNSResponder

print "SiteHours is gone. Quit Chrome (Cmd+Q) and open it again to drop its policy."
