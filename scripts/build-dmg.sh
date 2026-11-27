#!/usr/bin/env bash
#
# Builds dist/Notie-<version>.dmg without a paid Apple developer account.
#
#   ./scripts/build-dmg.sh                 build from source, then make the DMG
#   ./scripts/build-dmg.sh /path/Notie.app use an app you already built (e.g. from Xcode)
#
# Needs macOS with Xcode command line tools. Run it from a normal logged-in
# desktop session (it uses Finder once to lay out the DMG window).
#
# Privacy: the build runs on a COPY of the source inside a random temp folder,
# so no path containing your user name ends up in the binary. The finished app
# is scanned for your user name, home path, e-mail addresses and secret-looking
# strings, and the script aborts if it finds any. The app is signed ad-hoc
# ("-"): no Apple ID, team ID or certificate is embedded.

set -euo pipefail

APP_NAME="Notie"
VOL_NAME="Notie"
BUNDLE_ID="com.nikolicfi.Notie"

# DMG window: content size matches dmg/background.png (660x400)
WIN_W=660; WIN_H=400; WIN_TITLEBAR=28
APP_POS_X=180;  APP_POS_Y=210      # icon centres, same coordinate system as the background
LINK_POS_X=480; LINK_POS_Y=210
ICON_SIZE=128

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST="$ROOT/dist"
SUPPLIED_APP="${1:-}"

