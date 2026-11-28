#!/usr/bin/env bash
# legacy.sh — upgrade from the install that predates the rename to Sift (it was
# called "goblin"). Everything here is a no-op on a machine that never had it.

SIFT_LEGACY_SLUG="goblin"
SIFT_LEGACY_APP_NAME="Merge Goblin"
SIFT_LEGACY_EXEC_NAME="GoblinBar"

_sift_legacy_label() {
  local u; u="$(id -un 2>/dev/null | tr -cd '[:alnum:]._-')"
  printf 'com.%s.%s' "${u:-user}" "$SIFT_LEGACY_SLUG"
}

# sift_migrate_state — move ~/.goblin to ~/.sift. Never overwrites an existing
# ~/.sift, and leaves an explicit SIFT_HOME override alone. Says what it did.
sift_migrate_state() {
  local old="$HOME/.$SIFT_LEGACY_SLUG" new="$HOME/.$SIFT_SLUG"
  [ "$SIFT_HOME" = "$new" ] || return 0
  [ -d "$old" ] && [ ! -e "$new" ] || return 0
  if mv "$old" "$new"; then
    echo "$SIFT_NAME: moved your state $old -> $new" >&2
  else
    echo "$SIFT_NAME: could not move $old to $new" >&2
    return 1
  fi
}

# sift_legacy_cleanup — stop and remove the old scheduler, the old menu bar app
# and its login item, and the old `goblin` command if it points into a goblin
# install. The old state directory is not touched here.
sift_legacy_cleanup() {
  local uid label bar_label plist bar_plist bundle link lsr
  uid="$(id -u)"
  label="$(_sift_legacy_label)"
  bar_label="$label.bar"
  plist="$HOME/Library/LaunchAgents/$label.plist"
  bar_plist="$HOME/Library/LaunchAgents/$bar_label.plist"
  bundle="$HOME/Applications/$SIFT_LEGACY_APP_NAME.app"

  if [ -f "$plist" ] || launchctl print "gui/$uid/$label" >/dev/null 2>&1; then
    launchctl bootout "gui/$uid/$label" 2>/dev/null || true
    launchctl enable "gui/$uid/$label" 2>/dev/null || true
    rm -f "$plist"
    echo "  ✓ old $SIFT_LEGACY_SLUG scheduler removed"
  fi

  if [ -f "$bar_plist" ] || launchctl print "gui/$uid/$bar_label" >/dev/null 2>&1; then
    launchctl bootout "gui/$uid/$bar_label" 2>/dev/null || true
    launchctl enable "gui/$uid/$bar_label" 2>/dev/null || true
    rm -f "$bar_plist"
    echo "  ✓ old $SIFT_LEGACY_SLUG login item removed"
  fi

  if [ -d "$bundle" ]; then
    pkill -f "$bundle/Contents/MacOS/$SIFT_LEGACY_EXEC_NAME" 2>/dev/null || true
    lsr="${LSREGISTER:-/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister}"
    [ -x "$lsr" ] && "$lsr" -u "$bundle" >/dev/null 2>&1
    rm -rf "$bundle"
    echo "  ✓ old $SIFT_LEGACY_APP_NAME.app removed"
  fi

  link="$HOME/.local/bin/$SIFT_LEGACY_SLUG"
  if [ -L "$link" ]; then
    case "$(readlink "$link")" in
      *"$SIFT_LEGACY_SLUG"*) rm -f "$link"; echo "  ✓ old $SIFT_LEGACY_SLUG command unlinked" ;;
    esac
  fi
  return 0
}
