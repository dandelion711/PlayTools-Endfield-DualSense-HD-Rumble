# Only attribute an "on" transition after gamepolicyd identifies Endfield.
# Never store other games' identities or assume support means activation.
function report(value,    msg) {
    if (!owned || state == value) return
    state = value
    msg = $1 " " $2 "  Endfield Game Mode " value
    last = msg
    if (live) {
        print msg
        print msg >> output
        close(output)
        fflush()
    }
}
$1 !~ /^[0-9][0-9][0-9][0-9]-/ { next }
/Daemon forwarding gameDidBecomeForeground/ {
    if ($0 ~ /bundleID=com[.]gryphline[.]endfield[.]ios([[:space:]]|$)/) {
        if (!owned) { owned = 1; state = ""; report("awaiting confirmation") }
    } else {
        report("no longer the foreground game")
        owned = 0
    }
    next
}
/Game mode status is now on[.]/ { report("on") }
/Game mode status is now paused[.]/ { report("paused") }
/Game mode status is now off[.]|Game mode disabled[.]|Game mode is now unavailable/ { report("off") }
END {
    if (!live) print last ? last : "Endfield Game Mode unknown (no matching policy transitions)"
}
