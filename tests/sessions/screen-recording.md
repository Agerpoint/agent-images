# Test: screen recording on the `mac` runner

You're in a session on the `mac` runner type: a fresh VM cloned from the rebuilt
image, with a logged-in GUI session and nobody at its screen. The test proves the
session can record the screen with no prompt and no dialog, so a job can make a Mac
App Store preview (`specs/mac-screen-recording.md`). It runs beside [mac.md](mac.md),
not inside it, because the image must be freshly rebuilt and the VM untouched: do
nothing on the screen before step 2, and don't dismiss a dialog if one appears,
photograph it (step 5) and carry on. If a check fails, record it and carry on. Time
every step. Work in `$HOME/runner-test`, and write outputs to
`tests/sessions/results/mac/<UTC timestamp>-screen-recording/` in the repo (called
`$OUT` below).

## 1. Facts

`sw_vers`, `xcodebuild -version`, `claude --version`, `csrutil status` (SIP is off,
inherited from the Cirrus base image), `ffmpeg -version | head -1`. The display in
points (`osascript -l JavaScript -e 'ObjC.import("AppKit"); const f =
$.NSScreen.mainScreen.frame; f.size.width + "x" + f.size.height'`) and the runner's
view of the grant: `agent-runner.out` in `~/Library/Logs` (lines from
`agent-grant-tcc`, and any `couldn't grant` warning) and the `claude` rows in the
system TCC database:
`sudo sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" "SELECT service,
client, auth_value FROM access WHERE client LIKE '%/claude'"`.

## 2. The smoke

`agent-screen-smoke "$OUT/smoke"`. It boots an iPhone simulator, opens DeviceHub,
records five seconds with `screencapture -v -V 5`, and checks the recording exists,
runs about 5 s, has frames brighter than black, is exactly twice the 1920x1080
display, and that tccd logged no denial. Pass if it exits 0. Its `contact.png` is the
five frames side by side; `tcc.log` holds tccd's decision for the request: the
responsible client (`com.anthropic.claude-code`) and `authValue=2`.

## 3. ffmpeg avfoundation

`ffmpeg -f avfoundation -list_devices true -i ""` to find the `Capture screen 0`
index, then record five seconds:
`ffmpeg -f avfoundation -framerate 30 -capture_cursor 1 -i "<screen index>" -t 5
-pix_fmt yuv420p "$OUT/avfoundation.mp4"`. macOS has no `timeout`, and a capture
stuck on a prompt ignores SIGTERM: run it under `gtimeout -k 5 30` if
`brew install coreutils` is worth it, else in the background with a `kill -KILL`
after 30 s. Pass if the file is non-empty, about 5 s long, and a frame at 2.5 s is
brighter than black (`ffmpeg -ss 2.5 -i f.mp4 -frames:v 1 -vf
signalstats,metadata=print:file=- -f null /dev/null`, `YAVG` above 24).

## 4. simctl recordVideo

The Simulator's own framebuffer, which needs no TCC: boot an iPhone, then
`xcrun simctl io booted recordVideo --codec h264 "$OUT/simctl.mov" &`, wait five
seconds, send that process SIGINT (it finalizes the file on SIGINT), and wait for it.
Same checks as step 3, except the size is the device's, not the display's.

## 5. Nothing on screen

After the three recordings, `screencapture -x "$OUT/after.png"`. Open it and say
what is on screen: any permission dialog (Screen Recording, Microphone, "bypass the
system private window picker", Automation) fails the check, and so does a prompt
for `SimulatorTrampoline.xpc`. If one is there, name its client from
`sudo log show --last 10m --predicate 'subsystem == "com.apple.TCC"'`.

## 6. Git and report

Commit `$OUT` on the session's branch and push; no pull request. Keep the videos
out of git if they pass 10 MB: a `mac` VM has no outputs bucket (`$AGENT_OUTPUTS` is
the GCP types'), so leave them in `$OUT` uncommitted and give each one's size and
duration in the report. Commit the frames, `contact.png`, `after.png`, `tcc.log` and
`results.tsv`. Write `report.md` in the format from [README.md](README.md), with the
checks above, the display size and capture size, and which client tccd named as
responsible. End the session with the check table.
