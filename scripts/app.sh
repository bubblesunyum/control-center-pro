#!/bin/bash
# Assembles Control Center Pro's .app bundle around the SwiftPM binary, and
# optionally launches it.
#
#   scripts/app.sh                        # build + assemble, print the bundle path
#   scripts/app.sh --launch               # ... and restart the running copy
#   scripts/app.sh --launch --show-panel  # ... with the panel already open
#   scripts/app.sh --edit-mode            # ... open, and in edit mode
#   scripts/app.sh --show-settings        # ... with the Settings window open
#   scripts/app.sh --show-shelf           # ... with the floating shelf open
#   scripts/app.sh --release              # optimized build
#
# build.sh at the repo root is upstream's and stays upstream's: it hand-rolls a
# swiftc build of the Vorssaint executable target, which this fork replaced with
# a library. Editing it would make every upstream merge a conflict for a build
# path we don't use. This is CCP's, it is twenty lines, and it goes through
# SwiftPM like the gate does.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="Control Center Pro"
EXECUTABLE=ControlCenterPro
BUNDLE="build/$APP_NAME.app"

CONFIGURATION=debug
LAUNCH=0
APP_ARGS=()
for arg in "$@"; do
  case "$arg" in
    --release)    CONFIGURATION=release ;;
    --launch)     LAUNCH=1 ;;
    --show-panel) LAUNCH=1; APP_ARGS+=(--show-panel) ;;
    --edit-mode)  LAUNCH=1; APP_ARGS+=(--show-panel --edit-mode) ;;
    --show-settings) LAUNCH=1; APP_ARGS+=(--show-settings) ;;
    --show-shelf) LAUNCH=1; APP_ARGS+=(--show-shelf) ;;
    *) echo "unknown flag: $arg" >&2; exit 2 ;;
  esac
done

# `pkill` only sends the signal, and `open` on an .app that is still running
# reactivates the old process instead of launching the new binary — silently
# showing a stale build. Worse, LaunchServices unregisters the dead bundle
# asynchronously after `pgrep` goes quiet, so `open` can catch the stale entry
# and fail with `_LSOpenURLsWithCompletionHandler() failed with error -600`
# (procNotFound). Wait for it to actually go.
quit_app() {
  pkill -f "/Contents/MacOS/$EXECUTABLE" 2>/dev/null || true
  local waited=0
  while pgrep -f "/Contents/MacOS/$EXECUTABLE" > /dev/null 2>&1; do
    sleep 0.1
    waited=$((waited + 1))
    if [ "$waited" -gt 50 ]; then
      echo "the running app did not exit after 5s" >&2
      return 1
    fi
  done
}

