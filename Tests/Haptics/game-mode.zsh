#!/bin/zsh
set -eu
parser="${0:A:h}/../../Tools/DualSense/GameMode.awk"
# Unattributed policy events and changes for other foreground games cannot
# confirm Game Mode for Endfield.
checkTransitions() {
    local expected="$1"
    local actual=$(/usr/bin/awk -f "$parser")
    [[ "$actual" == *"$expected" ]] || { print -u2 "Expected $expected, got $actual"; exit 1; }
}
checkTransitions 'unknown (no matching policy transitions)' <<'SAMPLE'
2026-12-12 22:20:22.213 Game mode status is now on.
SAMPLE
sample='2026-12-12 22:19:10.904 Daemon forwarding gameDidBecomeForeground bundleID=com.gryphline.endfield.ios uid=501'
checkTransitions 'awaiting confirmation' <<< "$sample"
sample+=$'\n2026-12-12 22:19:10.912 Game mode status is now on.'
checkTransitions 'Game Mode on' <<< "$sample"
sample+=$'\n2026-12-12 22:20:02.905 Game mode status is now paused.'
checkTransitions 'Game Mode paused' <<< "$sample"
sample+=$'\n2026-12-12 22:20:17.910 Game mode disabled.'
checkTransitions 'Game Mode off' <<< "$sample"
sample+=$'\n2026-12-12 22:21:02.905 Daemon forwarding gameDidBecomeForeground bundleID=other'
sample+=$'\n2026-12-12 22:21:03.905 Game mode status is now on.'
checkTransitions 'no longer the foreground game' <<< "$sample"
print 'PASS Game Mode attribution, on, paused, off and unknown'
