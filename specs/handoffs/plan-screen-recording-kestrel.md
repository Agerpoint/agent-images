# Plan: screen recording without a prompt on the mac image

Status: s1 done (cause found, plan revised below); s2 waits on the Owner's go. Branch `claude/upbeat-lamport-r556pz`.

## Goal

A session on a fresh `mac` runner VM records the screen with no prompt (`screencapture -v
-V 5 out.mov`, or ffmpeg avfoundation), producing a non-empty, non-black video, so a job
can make an App Store preview.

## What the repo does today (read before planning)

The premise "SIP is on and nothing grants Screen Recording" doesn't match the repo.

- **SIP is already off on every `mac` VM.** `make build` starts from
  `ghcr.io/cirruslabs/macos-<codename>-xcode:latest`. Cirrus builds that image as
  vanilla, then `disable-sip.pkr.hcl` (recoveryOS, `csrutil disable` typed through
  `boot_command`), then `base`, then `xcode` (cirruslabs/macos-image-templates
  `.github/workflows/base.yml`, `monthly.yml`). We inherit it; `specs/design.md` doesn't
  say so.
- **Screen Recording is already granted at build time.** `images/macos/scripts/grant-privacy.sh`
  writes `kTCCServiceScreenCapture` (plus Accessibility, PostEvent, ListenEvent, Apple
  Events) into both the system TCC.db and the per-user one (which macOS 27 moved into a
  ProtectedSystem container; the script already finds it through tccd's open files). It
  grants client `/bin/zsh`, path type, `csreq` NULL. It also writes the replayd
  `ScreenCaptureApprovals.plist` with a 2099 hint date for `/bin/zsh` and the Tart guest
  agent, which is the "bypass the private window picker" fix you described. Design
  decision row: `specs/design.md` §3, "Privacy permissions are pre-granted to /bin/zsh".
- **The guests are macOS 27 (Golden Gate), not 26.** Hosts and guests match
  (`MACOS_CODENAME_<major>` in the Makefile). Anything I know about 27's TCC is from
  betas, so every schema and behavior claim below gets checked on a VM in s1.
- **There's no SSH in the runtime path.** A session runs under the LaunchAgent
  `com.agent-images.runner`, so `sshd-keygen-wrapper` only matters to Packer's build SSH.
  `tart exec` runs under `tart-guest-agent`, which Cirrus already grants.

## Cause (s1, 2026-12-08)

Results: `tests/sessions/results/mac/20261208T082510Z-screen-recording/` on
`claude/eloquent-fermi-iyp2zo` (macOS 27.2, Xcode 27.2, Claude Code 2.1.337, SIP off).

tccd holds `claude` responsible for every session command: `identifier=com.anthropic.claude-code`,
`responsible_path=/opt/homebrew/Caskroom/claude-code@latest/2.1.337/claude`. The runner
process (`claude self-hosted-runner`) is responsible for itself, though bash
`agent-runner` is its parent, and the session and its shells inherit it. The binary
carries a `macDisclaimResponsibility` option, so `claude` disclaims on purpose. No row
names `claude`, so screencapture and ffmpeg are denied (`authReason 5`) and tccd puts a
Screen Recording dialog on screen.

My exec hypothesis was wrong: a LaunchAgent running `/bin/zsh -c 'exec screencapture ...'`
is still attributed to `/bin/zsh` and records fine, so changing the LaunchAgent fixes
nothing. Grants to `/bin/zsh` do work for anything launchd starts that way (6a, 6b).

Consequences:

- **Every `/bin/zsh` grant is dead for sessions**, not just Screen Recording.
  Accessibility, synthetic input and Automation from a session are checked as `claude`
  too, so design §3's UI-testing grants have never applied to session commands.
- `claude` moves path on every release (`brew upgrade --cask` at each VM start), so a
  path row written at build time goes stale.
- `simctl io recordVideo` needs no TCC and recorded a real, non-black video (device
  resolution, frames only on change).
- Xcode 27.2 ships `DeviceHub.app` (`com.apple.dt.Devices`) instead of `Simulator.app`;
  the Automation grant for `com.apple.iphonesimulator` targets an app that's gone.
- A microphone prompt for `SimulatorTrampoline.xpc` sits on screen; nothing grants
  Microphone. It would land in a preview.
- ffmpeg avfoundation ignores SIGTERM when stuck; use `timeout -k`.

## Scope decision: no separate image (decided: A, 2026-12-08)

You asked for SIP-off and the grants in a separate variant. Today the default image
already has both, so a variant only makes sense if the default goes back to SIP on.
Options:

| Option | Cost | Effect |
| --- | --- | --- |
| A. One image, fix the grant, document SIP-off (recommended) | None extra | Matches design §3 "One image" (the Xcode image is ~150 GB; a second one doubles host disk and build time) |
| B. `agent-macos-capture` variant; re-enable SIP on the default | Second image per host, recoveryOS keystroke automation (`csrutil enable`), new runner type | Default loses the grants current UI-test sessions use (grant-privacy.sh's system-DB writes fail with SIP on) |
| C. One image, re-enable SIP as the last build step | RecoveryOS keystroke automation only | Rows written while SIP was off survive `csrutil enable`, so grants stay and runtime SIP is on. Unproven on 27; a follow-up if you want SIP on, not needed for the goal |

A session already has passwordless sudo in a throwaway VM, so SIP-off adds little to its
blast radius; that's the argument design.md gets.

## Steps

### m1 - Screen recording on the mac image

#### s1 - Diagnose on a fresh VM [exec]

Run as a session on the `mac` runner type (it is a fresh VM). New session test
`tests/sessions/screen-recording.md`: `csrutil status`; `sw_vers`; the responsible
process of the session's shell (`ps -o pid,ppid,comm` up to launchd's job); TCC rows for
`kTCCServiceScreenCapture` in both databases; the replayd plist; then
`screencapture -v -V 5 out.mov` with `log stream --predicate 'subsystem == "com.apple.TCC"'`
capturing the `AttributionChain` and the decision. Same for `screencapture -x` (still)
and `ffmpeg -f avfoundation`. Commit the logs. Output: which client tccd checks and why
it says no, plus the exact access-table schema on this build.

Done when: we know the checked client and the denial reason, from logs, not guesses.

Prompt: `specs/handoffs/prompt-s1-screen-recording-kestrel.md`. It also probes the
hypothesis directly (a throwaway LaunchAgent with zsh kept as parent vs. exec'd) and
tries `simctl io recordVideo`, which needs no TCC.

#### s2 - Grant the runner's `claude` [deep]

Revised after s1. Not started; waiting on the Owner's go.

- **Runtime grant at runner start.** A macOS-only helper (`images/macos/files/agent-grant-runner-tcc.sh`,
  installed as `~/bin/agent-grant-runner-tcc`) runs from `runners/claude.sh` after the
  cask upgrade and before `exec claude`. It writes, into both TCC databases, the same
  services the image grants `/bin/zsh` for `realpath "$(command -v claude)"` (client_type 1),
  with a `csreq` taken from the binary (`codesign -d -r-` → `csreq -b`, so the row only
  matches Anthropic's signed build), and adds that path to replayd's
  `ScreenCaptureApprovals.plist`. Same mechanism s1 proved for `/bin/zsh`; only the client
  changes. The runner does it (passwordless sudo, SIP off per decision A); a session
  never needs to. A failure warns and the runner still starts.
- **One source for the grant list.** `grant-privacy.sh` and the new helper read the
  services, Automation targets and database lookup from one file (AGENTS.md "One source
  per fact").
- **Microphone and DeviceHub.** Add `com.apple.dt.Devices` to the Automation targets
  (keep the old id while older Xcodes exist). Grant Microphone to the client s3's log
  names for `SimulatorTrampoline.xpc` (s1 didn't commit `tcc.log`, so it's unknown yet).
- `grant-privacy.sh` fails loudly if `csrutil status` isn't disabled.
- Not doing: the LaunchAgent no-exec change (s1 showed it changes nothing).

Possible simplification once s3 passes: a build-time row by identifier
(`com.anthropic.claude-code`, client_type 0, the same csreq) would survive updates
without the runtime step, if tccd matches a bare signed binary that way. Untested; one
experiment, not in this PR.

Test that can fail: s1 is the red case (no `claude` row: denied, dialog on screen). s3
on the rebuilt image must go green, and its log must show the `claude` row being the
one that allowed it.

#### s3 - Smoke: record, check, extract frames [exec]

`images/macos/files/agent-screen-smoke.sh`, run from the session test: put something
moving on screen (DeviceHub with a booted simulator, or a window with a clock), `screencapture -v -V 5 out.mov`,
then check the file is non-empty, `ffprobe` duration ≈ 5 s, and ffmpeg `signalstats`
mean luma above a floor on every sampled frame (non-black); extract 5 frames as PNG and
a contact sheet. Also screenshot the display mid-run to prove no dialog showed, and
commit the TCC decision lines (from `log show`) proving the `claude` row allowed it. Adds
`ffmpeg` to `images/macos/Brewfile` (the preview job needs it to transcode anyway).

Done when: on a fresh VM from the rebuilt image, the smoke passes and the frames are in
the session's commit. I show you the contact sheet.

#### s4 - Docs [fast]

`specs/design.md` §2/§3: SIP is off, inherited from Cirrus, why that's acceptable, and
the responsible-process rule; README version/requirements table; `tests/sessions/mac.md`
links the new test.

## Who runs what

I can write and lint everything here (shellcheck, shfmt). I can't build or boot a Mac
VM from this Linux runner. `make build` runs on the Mac build host, and s1 and s3 run as
sessions on the `mac` type. That's either you on the host (runbook page when we get
there) or a host-runner session on that Mac. s1 needs no image change, so it can run
today against the current image.

## Decisions

- 2026-12-08, scope: A. One image, fix the grant, document SIP-off. Owner asked what C
  costs: sessions lose runtime `sudo sqlite3` grants (every new grant becomes a rebuild),
  recoveryOS keystroke automation in every build, unproven on 27, DTrace blocked; the
  gain is small because nothing on a VM persists. C stays a possible follow-up for
  customer-like fidelity.

## Open questions

1. Is the preview for an iOS app or a Mac app? For iOS, `xcrun simctl io booted
   recordVideo` records the Simulator's framebuffer at device resolution with no TCC at
   all, and that's what App Store previews want; screen recording of the Mac display
   gives you the Simulator window at the VM's resolution. For a Mac app, note Tart's
   default display is 1024x768 and Mac previews need 1920x1080, so runner VMs need
   `tart set --display 1920x1080` (one line in `runner-once.sh`). macOS XCUITest video
   capture also grants per-project runner bundle ids, which can't be baked in generically.