say()  { printf '\n==> %s\n' "$*"; }
die()  { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

[[ "$(uname)" == "Darwin" ]] || die "This script only runs on macOS."
for tool in hdiutil osascript codesign ditto xattr /usr/libexec/PlistBuddy; do
  command -v "$tool" >/dev/null 2>&1 || [[ -x "$tool" ]] || die "Missing tool: $tool"
done
[[ -f "$ROOT/dmg/background.png" && -f "$ROOT/dmg/background@2x.png" ]] || die "dmg/background*.png not found."

# ---- temp workspace (random path, no user name in it) ----------------------
WORK="$(mktemp -d "${TMPDIR:-/tmp}/notie-build.XXXXXX")"
MOUNT=""
cleanup() {
  if [[ -n "$MOUNT" && -d "$MOUNT" ]]; then hdiutil detach "$MOUNT" -force >/dev/null 2>&1 || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

STAGE="$WORK/stage"
mkdir -p "$STAGE" "$DIST"

# ---- 1. get the .app --------------------------------------------------------
if [[ -n "$SUPPLIED_APP" ]]; then
  [[ -d "$SUPPLIED_APP" && "$SUPPLIED_APP" == *.app ]] || die "Not an .app bundle: $SUPPLIED_APP"
  say "Using supplied app"
  BUILT_APP="$SUPPLIED_APP"
else
  say "Building $APP_NAME (Release, universal, unsigned)"
  command -v xcodebuild >/dev/null 2>&1 || die "xcodebuild not found. Install Xcode."
  SRC="$WORK/src"
  mkdir -p "$SRC"
  # Copy only what the build needs: no .git, no xcuserdata, no old builds
  rsync -a \
    --exclude '.git' --exclude 'xcuserdata' --exclude '*.xcuserstate' \
    --exclude 'dist' --exclude 'build' --exclude 'DerivedData' --exclude '.DS_Store' \
    "$ROOT/" "$SRC/"

  ( cd "$SRC" && xcodebuild \
      -project "$APP_NAME.xcodeproj" \
      -scheme "$APP_NAME" \
      -configuration Release \
      -destination 'generic/platform=macOS' \
      -derivedDataPath "$WORK/DerivedData" \
      ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
      CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY="" \
      DEVELOPMENT_TEAM="" \
      GCC_GENERATE_DEBUGGING_SYMBOLS=NO DEBUG_INFORMATION_FORMAT="" \
      COPY_PHASE_STRIP=YES STRIP_INSTALLED_PRODUCT=YES STRIP_STYLE=all \
      DEPLOYMENT_POSTPROCESSING=YES \
      build >"$WORK/xcodebuild.log" 2>&1 ) \
    || { tail -n 40 "$WORK/xcodebuild.log"; die "xcodebuild failed (last lines above)."; }

  BUILT_APP="$WORK/DerivedData/Build/Products/Release/$APP_NAME.app"
  [[ -d "$BUILT_APP" ]] || die "Build finished but $APP_NAME.app was not found."
fi

# ---- 2. clean copy ----------------------------------------------------------
say "Preparing a clean copy of the app"
APP="$STAGE/$APP_NAME.app"
ditto --norsrc --noextattr --noqtn "$BUILT_APP" "$APP"
xattr -cr "$APP"
find "$APP" \( -name '.DS_Store' -o -name '*.dSYM' -o -name '*.xcuserstate' -o -name 'xcuserdata' \) -prune -exec rm -rf {} +

PLIST="$APP/Contents/Info.plist"
[[ -f "$PLIST" ]] || die "Info.plist missing."
# Drop the build machine's macOS build number
/usr/libexec/PlistBuddy -c "Delete :BuildMachineOSBuild" "$PLIST" 2>/dev/null || true

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
ID_IN_APP="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
[[ "$ID_IN_APP" == "$BUNDLE_ID" ]] || die "Bundle ID is '$ID_IN_APP', expected '$BUNDLE_ID'."

# ---- 3. ad-hoc sign (no Apple ID, no team ID, no certificate) --------------
say "Signing ad-hoc"
codesign --force --deep --sign - --timestamp=none "$APP"
codesign --verify --deep --strict "$APP" || die "Signature check failed."
if codesign -dvv "$APP" 2>&1 | grep -E 'TeamIdentifier=' | grep -qv 'not set'; then
  die "A team identifier ended up in the signature."
fi
if codesign -d --entitlements - "$APP" 2>/dev/null | grep -q 'com.apple.security.application-groups'; then
  die "Unexpected entitlements in the app."
fi

# ---- 4. privacy / security scan --------------------------------------------
say "Scanning the app for personal data and secrets"
LEAKS=0
scan() {   # scan <label> <fixed-string>
  [[ -n "$2" && ${#2} -ge 3 ]] || return 0
  if grep -aFrl -- "$2" "$APP" >/dev/null 2>&1; then
    printf '  FOUND %s inside the app bundle\n' "$1" >&2; LEAKS=1
  fi
}
scan "your home path"       "$HOME"
scan "'/Users/' path"       "/Users/"
scan "your account name"    "$(id -un)"
scan "your full name"       "$(id -F 2>/dev/null || true)"
scan "this Mac's host name" "$(scutil --get LocalHostName 2>/dev/null || hostname -s)"
scan "a build temp path"    "$WORK"
# e-mail look-alikes (ignores image names such as icon@2x.png)
if grep -aEroh -- '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' "$APP" 2>/dev/null \
     | grep -vE '@[0-9]+x\.' | grep -q .; then
  printf '  FOUND something that looks like an e-mail address\n' >&2; LEAKS=1
fi
if grep -aEr -- 'ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN [A-Z ]*PRIVATE KEY|sk-[A-Za-z0-9]{20,}' "$APP" >/dev/null 2>&1; then
  printf '  FOUND something that looks like a secret or private key\n' >&2; LEAKS=1
fi
if find "$APP" \( -name '*.dSYM' -o -name '*.p12' -o -name '*.mobileprovision' -o -name 'embedded.provisionprofile' -o -name '.git' -o -name '.env' \) | grep -q .; then
  printf '  FOUND debug symbols, certificates or repo files inside the app\n' >&2; LEAKS=1
fi
[[ $LEAKS -eq 0 ]] || die "Privacy scan failed. Nothing was written to dist/."
echo "  clean"

# ---- 5. build the DMG -------------------------------------------------------
say "Creating the DMG"
ln -s /Applications "$STAGE/Applications"
mkdir "$STAGE/.background"
if command -v tiffutil >/dev/null 2>&1; then
  tiffutil -cathidpicheck "$ROOT/dmg/background.png" "$ROOT/dmg/background@2x.png" \
    -out "$STAGE/.background/background.tiff" >/dev/null 2>&1
  BG_FILE="background.tiff"
else
  cp "$ROOT/dmg/background.png" "$STAGE/.background/background.png"
  BG_FILE="background.png"
fi

# Volume icon = the app icon
ICON_SRC="$ROOT/Notie/Assets.xcassets/AppIcon.appiconset"
if command -v iconutil >/dev/null 2>&1 && command -v sips >/dev/null 2>&1 && [[ -f "$ICON_SRC/image4.png" ]]; then
  ICONSET="$WORK/vol.iconset"; mkdir -p "$ICONSET"
  for pair in "16:icon_16x16" "32:icon_16x16@2x" "32:icon_32x32" "64:icon_32x32@2x" \
              "128:icon_128x128" "256:icon_128x128@2x" "256:icon_256x256" "512:icon_256x256@2x" "512:icon_512x512"; do
    sips -z "${pair%%:*}" "${pair%%:*}" "$ICON_SRC/image4.png" --out "$ICONSET/${pair##*:}.png" >/dev/null 2>&1 || true
  done
  iconutil -c icns "$ICONSET" -o "$STAGE/.VolumeIcon.icns" >/dev/null 2>&1 || rm -f "$STAGE/.VolumeIcon.icns"
fi

RW_DMG="$WORK/rw.dmg"
SIZE_MB=$(( $(du -sm "$STAGE" | cut -f1) + 20 ))
hdiutil create -srcfolder "$STAGE" -volname "$VOL_NAME" -fs HFS+ -format UDRW -size "${SIZE_MB}m" -ov "$RW_DMG" >/dev/null

# Mount at a fixed, private path so we never touch another volume
MP="/Volumes/$VOL_NAME"
[[ ! -e "$MP" ]] || die "'$MP' already exists. Eject any open Notie disk image and run again."
hdiutil attach "$RW_DMG" -readwrite -noverify -noautoopen -mountpoint "$MP" >/dev/null
MOUNT="$MP"   # only set after our own attach, so cleanup never ejects someone else's disk

if [[ -f "$MOUNT/.VolumeIcon.icns" ]] && command -v SetFile >/dev/null 2>&1; then
  SetFile -c icnC "$MOUNT/.VolumeIcon.icns" 2>/dev/null || true
  SetFile -a C "$MOUNT" 2>/dev/null || true
fi

say "Laying out the DMG window (Finder will flash briefly)"
osascript <<APPLESCRIPT >/dev/null
tell application "Finder"
  tell disk "$VOL_NAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, $((200 + WIN_W)), $((120 + WIN_H + WIN_TITLEBAR))}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to $ICON_SIZE
    set text size of viewOptions to 13
    set background picture of viewOptions to file ".background:$BG_FILE"
    set position of item "$APP_NAME.app" of container window to {$APP_POS_X, $APP_POS_Y}
    set position of item "Applications" of container window to {$LINK_POS_X, $LINK_POS_Y}
    update without registering applications
    delay 2
    close
  end tell
end tell
APPLESCRIPT

# Give Finder a moment to write .DS_Store, then remove volume housekeeping folders
sleep 2
rm -rf "$MOUNT/.fseventsd" "$MOUNT/.Trashes" 2>/dev/null || true
sync
hdiutil detach "$MOUNT" >/dev/null || hdiutil detach "$MOUNT" -force >/dev/null
MOUNT=""

OUT="$DIST/$APP_NAME-$VERSION.dmg"
rm -f "$OUT"
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$OUT" >/dev/null
( cd "$DIST" && shasum -a 256 "$(basename "$OUT")" > "$(basename "$OUT").sha256" )

# ---- 6. final check of the finished DMG ------------------------------------
say "Checking the finished DMG"
VERIFY_MOUNT="$WORK/verify"
mkdir -p "$VERIFY_MOUNT"
hdiutil attach "$OUT" -readonly -nobrowse -noautoopen -mountpoint "$VERIFY_MOUNT" >/dev/null
MOUNT="$VERIFY_MOUNT"
if grep -aFrl -- "$HOME" "$VERIFY_MOUNT/$APP_NAME.app" >/dev/null 2>&1; then
  hdiutil detach "$VERIFY_MOUNT" >/dev/null 2>&1 || true; MOUNT=""
  rm -f "$OUT" "$OUT.sha256"
  die "Your home path was found inside the DMG. The DMG was deleted."
fi
hdiutil detach "$VERIFY_MOUNT" >/dev/null; MOUNT=""

say "Done"
echo "  $OUT"
echo "  $OUT.sha256"
echo
echo "First launch on another Mac: right-click Notie, choose Open"
echo "(the app is not notarized because that needs a paid developer account)."