# Launches the freshly assembled bundle. `open -n` forces a new instance
# rather than reactivating a stale LaunchServices registration, and the retry
# covers the window where LS still points at the just-quit PID. `--args` is
# only passed when there are app args — a bare `--args` confuses `open` and
# surfaces as the same -600 (ccp-qahu).
restart_app() {
  local bundle="$1"
  quit_app || return 1
  # `pgrep` going quiet is not LS unregistering; give it a beat.
  sleep 0.5
  local attempt=0
  while (( attempt < 3 )); do
    if (( ${#APP_ARGS[@]} > 0 )); then
      if open -n "$bundle" --args "${APP_ARGS[@]}"; then return 0; fi
    else
      if open -n "$bundle"; then return 0; fi
    fi
    attempt=$((attempt + 1))
    sleep 0.5
  done
  echo "open failed after 3 attempts" >&2
  return 1
}

# Quit before the build so LaunchServices has the whole compile to forget the
# old registration; the pre-launch `quit_app` inside `restart_app` is then a
# quick no-op safety net.
if (( LAUNCH )); then
  quit_app
fi

# SwiftPM never re-scans the psymail-mini path dependency for added/removed
# files (psy-rfun) — refresh the cached plan first, or the build below fails
# against new sources with "cannot find in scope".
scripts/ensure-fresh-plan.sh

swift build -c "$CONFIGURATION" --product "$EXECUTABLE" > /tmp/ccp-app-build.log 2>&1 || {
  echo "build failed — see /tmp/ccp-app-build.log" >&2
  grep -E "error:" /tmp/ccp-app-build.log | sort -u | head -8 >&2
  exit 1
}
BINARY_DIR="$(swift build -c "$CONFIGURATION" --show-bin-path)"
BINARY="$BINARY_DIR/$EXECUTABLE"

rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp "$BINARY" "$BUNDLE/Contents/MacOS/$EXECUTABLE"
cp AppBundle/Info.plist "$BUNDLE/Contents/Info.plist"

# SwiftPM resource bundles (CCPUI's NoteEditor page, etc.). The generated
# Bundle.module accessor looks for <Product>_<Target>.bundle under
# Bundle.main.resourceURL, but the assembly above only copied the binary —
# so the app died on launch with "unable to find bundle named ..._CCPUI".
for resource_bundle in "$BINARY_DIR"/*.bundle; do
  [ -e "$resource_bundle" ] || break
  cp -R "$resource_bundle" "$BUNDLE/Contents/Resources/"
done

# The mail widget's OAuth client credentials, if this checkout has them. They are
# merged in here rather than living in AppBundle/Info.plist because that file is
# tracked and these are a credential. Absent, the app still builds and runs — the
# widget just has nothing to sign in with. See AppBundle/Secrets.example.plist.
if [ -f AppBundle/Secrets.plist ]; then
  while IFS= read -r key; do
    value="$(/usr/libexec/PlistBuddy -c "Print :$key" AppBundle/Secrets.plist)"
    # Set first, Add only if the key is new. A bare Add exits 1 on a key the
    # tracked Info.plist already carries, and under `set -e` that aborts the
    # assembly here — no PkgInfo, no signing — over a name collision.
    /usr/libexec/PlistBuddy -c "Set :$key $value" "$BUNDLE/Contents/Info.plist" 2>/dev/null \
      || /usr/libexec/PlistBuddy -c "Add :$key string $value" "$BUNDLE/Contents/Info.plist" > /dev/null
  done < <(/usr/libexec/PlistBuddy -c "Print" AppBundle/Secrets.plist | sed -n 's/^    \([^ ]*\) = .*/\1/p')
fi
printf 'APPL????' > "$BUNDLE/Contents/PkgInfo"

# Prefer a stable identity so TCC grants (Documents, Accessibility,
# Screen Recording) survive rebuilds. Ad-hoc signatures change the cdhash
# on every build, which makes macOS treat each launch as a new app and
# re-prompt for every folder the WhatsApp organizer would touch (ccp-1kb).
# Order matches build.sh: Developer ID first, then the local self-signed
# "Vorssaint Utils Signing" created by Tools/setup-signing.sh, then ad-hoc.
# --deep throughout: the bundle nests SwiftPM resource bundles (CCPUI's
# NoteEditor page), and a top-level-only signature leaves them unsealed, which
# fails --strict verification and the app won't launch.
developer_id_identity() {
  security find-identity -v -p codesigning 2>/dev/null \
    | grep 'Developer ID Application' | head -1 | sed -E 's/.*"(.*)".*/\1/' || true
}
# Custom keychains lock at logout — only the login keychain auto-unlocks —
# and a locked keychain hides its identities from find-identity, which then
# reads as "identity missing/broken" (and upstream build.sh responds by
# deleting and recreating the keychain, orphaning TCC grants each reboot).
# Unlock with the password setup-signing.sh set, before looking anything up.
security unlock-keychain -p vorssaint-signing \
  "$HOME/Library/Keychains/vorssaint-signing.keychain-db" 2>/dev/null || true
LEGACY_IDENTITY="Vorssaint Utils Signing"
DEVID="$(developer_id_identity)"
if [[ -n "$DEVID" ]]; then
  echo "  signing with Developer ID: $DEVID" >&2
  codesign --force --deep --sign "$DEVID" "$BUNDLE" > /dev/null 2>&1
elif security find-identity -p codesigning 2>/dev/null | grep -q "$LEGACY_IDENTITY"; then
  echo "  signing with $LEGACY_IDENTITY" >&2
  if ! codesign --force --deep --sign "$LEGACY_IDENTITY" "$BUNDLE" > /dev/null 2>&1; then
    # The identity is listed but unusable — invariably the keychain password
    # mismatched again (ccp-2bdz). This used to die silently with codesign's
    # output swallowed; refuse loudly instead, with the fix attached.
    echo "signing with '$LEGACY_IDENTITY' failed — not falling back to ad-hoc." >&2
    echo "  usual cause: the vorssaint-signing keychain password mismatched — prove with:" >&2
    echo "    security unlock-keychain -p vorssaint-signing \"\$HOME/Library/Keychains/vorssaint-signing.keychain-db\"" >&2
    echo "  fix: security delete-keychain \"\$HOME/Library/Keychains/vorssaint-signing.keychain-db\" && ./Tools/setup-signing.sh" >&2
    echo "  keychain state: $(stat -f '%Sm size %z' -t '%Y-%m-%d %H:%M' "$HOME/Library/Keychains/vorssaint-signing.keychain-db" 2>/dev/null || echo missing)" >&2
    exit 1
  fi
else
  if [[ -f "$HOME/Library/Keychains/vorssaint-signing.keychain-db" ]]; then
    # A keychain file exists but the identity isn't listed: the keychain is
    # mid-rot (locked, delisted, or password-mismatched — ccp-2bdz). This is
    # never a fresh clone, so ad-hoc here just orphans TCC grants again.
    echo "signing identity '$LEGACY_IDENTITY' not found, but its keychain exists — not signing ad-hoc." >&2
    echo "  usual fix: security delete-keychain \"\$HOME/Library/Keychains/vorssaint-signing.keychain-db\" && ./Tools/setup-signing.sh" >&2
    echo "  keychain state: $(stat -f '%Sm size %z' -t '%Y-%m-%d %H:%M' "$HOME/Library/Keychains/vorssaint-signing.keychain-db" 2>/dev/null || echo missing)" >&2
    exit 1
  fi
  echo "  signing ad-hoc (no stable identity — run Tools/setup-signing.sh to keep TCC grants across rebuilds)" >&2
  codesign --force --deep --sign - "$BUNDLE" > /dev/null 2>&1
fi

if (( LAUNCH )); then
  restart_app "$BUNDLE"
fi

echo "$BUNDLE"
