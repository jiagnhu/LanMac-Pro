#!/bin/bash
# Three made-up computers on this Mac, two with one pairing code and one with another, meet
# through the public servers. One of them starts again and must not appear twice. Needs the internet, and
# EasyTier from an installed app.
set -euo pipefail
cd "$(dirname "$0")/.."
tools="${LANMAC_EASYTIER_DIR:-/Applications/LanMac Pro.app/Contents/MacOS}"
dir="$(mktemp -d)"; pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; sleep 1; kill -9 "${pids[@]}" 2>/dev/null || true; rm -rf "$dir"' EXIT
cat > "$dir/main.swift" <<'SWIFT'
import Foundation
let args = CommandLine.arguments
if args[1] == "sees" { // the output of easytier-cli
    guard let mesh = MeshPeer.parse(FileHandle.standardInput.readDataToEndOfFile()), !mesh.local.isEmpty else { print("nothing yet"); exit(0) }
    print("\(mesh.local) sees " + mesh.peers.map { "\($0.name) at \($0.ip), \($0.relayed ? "relayed" : "direct")" }.joined(separator: "; "))
} else if args[1] == "once" { // the same twice, short and in detail, as the app asks for it
    let files = args[2...3].map { try! Data(contentsOf: URL(fileURLWithPath: $0)) }
    var directory = MeshDirectory()
    let plain = MeshPeer.parse(files[0])?.peers ?? [], once = directory.read(files[0], me: UUID().uuidString) { files[1] }?.peers ?? []
    print(plain.count, once.map { "\($0.ip) \($0.id == nil ? "unknown" : "known")" }.joined(separator: ", "))
} else {
    let mesh = MeshIdentity.create()
    for (i, id) in [mesh, MeshIdentity(code: mesh.code)!, .create()].enumerated() {
        try! meshConfig(hostname: "test-\(i)", network: id.name, secret: id.secret, relayOnly: args[2] == "relay", instance: meshInstance(of: UUID().uuidString)!)
            .replacingOccurrences(of: ":10880", with: ":2388\(i)").write(toFile: "\(args[1])/\(i).toml", atomically: true, encoding: .utf8)
    }
}
SWIFT
clang -O2 -Wall -Werror -dynamiclib MeshSocket.c -o "$dir/libmeshsocket.dylib"
swiftc -module-cache-path "$dir/modules" MeshRoute.swift "$dir/main.swift" -o "$dir/tool"
sees() { "$tools/easytier-cli" -p "127.0.0.1:2389$1" -o json peer 2>/dev/null | "$dir/tool" sees || true; }
for way in direct relay; do
    "$dir/tool" "$dir" $way
    pids=()
    for i in 0 1 2; do DYLD_INSERT_LIBRARIES="$dir/libmeshsocket.dylib" "$tools/easytier-core" -c "$dir/$i.toml" -r "127.0.0.1:2389$i" --tcp-whitelist 38900 --console-log-level off > /dev/null 2>&1 & pids+=($!); done
    state="${way/%relay/relayed}"; found=
    for _ in $(seq 25); do
        sleep 2; one="$(sees 0)"; two="$(sees 1)"
        if [[ "$one" == *"test-1 at"*"$state"* && "$two" == *"test-0 at"*"$state"* ]]; then found=1; break; fi
    done
    other="$(sees 2)"
    for _ in $(seq 8); do nat="$("$tools/easytier-cli" -p 127.0.0.1:23890 -o json node 2>/dev/null | grep -oE '"udp_nat_type": *[0-9]+' | grep -oE '[0-9]+$' || true)"; [ "${nat:-0}" = 0 ] || break; sleep 1; done
    # 1 to 5 can be reached directly, 6 and up only by some. 0 means that the lookup servers did not answer.
    [ "${nat:-0}" != 0 ] || { echo "FAIL $way: the public address is unknown" >&2; exit 1; }
    printf '%s\n' "$way: $one" "$way: $two" "$way, another code: $other" "$way: kind of network $nat"
    [ -n "$found" ] && [[ "$other" != *test-* && "$other" == *sees* ]] || { echo "FAIL $way" >&2; exit 1; }
    if [ $way = direct ]; then
        cli() { "$tools/easytier-cli" -p 127.0.0.1:23890 "$@" peer 2>/dev/null; }
        kill "${pids[1]}"; wait "${pids[1]}" 2>/dev/null || true
        DYLD_INSERT_LIBRARIES="$dir/libmeshsocket.dylib" "$tools/easytier-core" -c "$dir/1.toml" -r 127.0.0.1:23891 --tcp-whitelist 38900 --console-log-level off > /dev/null 2>&1 & pids[1]=$!
        twice=0; new=
        for _ in $(seq 20); do
            sleep 1; cli -o json > "$dir/plain" || continue; cli -v -o json > "$dir/details" || continue
            read -r listed once <<< "$("$dir/tool" once "$dir/plain" "$dir/details")"
            now="$(sees 1)"; now="${now%% sees*}"
            [[ "$once" != *,* ]] || { echo "FAIL shown twice: $once" >&2; exit 1; }
            if [ "$listed" = 2 ]; then twice=$((twice+1)); fi
            if [[ "$once" == "$now known" ]]; then new="$now"; [ $twice = 0 ] || break; fi
        done
        echo "started again: at $new, listed twice $twice times, shown once"
        [ -n "$new" ] || { echo "FAIL not found again: $once" >&2; exit 1; }
    fi
    kill "${pids[@]}"; for p in "${pids[@]}"; do for _ in 1 2 3 4 5 6; do kill -0 "$p" 2>/dev/null || break; sleep 0.5; done; kill -9 "$p" 2>/dev/null || true; done
done
echo "PASS computers with the same pairing code find each other"
