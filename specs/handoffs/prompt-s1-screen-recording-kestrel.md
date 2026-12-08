Repos: Agerpoint/agent-images (primary)
Model: claude-sonnet-5-5 (/model sonnet), effort high (/effort high)
Branch: work on your assigned branch
Preflight: before anything else, check that `git remote get-url origin` is the primary repo and that you run the model above (get_session with no id). If either is wrong, do no work and recover as session-handover.md "Handing work to another session" says. Say in your first line the effort this wants, in case you aren't at it. Then check the work isn't done already: look for a `tests/sessions/results/mac/*-screen-recording/` directory on the default branch and open PRs; if one exists, say where in one line and stop.
Done when: the results directory is committed and pushed on your assigned branch (no pull request) and your last message has the report's summary and your branch name.

# Diagnose screen recording on the `mac` runner (plan s1)

You're in a session on the `mac` runner type: a fresh macOS VM, thrown away after this
session, with passwordless sudo. The plan is `specs/handoffs/plan-screen-recording-kestrel.md`
on branch `claude/upbeat-lamport-r556pz` (`git fetch origin claude/upbeat-lamport-r556pz`
and read it with `git show FETCH_HEAD:<path>`; don't check that branch out). This is
diagnosis only: change nothing in the repo except the results directory.

Question to answer: when a session command records the screen, which client does tccd
check, and why does it allow or refuse it? The hypothesis: the runner LaunchAgent starts
`/bin/zsh`, which execs down to the `claude` binary, so TCC holds `claude` responsible
and the image's `/bin/zsh` grant (`images/macos/scripts/grant-privacy.sh`) never matches.
Confirm or kill it from logs, not reasoning.

Write everything to `tests/sessions/results/mac/<UTC timestamp>-screen-recording/` in
the repo. Run each capture under `timeout 30` so a hidden prompt can't hang you, and
note the time before each one. If a step fails, record it and carry on.

1. Facts: `sw_vers`, `csrutil status`, `xcodebuild -version`, `id`, `claude --version`,
   `realpath "$(command -v claude)"`, and the display size (`system_profiler SPDisplaysDataType`).
2. Process chain: walk `ps -o pid,ppid,comm,args` from your shell's pid up to pid 1, and
   `launchctl print gui/$(id -u)/com.agent-images.runner` (its pid and program). Show
   what executable the LaunchAgent's pid is running now.
3. TCC state: `.schema access` and every `kTCCServiceScreenCapture` row (service, client,
   client_type, auth_value, auth_reason, hex(csreq)) from the system database
   `/Library/Application Support/com.apple.TCC/TCC.db` and from the per-user one (find
   it the way `user_tcc_database` in grant-privacy.sh does). `plutil -p` the replayd
   `ScreenCaptureApprovals.plist` named in that script.
4. Put something moving on screen: boot an iPhone simulator and `open -a Simulator`.
   Then try, in order:
   a. `screencapture -x still.png`
   b. `screencapture -v -V 5 out.mov`
   c. `brew install ffmpeg`, list devices with `ffmpeg -f avfoundation -list_devices true -i ""`,
      then record the screen device for 5 s to `ff.mov`.
   d. `xcrun simctl io booted recordVideo --codec h264 sim.mov`, stopped with SIGINT after 5 s.
   After each, take `screencapture -x after-<a|b|c|d>.png` to catch a dialog on screen.
   A denied capture on recent macOS can return only the wallpaper with no windows, so
   look at the images, don't just check they exist.
5. For every video: size, `ffprobe` duration, mean luma (`signalstats` YAVG) on a few
   frames, and 3 frames extracted as PNG.
6. Test the hypothesis directly. Load a throwaway LaunchAgent with
   `launchctl bootstrap gui/$(id -u) <plist>` whose program is
   `/bin/zsh -c 'screencapture -v -V 3 <path>; echo done'` (the trailing command keeps
   zsh from exec'ing, so zsh stays responsible), then a second one whose program is
   `/bin/zsh -c 'exec screencapture -v -V 3 <path>'`. Record which produces a real
   video. Boot both out afterwards.
7. Last, because it changes state: add a `kTCCServiceScreenCapture` row (auth_value 2,
   client_type 1, csreq NULL) to the system database for whatever step 2 says the
   LaunchAgent's pid runs now, `sudo killall tccd`, and retry 4b. Record the result.
8. Collect `log show --start '<time before step 4>' --info --debug --predicate
   'subsystem == "com.apple.TCC" OR process == "tccd" OR process == "replayd"'` to
   `tcc.log`, and pull the lines with `AttributionChain`, the auth decision, or a prompt
   into `tcc-decisions.txt`.

`report.md`: a table with one row per capture attempt (command, responsible client per
the logs, exit code, file size, duration, mean luma, dialog seen), the process chain, the
schema, and two or three sentences: does the hypothesis hold, and what client should the
image grant. Commit the directory and push; no pull request. Finish with the report's
summary and your branch name.
