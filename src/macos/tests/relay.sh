#!/bin/bash
# Own relays with a real SSH server on this Mac, only reachable from it, and three made-up computers.
# Uses temporary keys and folders, and neither the user's SSH settings nor the running app.
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(mktemp -d)"; dir="$(cd "$dir" && pwd -P)"
pids=() # only what this script has started
trap 'for id in ${pids[@]+"${pids[@]}"}; do kill "$id" 2>/dev/null || true; wait "$id" 2>/dev/null || true; done; rm -rf "$dir"; defaults delete lanmac-relay-test 2>/dev/null || true' EXIT
# The shipping packet functions, without the app.
{
    echo 'import Foundation'
    for name in setSocketTimeouts sendAll recvExact connectTcp connectViaSocks5; do
        awk -v start="func $name(" 'index($0, start) == 1 { found = 1 } found { print } found && /^}/ { done = 1; exit } END { if (!done) exit 1 }' LanDeskMac.swift
    done
} > "$dir/Packets.swift"
cp tests/RelayTests.swift "$dir/main.swift"
clang -O2 -Wall -Wextra -Werror RelaySocket.c -o "$dir/lanmac-relay-socket"
swiftc -module-cache-path "$dir/modules" "$dir/main.swift" "$dir/Packets.swift" MeshRoute.swift OwnRelay.swift -o "$dir/relay-test"

ssh-keygen -q -t ed25519 -N "" -C "" -f "$dir/host"
ssh-keygen -q -t ed25519 -N "it's a \"secret\" \$1 \\ 密码" -C "" -f "$dir/setup"
mkdir -p "$dir/home" "$dir/fake"
free() { python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
a="$(free)"; b="$(free)"; silent="$(free)"
common="ListenAddress 127.0.0.1
HostKey $dir/host
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
StrictModes no"
# Whoever logs in here only gets a shell with a home folder of its own.
printf '%s\n' "$common" "Port $a" "PidFile $dir/setup.pid" "AuthorizedKeysFile $dir/setup.pub" "ForceCommand HOME='$dir/home' exec sh -s" > "$dir/setup.conf"
printf '%s\n' "$common" "Port $b" "PidFile $dir/relay.pid" "AuthorizedKeysFile $dir/home/.ssh/authorized_keys" > "$dir/relay.conf"
/usr/sbin/sshd -D -f "$dir/setup.conf" -E "$dir/setup.log" & pids+=($!)
nc -lk 127.0.0.1 "$silent" > /dev/null < /dev/null & pids+=($!)
sleep 1 # The test starts the other server itself.
# Programs of a server on which the test is root
printf '#!/bin/sh\ncase "$1" in -u) echo 0;; -un) echo root;; *) [ -d "$MADE" ];; esac\n' > "$dir/fake/id"
printf '#!/bin/sh\nmkdir -p "$MADE"\n' > "$dir/fake/useradd"
printf '#!/bin/sh\n[ "$*" = "-p * lanmac-relay" ] && [ -d "$MADE" ]\n' > "$dir/fake/usermod"
printf '#!/bin/sh\necho "$MADE"\n' > "$dir/fake/awk"
printf '#!/bin/sh\necho "$CONF"\n' > "$dir/fake/sshd"
printf '#!/bin/sh\n[ "$2" = lanmac-relay: ]\n' > "$dir/fake/chown"
chmod +x "$dir"/fake/*
"$dir/relay-test" "$dir" "$a" "$b" "$silent" || { tail -5 "$dir/setup.log" "$dir/relay.log"; exit 1; }
