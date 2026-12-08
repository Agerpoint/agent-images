# Screen recording on the `mac` runner: diagnosis (plan s1)

Run 2026-12-08 08:25 to 08:36 UTC, on `hangar-runner-2` (fresh `mac` VM, macOS 27.2 build 26B123, Xcode 27.2,
Claude Code 2.1.337, SIP disabled, display 1024x768 at 2x, captured at 2048x1536). Diagnosis only; nothing in
the repo changed except this directory.

## Answer

**The hypothesis half holds.** tccd checks `claude` (pid 879, identifier `com.anthropic.claude-code`, path
`/opt/homebrew/Caskroom/claude-code@latest/2.1.337/claude`), not `/bin/zsh`. There is no Screen Recording row for it,
so every capture from a session command is denied and tccd also raises a Screen Recording dialog on the VM's screen.
The image's `/bin/zsh` grant never matches a session command.

**Its mechanism is wrong, and so the proposed fix would not work.** `exec` does not change who is responsible.
A LaunchAgent running `/bin/zsh -c 'exec screencapture ...'` is still attributed to `/bin/zsh` (`responsible_path=/bin/zsh`,
`binary_path=/usr/sbin/screencapture`) and records video. The launchd job's pid (826) is `/bin/bash agent-runner`
(the `EPHEMERAL` path forks the runner and stays as its parent, `agent-runner` line 47), so zsh/bash already is the long-lived
parent and it makes no difference. What breaks the chain is `claude` itself: `responsibility_get_pid_responsible_for_pid`
gives 826 -> 826 and 879 -> 879, with the session `claude` (1053) and the session shell both -> 879. `claude` disclaims
responsibility from its parent (the binary contains `macDisclaimResponsibility` and `CLAUDE_BG_TCC_DISCLAIMED`; I did not
find which spawn sets it, and the flag is not in the runner's environment). Keeping `/bin/zsh` as the parent
cannot change that.

**What the image should grant:** the `claude` client, since that is the responsible process for everything a session runs
(children inherit it, so no per-tool rows). By path it moves on every release (`.../claude-code@latest/<version>/claude`,
and `claude update` runs at each VM start), so a build-time path row goes stale. Options for s2, none tested here (step 7
needed sudo, which this session may not use): (a) write a path row for `realpath "$(command -v claude)"` at runner start,
after `claude update`; (b) a bundle-id style row for `com.anthropic.claude-code` with a pinned `csreq`, which would survive
version changes if tccd accepts it for a non-bundle binary. Keep the `/bin/zsh` rows: `launchd`-started commands (and the
probes below) are checked as zsh and are allowed.

## Capture attempts

Times UTC. "Responsible" is from tccd's `AttributionChain` / `Handling access request` lines in `tcc.log`
(extract in `tcc-decisions.txt`). Luma is the mean `signalstats` YAVG; there are no frames for a denied capture.

| # | Command | Responsible client (tccd) | Result | Exit | File / size | Duration | Mean luma | Dialog seen |
|---|---------|---------------------------|--------|------|-------------|----------|-----------|-------------|
| 4a | `screencapture -x still.png` (08:28:45) | `claude` pid 879, path `.../2.1.337/claude` | denied: "does not allow prompting; returning denied" (authValue 0, authReason 5), then tccd notifies `universalaccessAuthWarn` | 1 ("could not create image from display") | none | 0.3 s | n/a | Screen Recording prompt appears (seen in later captures; `screencapture -x` itself can't capture it) |
| 4b | `screencapture -v -V 5 out.mov` (08:28:45) | same, `claude` 879 | denied | not recorded (my `tee` pipe lost it); no stderr | none | 1 s | n/a | same prompt |
| 4c | `ffmpeg -f avfoundation -list_devices true -i ""` (08:29:45) | n/a | lists `[0] Capture screen 0`, then fails "Input/output error" | 251 | none | 0.5 s | n/a | n/a |
| 4c | `ffmpeg -f avfoundation ... -i "Capture screen 0" -t 5` (08:29:46) | `claude` 879 (authValue 0, authReason 4) | "Configuration of video device failed, falling back to default", then hung: ignored `timeout 30`'s SIGTERM, still running after 3 min, killed with SIGKILL 08:33:02 | killed | none | >3 min | n/a | same prompt |
| 4d | `xcrun simctl io booted recordVideo --codec h264 sim.mov`, SIGINT after 5 s (08:33:09) | no ScreenCapture request in the log during the recording (simctl reads the Simulator framebuffer) | works | 0 | `sim.mov` 135,163 B, 1206x2622 h264 | 0.67 s of media (23 frames; variable rate, the page was static after load) | 202.1 to 216.4 (all 23 frames; real Safari `time.is` content) | none (it is the framebuffer, not the screen) |
| 6a | LaunchAgent `/bin/zsh -c 'screencapture -v -V 3 la-keep.mov; echo done'` (zsh stays parent), run 1 (08:33:43) | `/bin/zsh` pid 3868, Allowed (authValue 2) | replayd capture started; I booted it out at 10 s before it exited, no file | none (killed) | none | >10 s | n/a | not captured |
| 6a | same, run 2 (08:35:20) | `/bin/zsh` Allowed | works, printed `done` | 0 | `la-keep.mov` 294,169 B, 2048x1536 | 3.0 s (49 frames) | 206.2 | Yes, in frame: Screen Recording prompt + microphone prompt (see below) |
| 6b | LaunchAgent `/bin/zsh -c 'exec screencapture -v -V 3 la-exec.mov'` (08:33:53) | `/bin/zsh` pid 3909, `binary_path=/usr/sbin/screencapture`, Allowed | works | 0 | `la-exec.mov` 114,814 B, 2048x1536 | 3.0 s (3 frames) | 206.5 | Yes, same two prompts |
| 7 | grant row + `sudo killall tccd`, retry 4b | n/a | **not run**: sudo is denied in this session | n/a | n/a | n/a | n/a | n/a |

Run 1 of 6a not finishing in 10 s is unexplained (replayd's capture was live, 281 frames at 08:33:49); run 2 finished inside 10 s.
Likely first-capture warm-up, but I did not test that.

## Process chain (from this session's shell)

| pid | ppid | process | responsible pid |
|-----|------|---------|-----------------|
| 1 | 0 | `/sbin/launchd` | |
| 826 | 1 | `/bin/bash /Users/admin/bin/agent-runner` (the LaunchAgent `com.agent-images.runner` job, program `/bin/zsh -l -c 'exec "$HOME/bin/agent-runner"'`, exec'd to bash) | 826 |
| 879 | 826 | `claude self-hosted-runner ...` | 879 (self) |
| 1053 | 879 | `claude --print --sdk-url ...` (the session) | 879 |
| 1519 | 1053 | `/bin/zsh -c ...` (the Bash tool's shell) | 879 |

Full output: `process-chain.txt`, `responsible-pids.txt`.

## TCC schema (identical in system and per-user database, macOS 27.2)

```
CREATE TABLE access (service TEXT NOT NULL, client TEXT NOT NULL, client_type INTEGER NOT NULL,
 auth_value INTEGER NOT NULL, auth_reason INTEGER NOT NULL, auth_version INTEGER NOT NULL, csreq BLOB,
 policy_id INTEGER, indirect_object_identifier_type INTEGER, indirect_object_identifier TEXT NOT NULL DEFAULT 'UNUSED',
 indirect_object_code_identity BLOB, flags INTEGER, last_modified INTEGER NOT NULL DEFAULT (CAST(strftime('%s','now') AS INTEGER)),
 pid INTEGER, pid_version INTEGER, boot_uuid TEXT NOT NULL DEFAULT 'UNUSED',
 last_reminded INTEGER NOT NULL DEFAULT (CAST(strftime('%s','now') AS INTEGER)), one_time_reprompt_eligible INTEGER,
 reminder_count INTEGER NOT NULL DEFAULT 0,
 PRIMARY KEY (service, client, client_type, indirect_object_identifier),
 FOREIGN KEY (policy_id) REFERENCES policies(id) ON DELETE CASCADE ON UPDATE CASCADE);
```

`kTCCServiceScreenCapture` rows (both databases, all auth_value 2, csreq NULL): `/bin/zsh` (type 1), the Tart guest agent,
`/usr/bin/osascript`, `/usr/libexec/sshd-keygen-wrapper`, `org.python.python` (type 0); the system DB also has
`com.apple.screensharing.agent`. No row for `claude`. The replayd `ScreenCaptureApprovals.plist` has `/bin/zsh` and the
Tart guest agent (hint date 2099), none for `claude`. The per-user database is at
`/private/var/containers/Data/ProtectedSystem/<uuid>/Data/Library/Application Support/com.apple.TCC/TCC.db` and `lsof` finds
it without sudo here. Everything is in `tcc-state.txt`; `grant-privacy.sh` matches this schema.

## Other findings

- **Prompts stay on screen.** The denied `claude` request raises a Screen Recording dialog (tccd: "Notifying for access
  kTCCServiceScreenCapture ... responsiblePath: .../claude"), and it sits in every later capture, `la-exec-2.png` and
  `la-keep-2.png`. A microphone prompt for `SimulatorTrampoline.xpc` (kTCCServiceMicrophone, from the Simulator) is on screen too;
  `grant-privacy.sh` doesn't grant Microphone. Neither blocks the capture, but both would land in an App Store preview.
- **Xcode 27.2 has no `Simulator.app`.** `open -a Simulator` fails ("Unable to find application named 'Simulator'");
  `Contents/Applications/` holds `DeviceHub.app` instead (bundle id `com.apple.dt.Devices`). `grant-privacy.sh` grants
  Automation for `com.apple.iphonesimulator`, which no longer exists here. Worth a look in s2/s3.
- **`timeout 30` is not enough for ffmpeg avfoundation** when the capture is stuck: it ignores SIGTERM. Use `timeout -k`.
- **simctl recordVideo needs no TCC** and produced a real, non-black video, but at device resolution and only for frames
  that change (0.67 s of media for 5 s of a mostly static page).
- `system_profiler SPDisplaysDataType` returns nothing on this VM; the display is `AppleParavirtDisplay`, 1024x768 at 2x
  (`display-probe.txt`). `CGPreflightScreenCaptureAccess()` is false for the session shell.
- `brew install ffmpeg` (9.1) takes about 30 s.

## Files

`facts.txt`, `process-chain.txt`, `responsible-pids.txt`, `responsible-why.txt`, `tcc-state.txt`, `sim-boot.txt`,
`display-probe.txt`, `attempts.log`, `ffmpeg-devices.txt`, `ffmpeg-record.txt`, `simctl-record.txt`, `video-analysis.txt`,
`tcc.log` (4.7 MB, log show 08:25:55 onward), `tcc-decisions.txt`, `sim.mov`, `la-keep.mov`, `la-exec.mov`, `frames/`,
`probes/` (the two throwaway LaunchAgent plists), `scripts/` (display probe, responsible-pid probe, the decision extractor).
No file is over 10 MB, so nothing went to `$AGENT_OUTPUTS`.
