# Screen recording on mac runner VMs

Status: approved 2026-12-08, s2 to s4 merged (Agerpoint/agent-images#2); s5 is the Owner gate. Owner: not needed. Branch: `claude/upbeat-lamport-r556pz`.
Handle: kestrel
Budget: about $3 for the run (API-equivalent): s2-s4 on Sonnet high, one Opus `/code-review`, the PR driver, the s5 smoke session. Spent: not measured (one Sonnet high session for s2 to s4).

## Goal

A session on a fresh `mac` runner VM records the screen with no prompt and no dialog on
screen (`screencapture -v -V 5 out.mov`, or ffmpeg avfoundation), producing a non-empty,
non-black video, so a job can make an App Store preview. Done when a smoke session on a
VM cloned from the rebuilt image passes and the Owner has seen its frames.

**Why it fails today** (s1, results in `tests/sessions/results/mac/20261208T082510Z-screen-recording/`
on branch `claude/eloquent-fermi-iyp2zo`; macOS 27.2, Xcode 27.2, Claude Code 2.1.337).
SIP is already off: the Cirrus `-xcode` base image is built from a SIP-disabled base,
and `grant-privacy.sh` already writes Screen Recording, Accessibility, synthetic input,
Input Monitoring and Automation rows into both TCC databases, plus the replayd
`ScreenCaptureApprovals.plist`. All of them name `/bin/zsh`. But tccd holds the runner's
`claude` process responsible for every session command
(`identifier=com.anthropic.claude-code`, `responsible_path=/opt/homebrew/Caskroom/claude-code@latest/<version>/claude`):
the runner disclaims responsibility from its parent, and the session and its shells
inherit it. No row names `claude`, so screen capture is denied and tccd leaves a Screen
Recording dialog on screen. The `/bin/zsh` grants still work for anything launchd starts
directly (s1 steps 6a, 6b, `exec` or not). `claude` moves path on every release, and the
runner upgrades it at each VM start, so a build-time path row would go stale.

So every `/bin/zsh` grant has been dead for session commands, not only Screen
Recording. This plan makes design §3's decision ("any session code can record the screen
and drive the UI of its own throwaway VM") true in practice; review it as that.

Also from s1: `simctl io recordVideo` records the Simulator's framebuffer with no TCC at
all; Xcode 27.2 ships `DeviceHub.app` (`com.apple.dt.Devices`) instead of
`Simulator.app`; a Microphone prompt for `SimulatorTrampoline.xpc` sits on screen; ffmpeg
avfoundation ignores SIGTERM when stuck (`timeout -k`).

**Decided (2026-12-08, Owner): one image, no capture variant.** SIP-off stays inherited
from Cirrus and gets documented. A variant would double the ~150 GB image per host, and
re-enabling SIP (even as a last build step) would block runtime grants, add recoveryOS
keystroke automation to every build, and buy little, since each session already has root
in a VM thrown away after it. Re-enabling SIP last stays a possible follow-up for
customer-like fidelity.

Not planned: changing the runner LaunchAgent to keep zsh as the parent (s1 showed it
changes nothing); per-tool rows for screencapture, ffmpeg, bash or xcodebuild (children
inherit the responsible process); `sshd-keygen-wrapper` (not in the runtime path).

## Shape

Creates:
- `images/macos/files/agent-grant-tcc.sh`: grants one client at build time and at runner
  start; the grant code moves here from `grant-privacy.sh` so both use one copy
- `images/macos/files/agent-screen-smoke.sh`: the record-and-check smoke; nothing in the
  image records video today
- `tests/sessions/screen-recording.md`: the session test that runs the smoke on a fresh
  VM, beside `mac.md`
Modifies:
- `images/macos/scripts/grant-privacy.sh`
- `images/macos/scripts/setup-user.sh`
- `images/shared/runners/claude.sh`
- `scripts/host-runner-run.sh`
- `tests/unit/test_shared_runner.py`
- `images/macos/Brewfile`
- `specs/design.md`
- `docs/versions.md` (`README.md` until the 2026-12-11 upstream sync moved its tables)
- `tests/sessions/mac.md`
- `scripts/runner-once.sh`
- `Makefile`
- `Makefile.md`
- `.env.example`
Removes:
- `specs/handoffs/plan-screen-recording-kestrel.md`
- `specs/handoffs/prompt-s1-screen-recording-kestrel.md`

## Execution

Recommended: this session (Execute), Sonnet 5.5 high (s2 [exec] is the highest tier). One repo, one PR, 3 executable steps left (s2, s3, s4) in 2 prospective waves, no [xdeep]: direct-sized (rule 1). s5 is an Owner gate (build on the Mac host, smoke on a `mac` runner session), not a step the session runs.
Runner-up: this session with subagents, Sonnet high, s4 to a Haiku medium subagent, if s4 grows past the edits listed; not worth a brief today.
Chosen: this session (Execute), Sonnet 5.5 high (2026-12-08)

## Steps

### ⬜ m1 - Sessions on a fresh mac VM record the screen with no prompt

The rebuilt `agent-macos` image grants the runner's `claude`, and a smoke session proves
it with frames.

#### ✅ s1 - [exec] Diagnose on a fresh VM

Done 2026-12-08 in session_01BNKwNYJ4d5SoNzS29JRgCR; results on
`claude/eloquent-fermi-iyp2zo` (see Goal). Its prompt was
`specs/handoffs/prompt-s1-screen-recording-kestrel.md` (removed in s4; in the branch history).

#### ✅ s2 - [exec] Grant the runner's `claude` at runner start

- **One script grants a client.** New `images/macos/files/agent-grant-tcc.sh`, installed
  by `setup-user.sh` as `~/bin/agent-grant-tcc`: given a program path, it writes every
  service and Automation target into both TCC databases for that path (client_type 1),
  with a `csreq` taken from the binary (`codesign -d -r-` piped to `csreq -r- -b`), and
  adds the path to replayd's `ScreenCaptureApprovals.plist` (2099 hint date). The
  services, targets, the per-user database lookup (`user_tcc_database`) and the plist
  code move here from `grant-privacy.sh`, which shrinks to the build-time checks and
  `agent-grant-tcc /bin/zsh` plus the Tart guest agent (AGENTS.md "One source per
  fact"). It reads the table's columns from the live schema rather than assuming them.
- **Grant `claude` at runner start.** `images/shared/runners/claude.sh` runs
  `agent-grant-tcc "$(realpath "$(command -v claude)")"` on macOS, after the cask upgrade
  and the quarantine clear, before `exec claude`, so tccd has no cached decision for the
  new process. A failure warns and the runner still starts (as a failed upgrade does).
- **Never on the host runner.** `scripts/host-runner-run.sh` runs the same `claude.sh`
  on the Owner's own Mac, as the Owner. The grant must not run there: gate it on
  something only the image provides (recommended: the helper's presence at
  `~/bin/agent-grant-tcc`, which only `setup-user.sh` installs, plus an explicit
  `CLAUDE_GRANT_TCC=false` exported by `host-runner-run.sh` as a second lock). Record
  the choice in the commit.
- **Simulator.** Add `com.apple.dt.Devices` (DeviceHub) to the Automation targets; keep
  `com.apple.iphonesimulator` while older Xcodes exist. Add `kTCCServiceMicrophone` for
  the client s1 saw prompting (`SimulatorTrampoline.xpc`): find its exact client id with
  `codesign -d` on the Xcode 27.2 bundle at build time, or fall back to granting
  Microphone to `claude` too and let s5's log say which client asked.
- **1920x1080 display** (Q1). A `VM_DISPLAY` setting beside `VM_CPU` and `VM_MEMORY_GB`,
  default `1920x1080`, applied with `tart set "$vm" --display` in `scripts/runner-once.sh`
  and in the Makefile's `vm-create`, following how those two settings are read today;
  `Makefile.md`'s variable table and `.env.example` gain the row. s1 measured
  1024x768 at 2x (captured at 2048x1536), so expect 3840x2160 captures, an exact 2x of
  the 1920x1080 Mac App Store preview size, which the preview job scales down.
- **SIP check.** `grant-privacy.sh` fails the build with a clear message if
  `csrutil status` doesn't report disabled.

Checks: `make lint` and `make test` pass; new cases in `tests/unit/test_shared_runner.py`
(fake `uname`, fake helper): on Darwin `claude.sh` runs the helper with the real `claude`
path before starting the runner; a failing helper warns and the runner still starts; on
Linux, and with `CLAUDE_GRANT_TCC=false`, it never runs. Delete each guard and watch its
test go red (AGENTS.md "Tests that can fail"). s1 is the end-to-end red case.

#### ✅ s3 - [exec] Screen-recording smoke and its session test

- `images/macos/files/agent-screen-smoke.sh`, installed as `~/bin/agent-screen-smoke`:
  boots an iPhone simulator and opens DeviceHub so something moves, records
  `screencapture -v -V 5` under `timeout -k`, and checks: file non-empty, `ffprobe`
  duration about 5 s, `signalstats` mean luma above a floor on every sampled frame. It
  extracts 5 frames and a contact sheet, screenshots the display after the recording to
  show no dialog, and pulls the TCC decision lines from `log show` (the request's
  responsible client and `authValue`). It also asserts the display is 1920x1080 points
  and the capture an exact 2x of it. Exits non-zero on any failed check.
- `ffmpeg` in `images/macos/Brewfile` (the preview job transcodes with it anyway).
- `tests/sessions/screen-recording.md`: the session test that runs the smoke, also tries
  ffmpeg avfoundation and `simctl io recordVideo`, and commits the results under
  `tests/sessions/results/mac/<UTC timestamp>-screen-recording/` with no pull request.

Checks: `make lint` passes. The smoke itself runs in s5.

#### ✅ s4 - [fast] Docs

`specs/design.md`: §2 gains "SIP is off, inherited from the Cirrus base image"; §3's
privacy row names `claude` as the responsible process, the runtime grant, why a
build-time path row can't work, the host-runner exclusion, and the SIP-off rationale
(the Owner's decision above). `docs/versions.md` mentions ffmpeg in the image packages row.
`tests/sessions/mac.md` links `screen-recording.md`, and its "Simulator window" wording
becomes DeviceHub. Remove `specs/handoffs/plan-screen-recording-kestrel.md` and
`specs/handoffs/prompt-s1-screen-recording-kestrel.md` (this file replaces them).

Checks: every doc the diff touches is in the PR (AGENTS.md has no `## Docs` map; check by
hand against the diff).

#### ⬜ s5 - Build the image and run the smoke on a fresh VM (Owner gate)

Not agent work: the image builds only on the Mac build host, and the smoke must run in a
session on the `mac` runner type, which is a fresh VM. After s2 to s4 are pushed and the
PR is a draft with green CI:

1. The Owner runs `make build` on the build host from the PR branch (the Execute session
   hands over a runbook page for it).
2. The Owner starts a `mac` runner session with `tests/sessions/screen-recording.md`
   (the Execute session prints its prompt, or sends it to a session the Owner names).
3. The Execute session reads the results branch, checks the smoke passed and the log
   shows the `claude` row allowed the capture, and shows the Owner a phone-sized contact
   sheet. A failure goes back to s2 with the log, not into a new plan.

Done when: the smoke passed on a fresh VM from the rebuilt image and the Owner has seen
the frames.

## Open questions

- **Q1. Is the App Store preview for an iOS app or a Mac app?** It decides whether
  runner VMs need a bigger display. s1 measured the VM display at 1024x768 (2x, captured
  at 2048x1536), and Mac App Store previews are 1920x1080. (a) iOS only: no display
  change; preview jobs should use `simctl io recordVideo`, which needs no TCC and records
  at device resolution; s3's session test covers it. (b) Mac, or both (Recommended until
  you say iOS only): add to s2 a `tart set <vm> --display 1920x1080` in
  `scripts/runner-once.sh` before the VM starts, which every mac session then gets (a
  bigger framebuffer, nothing else); s3's smoke asserts the size. (c) Not decided yet:
  plan as (a) and add the display change when a Mac preview is needed.
  Answered: (b), 2026-12-08: the preview is for a Mac app. s2 and s3 carry the display
  change.
