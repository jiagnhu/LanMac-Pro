#!/bin/bash
# Builds, signs and packages the macOS app for GitHub releases. The app updates itself
# from the latest release, so the file name, tag and version must agree.
#
# LANMAC_SIGN_IDENTITY="Apple Development: ..." ./release_mac.sh notes.md            package only
# LANMAC_SIGN_IDENTITY="Apple Development: ..." ./release_mac.sh notes.md --publish  and publish it
set -euo pipefail

fail() { echo "LanMac Pro: $*" >&2; exit 1; }
src="$(cd "$(dirname "$0")" && pwd -P)"
root="$(cd "$src/../.." && pwd -P)"
notes="${1:-}"
[ -s "$notes" ] || fail "Usage: release_mac.sh <release notes file> [--publish]"
notes="$(cd "$(dirname "$notes")" && pwd -P)/$(basename "$notes")"
case "${2:-}" in ""|--publish) ;; *) fail "Unknown option: $2" ;; esac
[ -n "${LANMAC_SIGN_IDENTITY:-}" ] || fail "Set LANMAC_SIGN_IDENTITY. Installed apps refuse an update signed by anyone else."

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
app="$stage/LanMac Pro.app"
easytier="${LANMAC_EASYTIER_DIR:-/Applications/LanMac Pro.app/Contents/MacOS}"
LANMAC_BUILD_ONLY=1 LANMAC_APP_PATH="$app" LANMAC_EASYTIER_DIR="$easytier" /bin/bash "$src/build_mac_app.command"
version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
/usr/bin/codesign -d -r- "$app" 2>/dev/null | grep -q 'certificate leaf' || fail "Sign with a certificate. Installed apps refuse anything else."
bundled="$("$app/Contents/MacOS/easytier-core" --version | awk '{print $2}')" # such as 2.6.4-8428a89d
grep -qF "v${bundled%%-*}" "$app/Contents/Resources/Licenses/EasyTier.txt" && grep -qF "commit ${bundled#*-}" "$app/Contents/Resources/Licenses/EasyTier.txt" ||
    fail "licenses/EasyTier.txt is not about the EasyTier in the package, $bundled."
[ -z "$(find "$app" -name 'mesh.conf' -o -name '*.toml')" ] || fail "The package contains private network settings."

mkdir -p "$root/dist"
zip="$root/dist/LanMac-Pro-$version-mac-$(uname -m).zip"
rm -f "$zip"
ditto -c -k --norsrc --keepParent "$app" "$zip"
ditto -x -k "$zip" "$stage/check"
/usr/bin/codesign --verify --deep --strict "$stage/check/LanMac Pro.app"
# What the app reads to find updates.
feed="$root/dist/latest-mac.json"
LC_ALL=en_US.UTF-8 /usr/bin/python3 - "$version" "$notes" "$zip" "$(uname -m)" "$(/usr/bin/plutil -extract LSMinimumSystemVersion raw "$app/Contents/Info.plist")" > "$feed" <<'PY'
import hashlib, json, os, sys
version, notes, package, arch, minimum = sys.argv[1:]
data = open(package, "rb").read()
url = "https://github.com/jiagnhu/LanMac-Pro/releases/download/v%s/%s" % (version, os.path.basename(package))
print(json.dumps({"version": version, "notes": open(notes, encoding="utf-8").read().strip(), "minimumSystem": minimum,
                  "files": {arch: {"url": url, "size": len(data), "sha256": hashlib.sha256(data).hexdigest()}}}, ensure_ascii=False))
PY
echo "Packaged $zip"
[ "${2:-}" = --publish ] || exit 0

cd "$root"
[ -z "$(git status --porcelain)" ] || fail "Commit your changes first. A release must match a commit."
commit="$(git rev-parse HEAD)"
git fetch -q origin
git merge-base --is-ancestor "$commit" origin/main || fail "Push this commit to main first."
if gh release view "v$version" >/dev/null 2>&1; then
    gh release upload "v$version" "$zip" "$feed" --clobber
else
    gh release create "v$version" "$zip" "$feed" --target "$commit" --title "LanMac Pro $version" --notes-file "$notes"
fi
gh release view "v$version" --json assets --jq '.assets[].name' | grep -qx latest-win.json ||
    echo "Next, run release_win.ps1 for $version. Until then, Windows finds no updates: apps only look at the latest release."
