#!/bin/zsh
# One writer for the lifetime of this game session. No login item or daemon.
set -euo pipefail
# Keep the background writer at normal priority while the game is busy.
unsetopt BG_NICE
support="$HOME/Library/Application Support/PlayTools/EndfieldPCM"
frameworks="$HOME/Library/Frameworks"
installed="$frameworks/PlayTools.framework"
saved="$support/PlayTools.framework"
base="$HOME/Library/Containers/io.playcover.PlayCover"
bundle=com.gryphline.endfield.ios
game="$base/Applications/$bundle.app"
plist="$base/App Settings/$bundle.plist"
cache="$HOME/Library/Containers/$bundle/Data/Library/Caches"
writer="$support/EndfieldPCM"
parser="${0:A:h}/GameMode.awk"
policy='process == "gamepolicyd" AND subsystem == "com.apple.gamepolicyd" AND (eventMessage BEGINSWITH "Daemon forwarding gameDidBecomeForeground" OR eventMessage BEGINSWITH "Game mode status is now" OR eventMessage BEGINSWITH "Game mode disabled." OR eventMessage BEGINSWITH "Game mode is now unavailable")'
checkGameMode() {
    print "Latest recorded Game Mode transition in the last two hours"
    /usr/bin/log show --style compact --last 2h --predicate "$policy" 2>/dev/null |
        /usr/bin/awk -f "$parser" || print 'Game Mode check unavailable.'
    if ! /usr/bin/pgrep -x Endfield >/dev/null; then print "Endfield is currently closed."; fi
}
if [[ ${1:-} == --game-mode ]]; then
    checkGameMode
    exit 0
fi
fail() { print -u2 -- "$1"; exit 1; }

[[ -x "$writer" && -d "$game" && -d "$cache" && -f "$plist" ]] || fail "Missing game, app settings or writer."
[[ $(/usr/bin/plutil -extract CFBundleShortVersionString raw "$game/Info.plist") == 1.7.2 ]] ||
    fail "This integration was only tested on Endfield 1.7.2."
/usr/bin/codesign --verify --deep "$saved"
/usr/bin/codesign --verify "$writer"
if [[ ${1:-} == --check ]]; then
    print "Verified writer, framework and installed game."
    checkGameMode
    exit 0
fi
if /usr/bin/pgrep -x 'Endfield|PlayCover' >/dev/null; then
    fail "Quit PlayCover and Endfield before starting this launcher."
fi
# PlayCover can reinstall its bundled framework when it starts.
if ! /usr/bin/cmp -s "$saved/PlayTools" "$installed/PlayTools"; then
    stage=$(/usr/bin/mktemp -d "$frameworks/EndfieldPCM.XXXXXX")
    /usr/bin/ditto "$saved" "$stage/PlayTools.framework"
    /usr/bin/codesign --verify --deep "$stage/PlayTools.framework"
    if [[ -e "$installed" ]]; then /bin/mv "$installed" "$stage/previous.framework"; fi
    if ! /bin/mv "$stage/PlayTools.framework" "$installed"; then
        if [[ -e "$stage/previous.framework" ]]; then /bin/mv "$stage/previous.framework" "$installed"; fi
        fail "Could not install the waveform build."
    fi
    print "Restored the waveform build. Backup folder is $stage"
fi
/usr/bin/codesign --verify --deep "$installed"
for key in hapticsCoreHapticsProxy hapticsEndfieldMotion hapticsEndfieldPCM; do
    /usr/bin/plutil -replace "$key" -bool YES "$plist"
done
"$writer" --serve "$cache/ef-pcm" 2>"$support/playback.log" &
child=$!
watcher=0
cleanup() {
    if (( watcher > 0 )); then
        kill -TERM "$watcher" 2>/dev/null || true
        wait "$watcher" 2>/dev/null || true
    fi
    kill -TERM "$child" 2>/dev/null || true
    wait "$child" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
# Read-only telemetry. Failure to access unified logs must not block launch.
print 'Waiting for macOS to confirm Game Mode.' >"$support/game-mode.log"
/usr/bin/log stream --style compact --predicate "$policy" \
    > >(/usr/bin/awk -v live=1 -v output="$support/game-mode.log" -f "$parser") 2>/dev/null &
watcher=$!
/bin/sleep 0.3
kill -0 "$watcher" 2>/dev/null || print 'Game Mode monitoring unavailable.'
kill -0 "$child" 2>/dev/null || fail "The writer could not start. See $support/playback.log"
print 'Leave this window open during gameplay. The first controller effect activates waveform playback.'
/usr/bin/open -W "$game"
