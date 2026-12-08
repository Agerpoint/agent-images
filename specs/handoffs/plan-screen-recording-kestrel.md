# Plan: screen recording without a prompt on the mac image

Status: scope decided (A); s1 handed to a `mac` runner session, waiting on its results. Branch `claude/upbeat-lamport-r556pz`.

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

## Likely cause (hypothesis, s1 confirms or kills it)

The grant names the wrong responsible process. The LaunchAgent runs
`/bin/zsh -l -c 'exec "$HOME/bin/agent-runner"'`, and the chain execs all the way down:
zsh → `agent-runner` (bash) → `claude.sh` (bash) → `exec claude`. The launchd job's pid
ends up running the `claude` binary, so TCC attributes every session command to `claude`,
not `/bin/zsh`. The grant and the replayd entry never match. Worse, `claude` moves path
on every VM start (`brew upgrade --cask` / `claude update` in `runners/claude.sh`), so
granting it by path would break on the next release.

If that holds, the fix is to keep `/bin/zsh` as the long-lived responsible process (no
`exec` at the top of the chain), not to add rows for screencapture, ffmpeg, bash and
xcodebuild. Children inherit the responsible process, so per-tool rows are unnecessary
for anything a session starts.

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

#### s2 - Fix the grant [deep]

Depends on s1. If the hypothesis holds:

- LaunchAgent keeps `/bin/zsh` as the parent instead of exec'ing. zsh doesn't forward
  SIGTERM, so it needs a trap that forwards TERM to the runner and waits, or launchd's
  stop stops draining (the 120 s `ExitTimeOut` exists for the push-on-stop). Test the
  stop path, not just the start.
- Rows get a real `csreq` computed in the guest at build time (`codesign -d -r-` →
  `csreq -r- -b`), e.g. `identifier "com.apple.zsh" and anchor apple`. NULL works today
  for Cirrus, but a pinned requirement costs one line per client and survives schema
  tightening. Read the column list from the live table, don't hardcode it.
- `grant-privacy.sh` fails the build loudly if `csrutil status` isn't disabled, instead
  of the sqlite error it'd hit today if Cirrus ever turned SIP back on.
- Keep the replayd entry keyed to the same responsible path.

If s1 says otherwise (e.g. macOS 27 rejects path clients for Screen Recording and wants
an app bundle, per the 26 Settings change you mentioned), the fallback is a tiny signed
launcher `.app` as the LaunchAgent's program, granted by bundle id. Bigger; back to you
before building it.

Test that can fail: the s3 smoke with the s2 change reverted must show the prompt or
denial (AGENTS.md "Tests that can fail").

#### s3 - Smoke: record, check, extract frames [exec]

`images/macos/files/agent-screen-smoke.sh`, run from the session test: put something
moving on screen (Simulator, or a window with a clock), `screencapture -v -V 5 out.mov`,
then check the file is non-empty, `ffprobe` duration ≈ 5 s, and ffmpeg `signalstats`
mean luma above a floor on every sampled frame (non-black); extract 5 frames as PNG and
a contact sheet. Also screenshot the display mid-run to prove no dialog showed. Adds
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
