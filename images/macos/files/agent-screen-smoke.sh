#!/bin/bash
# Records the VM's screen for five seconds, with something moving on it, and checks
# the video is a real one: a session on a fresh VM must record with no prompt and
# no dialog on screen, so a job can make an App Store preview from it.
# Installed as ~/bin/agent-screen-smoke; tests/sessions/screen-recording.md runs it.
#
# Usage: agent-screen-smoke [OUT_DIR]     (default ./screen-smoke)
#
# Writes to OUT_DIR: screen.mov, frame-1..5.png, contact.png (the five frames side
# by side), after.png (the display after the recording, which shows any dialog
# left on screen), tcc.log (tccd's decision lines for the screen-capture request:
# the responsible client and authValue), results.tsv. Exits 1 if a check fails.
#
# Checks: the recording exists and isn't empty; its duration is about 5 s; the mean
# luma of five sampled frames is above a floor (a black frame is 16 or less); the
# display is 1920x1080 points (SMOKE_EXPECT_POINTS) and the capture exactly twice it
# (Retina); no TCC decision for screen capture was a denial.
set -uo pipefail

readonly out_dir="${1:-screen-smoke}"
readonly expect_points="${SMOKE_EXPECT_POINTS:-1920x1080}"
readonly luma_floor="${SMOKE_LUMA_FLOOR:-24}"
readonly record_seconds=5

failures=0
background_pids=()

note() { printf '==> agent-screen-smoke: %s\n' "$*"; }
check() { # check NAME pass|fail DETAIL
	printf '%s\t%s\t%s\n' "$1" "$2" "$3" >>"$out_dir/results.tsv"
	printf '  %-4s %-26s %s\n' "$(tr '[:lower:]' '[:upper:]' <<<"$2")" "$1" "$3"
	if [[ "$2" != pass ]]; then
		failures=$((failures + 1))
	fi
}

# timeout, which macOS doesn't have: TERM after SECS, then KILL after 5 s more.
# Needed because a capture stuck on a permission prompt ignores SIGTERM.
# Returns the command's status, or 124 when it timed out.
with_timeout() {
	local secs="$1" command_pid watcher_pid status marker="$out_dir/.timed-out.$$"
	shift
	rm -f "$marker"
	"$@" &
	command_pid=$!
	(
		sleep "$secs"
		: >"$marker"
		kill -TERM "$command_pid" 2>/dev/null || {
			rm -f "$marker"
			exit 0
		}
		sleep 5
		kill -KILL "$command_pid" 2>/dev/null
	) &
	watcher_pid=$!
	if wait "$command_pid" 2>/dev/null; then status=0; else status=$?; fi
	kill "$watcher_pid" 2>/dev/null
	wait "$watcher_pid" 2>/dev/null
	if [[ -e "$marker" ]]; then
		rm -f "$marker"
		status=124
	fi
	return "$status"
}

cleanup() {
	local pid
	for pid in ${background_pids[@]+"${background_pids[@]}"}; do
		kill "$pid" 2>/dev/null
	done
}
trap cleanup EXIT

for tool in xcrun screencapture ffmpeg ffprobe jq osascript; do
	command -v "$tool" >/dev/null 2>&1 || {
		echo "agent-screen-smoke: $tool not found" >&2
		exit 1
	}
done
mkdir -p "$out_dir"
: >"$out_dir/results.tsv"

# Something has to move, or a frozen capture would pass. Boot an iPhone simulator,
# open the app that shows it (DeviceHub since Xcode 27, Simulator.app before), and
# flip its appearance while recording.
udid="$(xcrun simctl list devices available -j | jq -r '[.devices[][] | select(.isAvailable and (.name | startswith("iPhone")))][0].udid // empty')"
if [[ -n "$udid" ]]; then
	xcrun simctl bootstatus "$udid" -b >/dev/null 2>&1 || note "simulator $udid didn't finish booting"
	open -b com.apple.dt.Devices 2>/dev/null || open -b com.apple.iphonesimulator 2>/dev/null || note "no app to show the simulator"
	xcrun simctl launch "$udid" com.apple.Preferences >/dev/null 2>&1 || true
	sleep 5
else
	note "no iPhone simulator; the screen shows only what is already on it"
fi
mover() {
	local i
	for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
		xcrun simctl ui "$udid" appearance dark >/dev/null 2>&1
		sleep 0.5
		xcrun simctl ui "$udid" appearance light >/dev/null 2>&1
		sleep 0.5
	done
}

note "recording $record_seconds s with screencapture -v"
rm -f "$out_dir/screen.mov"
if [[ -n "$udid" ]]; then
	mover &
	background_pids+=($!)
fi
started="$(date +%s)"
with_timeout 30 screencapture -v -V "$record_seconds" "$out_dir/screen.mov" 2>"$out_dir/screencapture.err"
status=$?
note "screencapture exited $status after $(($(date +%s) - started)) s"

# A dialog left on screen by a denied request shows here.
with_timeout 15 screencapture -x "$out_dir/after.png" 2>>"$out_dir/screencapture.err" || true

