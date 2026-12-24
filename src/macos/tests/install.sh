#!/bin/bash
# Installing and updating, with small stand-in apps in a temporary folder and a local
# web server. Set LANMAC_SIGN_IDENTITY to include the update checks. Nothing in
# Applications, the Trash or the installed LanMac Pro is touched.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
out="$(cd "$out" && pwd -P)"
server=""
trap '[ -z "$server" ] || { kill "$server"; wait "$server"; } 2>/dev/null || true; rm -rf "$out"' EXIT
sign_as="${LANMAC_SIGN_IDENTITY:-}"

swiftc -module-cache-path "$out/m1" -parse-as-library AppInstall.swift tests/install/UpdateTestApp.swift -o "$out/app" &
build=$!
swiftc -module-cache-path "$out/m2" -parse-as-library AppInstall.swift tests/install/InstallTests.swift -o "$out/tests"
wait "$build"

# make <folder> <version> <identifier> <identity>
make() {
    local app="$out/$1/LanMac Pro.app"
    mkdir -p "$app/Contents/MacOS"
    cp "$out/app" "$app/Contents/MacOS/Test"
    cp "$out/tests" "$app/Contents/MacOS/tool"
    cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Test</string><key>CFBundleIdentifier</key><string>$3</string>
<key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>$2</string>
<key>LSUIElement</key><true/>${5:-}<key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict></plist>
PLIST
    codesign --force --sign "$4" --identifier "$3" "$app" 2>/dev/null
}
id=local.lanmac.updatetest
make old 5.0 $id "${sign_as:--}"
make new 5.1 $id "${sign_as:--}"
make adhoc 5.1 $id -
make other 5.1 local.lanmac.other "${sign_as:--}"
make broken 5.1 $id "${sign_as:--}" "<key>Broken</key><true/>"
make mislabelled 5.0.5 $id "${sign_as:--}"
mkdir "$out/loose"
for bad in tampered tampered-tool; do mkdir "$out/$bad"; ditto "$out/new/LanMac Pro.app" "$out/$bad/LanMac Pro.app"; done
/usr/bin/plutil -replace LSUIElement -bool false "$out/tampered/LanMac Pro.app/Contents/Info.plist"
cp "$out/app" "$out/tampered-tool/LanMac Pro.app/Contents/MacOS/tool"

[ -n "$sign_as" ] || { "$out/tests" "$out"; exit 0; }
www="$out/www"
mkdir "$www" "$out/nothing"
echo x > "$out/nothing/readme"
port="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
url="http://127.0.0.1:$port"
# release <feed> <tag> <folder>
release() {
    local zip="$www/$1.zip"
    if [ -d "$out/$3/LanMac Pro.app" ]; then ditto -c -k --norsrc --keepParent "$out/$3/LanMac Pro.app" "$zip"; else ditto -c -k --keepParent "$out/$3" "$zip"; fi
    printf '{"version":"%s","minimumSystem":"12.3","files":{"%s":{"url":"%s/%s.zip","size":%s,"sha256":"%s"}}}' \
        "$2" "$(uname -m)" "$url" "$1" "$(stat -f %z "$zip")" "$(shasum -a 256 "$zip" | cut -d' ' -f1)" > "$www/$1.json"
}
release good 5.1 new
release same 5.0 old
release older 4.9.1 old
release broken 5.1 broken
release adhoc 5.1 adhoc
release tampered 5.1 tampered
release mislabelled 5.1 mislabelled
release empty 5.1 nothing
release damaged 5.1 new
printf x | dd of="$www/damaged.zip" bs=1 seek=100 conv=notrunc 2>/dev/null
release gone 5.1 new
rm "$www/gone.zip"
python3 -m http.server "$port" --bind 127.0.0.1 --directory "$www" >/dev/null 2>&1 &
server=$!
for _ in {1..50}; do if curl -fs "$url/good.json" >/dev/null; then break; fi; sleep 0.1; done
"$out/tests" "$out" "$url"

# The whole way: a running app updates itself, quits and comes back as the new version.
# If the new version cannot start, the old one must come back instead.
live() {
    mkdir "$out/live-$1"
    ditto "$out/old/LanMac Pro.app" "$out/live-$1/LanMac Pro.app"
    open -g -n "$out/live-$1/LanMac Pro.app" --args "$url/$1.json" "$out/report-$1"
}
live good
live broken
for _ in {1..600}; do if [ -s "$out/report-good" ] && [ -s "$out/report-broken" ]; then break; fi; sleep 0.1; done
expect() {
    local got; got="$(cat "$out/report-$1" 2>/dev/null || echo nothing reported)"
    [ "$got" = "$2 $out/live-$1/LanMac Pro.app" ] || { echo "FAIL $3: $got"; exit 1; }
    echo "PASS $3"
}
expect good 5.1 "a running app updated itself and came back as the new version"
expect broken 5.0 "a version that does not start is replaced by the previous one"
sleep 10 # Let the relaunch helpers finish before the folder goes away.
