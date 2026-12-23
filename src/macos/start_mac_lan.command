#!/bin/bash
set -eu
src="$(cd "$(dirname "$0")" && pwd -P)"
exec /bin/bash "$src/build_mac_app.command" --lan
