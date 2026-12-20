#!/bin/bash
# Builds PortKnocker.app and installs it into /Applications.
# Usage: ./build.sh               -> build, remove older copies, install into /Applications, launch
#        ./build.sh --build-only  -> build only (into a temporary folder)
#
# The app is built outside the project folder: ~/Documents is often synced with iCloud Drive,
# which adds its own file attributes to .app bundles and breaks code signing.
#
# Signing: on the first run the script creates a local self-signed certificate in its own
# keychain and signs every build with it. macOS then treats new builds as the same app,
# so Launch at Login and the Local Network permission are kept.
set -Eeuo pipefail
trap 'echo "ERROR: build.sh stopped at line $LINENO while running: $BASH_COMMAND" >&2' ERR
cd "$(dirname "$0")"
PROJECT_DIR=$(pwd -P)

BUNDLE_ID="local.portknocker"
APP_NAME="PortKnocker.app"
BUILD_DIR="${TMPDIR:-/tmp}"
BUILD_DIR="${BUILD_DIR%/}/portknocker-build"
APP="$BUILD_DIR/$APP_NAME"
DEST="/Applications/$APP_NAME"
ARCH="$(uname -m)"

SIGN_DIR="${PORTKNOCKER_SIGN_DIR:-$HOME/Library/Application Support/PortKnocker}"
SIGN_KC="$SIGN_DIR/signing.keychain-db"
SIGN_KC_PASS="portknocker-local-signing"   # only protects the key used to sign this app
SIGN_CN="PortKnocker Local Code Signing"
SIGN_HASH=""

# --- Signing certificate ----------------------------------------------------------------

find_identity() {
  security unlock-keychain -p "$SIGN_KC_PASS" "$SIGN_KC" 2>/dev/null || return 1
  SIGN_HASH=$(security find-certificate -c "$SIGN_CN" -Z "$SIGN_KC" 2>/dev/null \
              | awk '/SHA-1 hash:/ { print $3; exit }')
  [[ -n $SIGN_HASH ]]
}