if [[ -s "$out_dir/screen.mov" ]]; then
	check recording pass "$(wc -c <"$out_dir/screen.mov" | tr -d ' ') bytes (screencapture exit $status)"
else
	check recording fail "no recording (screencapture exit $status: $(head -c 200 "$out_dir/screencapture.err" | tr '\n' ' '))"
fi

if [[ -s "$out_dir/screen.mov" ]]; then
	duration="$(ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 "$out_dir/screen.mov" 2>/dev/null)"
	if awk -v d="${duration:-0}" -v s="$record_seconds" 'BEGIN { exit !(d >= s - 1.5 && d <= s + 2) }'; then
		check duration pass "${duration}s"
	else
		check duration fail "${duration:-unreadable}s, expected about ${record_seconds}s"
	fi

	capture="$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x "$out_dir/screen.mov" 2>/dev/null)"
	points="$(osascript -l JavaScript -e 'ObjC.import("AppKit"); const f = $.NSScreen.mainScreen.frame; f.size.width + "x" + f.size.height' 2>/dev/null)"
	check display-points "$([[ "$points" == "$expect_points" ]] && echo pass || echo fail)" "${points:-unreadable} points, expected $expect_points"
	doubled="$(awk -v p="$points" 'BEGIN { split(p, a, "x"); printf "%dx%d", a[1] * 2, a[2] * 2 }')"
	check capture-size "$([[ -n "$capture" && "$capture" == "$doubled" ]] && echo pass || echo fail)" "${capture:-unreadable}, expected exactly twice the display ($doubled)"

	# Five frames spread over the recording: the picture and its mean luma.
	low=0
	lumas=""
	for i in 1 2 3 4 5; do
		at="$(awk -v d="${duration:-$record_seconds}" -v i="$i" 'BEGIN { printf "%.2f", d * (i - 0.5) / 5 }')"
		ffmpeg -v error -y -ss "$at" -i "$out_dir/screen.mov" -frames:v 1 "$out_dir/frame-$i.png" 2>/dev/null
		luma="$(ffmpeg -v error -ss "$at" -i "$out_dir/screen.mov" -frames:v 1 \
			-vf 'signalstats,metadata=print:file=-' -f null /dev/null 2>/dev/null |
			sed -n 's/^lavfi.signalstats.YAVG=//p' | head -n 1)"
		lumas="$lumas ${luma:-none}"
		if ! awk -v l="${luma:-0}" -v f="$luma_floor" 'BEGIN { exit !(l > f) }'; then
			low=$((low + 1))
		fi
	done
	check frame-luma "$([[ $low -eq 0 ]] && echo pass || echo fail)" "mean luma of 5 frames:${lumas}; floor $luma_floor, $low at or below it"
	ffmpeg -v error -y -framerate 1 -i "$out_dir/frame-%d.png" \
		-vf 'scale=384:-1,tile=5x1' -frames:v 1 "$out_dir/contact.png" 2>/dev/null || note "no contact sheet"
fi

if [[ -s "$out_dir/after.png" ]]; then
	check after-screenshot pass "after.png ($(wc -c <"$out_dir/after.png" | tr -d ' ') bytes): look for a dialog"
else
	check after-screenshot fail "no screenshot after the recording"
fi

# What tccd decided: every line of the screen-capture request(s), by message id.
# Not a pass/fail on its own (the log may not hold it), but a denial is a fail.
tcc_log_read=yes
if ! sudo log show --last 3m --style compact --predicate 'subsystem == "com.apple.TCC"' 2>/dev/null |
	tee "$out_dir/tcc-all.log" >/dev/null; then
	tcc_log_read=no
	note "couldn't read the TCC log"
fi
grep 'kTCCServiceScreenCapture' "$out_dir/tcc-all.log" | grep -o 'msgID=[0-9.]*' | sort -u >"$out_dir/tcc-ids.txt"
grep -F -f "$out_dir/tcc-ids.txt" "$out_dir/tcc-all.log" >"$out_dir/tcc.log" 2>/dev/null || : >"$out_dir/tcc.log"
rm -f "$out_dir/tcc-ids.txt"
if grep -q 'authValue=0' "$out_dir/tcc.log"; then
	check tcc-decision fail "a screen-capture request was denied: see tcc.log"
elif [[ -s "$out_dir/tcc.log" ]]; then
	check tcc-decision pass "$(grep -o 'authValue=[0-9]*' "$out_dir/tcc.log" | sort | uniq -c | tr -s ' \n' ' ')"
else
	if [[ "$tcc_log_read" == yes ]]; then
		check tcc-decision pass "no screen-capture request in the last 3 minutes of the TCC log (tccd may have cached the grant)"
	else
		check tcc-decision fail "the TCC log couldn't be read, so no decision was seen"
	fi
fi

if ((failures > 0)); then
	note "$failures check(s) failed; results in $out_dir"
	exit 1
fi
note "all checks passed; results in $out_dir"
