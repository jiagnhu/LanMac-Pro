#!/bin/bash
# How long a change on the host's screen takes to arrive, what delay the viewer shows and whether it stays
# connected: 0.15 and 0.4 Mbps in bunches as public relays pass data on, and 12 Mbps, with a round trip of
# 100 ms. Text beside a photo on a virtual display, seen by three viewers at once.
# With LANMAC_OWN_RELAY=1 as through a server of the user's own: 3, 5 and 20 Mbps and 40 ms.
# With LANMAC_KBPS=7400 a single viewer with that much. Three share one encoder, which takes longer.
# With LANMAC_FULL_COLOR=1 in full colours. With LANMAC_GAME=1 a game that moves without a break, a menu and the game again.
# With LANMAC_SCREENS=2, LANMAC_OWN_RELAY=1 and LANMAC_KBPS=7400 a second screen shows a video at the same time, through the same line.
# Optional argument: another checkout's src/macos, to compare.
LANMAC_PROBE=NarrowLink exec /bin/bash "$(dirname "$0")/slow_link.sh" "$@"