create_identity() {
  echo "Creating a local code signing certificate (one time only)..."
  mkdir -p "$SIGN_DIR"
  chmod 700 "$SIGN_DIR"
  rm -f "$SIGN_KC"

  local tmp
  tmp=$(mktemp -d)
  cat > "$tmp/req.cnf" <<EOF
[req]
distinguished_name = dn
prompt = no
x509_extensions = ext
[dn]
CN = $SIGN_CN
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF
  # Use /usr/bin/openssl (LibreSSL): `security` imports its PKCS#12 files without trouble.
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$tmp/req.cnf" \
    -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$SIGN_CN" \
    -out "$tmp/id.p12" -passout pass:"$SIGN_KC_PASS"

  # create-keychain adds the new keychain to the search list. Save the list and restore it,
  # so your keychains stay untouched (codesign gets the keychain path via --keychain).
  local saved=() line
  while IFS= read -r line; do
    line=${line#*\"}; line=${line%\"*}
    [[ -n $line ]] && saved+=("$line")
  done < <(security list-keychains -d user)

  security create-keychain -p "$SIGN_KC_PASS" "$SIGN_KC"
  if (( ${#saved[@]} > 0 )); then security list-keychains -d user -s "${saved[@]}"; fi
  security set-keychain-settings "$SIGN_KC"            # no auto-lock
  security unlock-keychain -p "$SIGN_KC_PASS" "$SIGN_KC"
  security import "$tmp/id.p12" -k "$SIGN_KC" -P "$SIGN_KC_PASS" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k "$SIGN_KC_PASS" "$SIGN_KC" >/dev/null
  rm -rf "$tmp"
}

sign_app() {
  if find_identity || { create_identity && find_identity; }; then
    codesign --force --sign "$SIGN_HASH" --keychain "$SIGN_KC" --identifier "$BUNDLE_ID" "$1"
    echo "Signed with the local certificate \"${SIGN_CN}\"."
  else
    echo "WARNING: couldn't use the local certificate, falling back to ad-hoc signing." >&2
    codesign --force --sign - --identifier "$BUNDLE_ID" "$1"
  fi
  codesign --verify --strict "$1"
}

designated_requirement() {
  [[ -d $1 ]] || return 0
  codesign -d -r- "$1" 2>&1 | sed -n 's/^designated => //p'
}

# --- Removing older copies ----------------------------------------------------------------

remove_old_copies() {
  local candidates=() p id
  while IFS= read -r p; do
    [[ -n $p ]] && candidates+=("$p")
  done < <(mdfind "kMDItemCFBundleIdentifier == '$BUNDLE_ID'" 2>/dev/null)
  candidates+=("/Applications/$APP_NAME" "$HOME/Applications/$APP_NAME" "$PROJECT_DIR/build/$APP_NAME")

  for p in "${candidates[@]}"; do
    [[ -d $p ]] || continue
    # Skip temporary folders (the fresh build lives there).
    case $p in
      "$BUILD_DIR"/*|/tmp/*|/private/tmp/*|/var/folders/*|/private/var/folders/*) continue ;;
    esac
    id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$p/Contents/Info.plist" 2>/dev/null || true)
    [[ $id == "$BUNDLE_ID" ]] || continue   # only ever remove copies of this app
    echo "Removing older copy: $p"
    rm -rf "$p" || echo "  WARNING: couldn't remove $p - please delete it manually." >&2
  done
  rmdir "$PROJECT_DIR/build" 2>/dev/null || true
}

# --- Version ------------------------------------------------------------------------------
# ../VERSION holds the release version (e.g. 2.0), edited by hand for new releases.
# BUILD_NUMBER is increased automatically after every successful build.

VERSION=$(tr -d ' \t\r\n' < ../VERSION)
[[ $VERSION =~ ^[0-9]+(\.[0-9]+)*$ ]] || { echo "Invalid VERSION file: '$VERSION'" >&2; exit 1; }
LAST_BUILD=$(tr -d ' \t\r\n' < BUILD_NUMBER 2>/dev/null || echo 0)
[[ $LAST_BUILD =~ ^[0-9]+$ ]] || LAST_BUILD=0
BUILD_NUMBER=$(( LAST_BUILD + 1 ))

# --- Build --------------------------------------------------------------------------------

rm -rf "$BUILD_DIR"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "Compiling..."
swiftc -O -swift-version 5 \
  -target "${ARCH}-apple-macos13.0" \
  -o "$APP/Contents/MacOS/PortKnocker" \
  App/Sources/*.swift

cp App/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy \
  -c "Set :CFBundleShortVersionString $VERSION" \
  -c "Set :CFBundleVersion $BUILD_NUMBER" \
  "$APP/Contents/Info.plist"
# Connections live in MacOS/.config of this project (git ignores it).
# PORTKNOCKER_DIR = another folder (the built-in updater passes the one in use).
CONF_DIR="${PORTKNOCKER_DIR:-$PROJECT_DIR/.config}"
mkdir -p "$CONF_DIR"
chmod 700 "$CONF_DIR"
plutil -replace PKConnectionsFolder -string "$CONF_DIR" "$APP/Contents/Info.plist"
cp App/Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
xattr -cr "$APP"
sign_app "$APP"
echo "$BUILD_NUMBER" > BUILD_NUMBER
echo "Built: $APP"
echo "Version $VERSION (build $BUILD_NUMBER)"
echo "Connections folder: $CONF_DIR"

[[ "${1:-}" == "--build-only" ]] && exit 0

# --- Install ------------------------------------------------------------------------------

echo "Quitting the running copy (if any)..."
# -a: also when this script was started by the app itself (update from the menu).
pkill -a -x PortKnocker 2>/dev/null && sleep 1 || true

old_req=$(designated_requirement "$DEST")
echo "Looking for older copies..."
remove_old_copies

echo "Copying to $DEST ..."
if ! ditto "$APP" "$DEST"; then
  echo "Couldn't copy the app to /Applications." >&2
  echo "If macOS showed an \"App Management\" message, allow your terminal app in:" >&2
  echo "System Settings > Privacy & Security > App Management, then run ./build.sh again." >&2
  echo "The built app is here: $APP (you can also drag it to Applications in Finder)." >&2
  exit 1
fi
codesign --verify --strict "$DEST"
# Refresh Launch Services so Finder and Spotlight pick up the new icon right away.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
  -f "$DEST" >/dev/null 2>&1 || true
touch "$DEST"
new_req=$(designated_requirement "$DEST")
rm -rf "$BUILD_DIR"

if [[ -n $old_req && $old_req != "$new_req" ]]; then
  echo "New signature - if PortKnocker was in Login Items, turn it on again in the menu."
fi

open "$DEST"
echo "Installed to $DEST and launched - look for the padlock icon in the menu bar."
