#!/bin/bash
# How long a change on the host's screen takes to arrive through links as narrow as a public relay:
# 0.15, 0.3 and 0.8 Mbps with a round trip of 100 ms. Text on a virtual display, typed and scrolled,
# seen by three viewers at once. Optional argument: another checkout's src/macos, to compare.
LANMAC_PROBE=NarrowLink exec /bin/bash "$(dirname "$0")/slow_link.sh" "$@"
