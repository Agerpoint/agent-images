# What this fork changes

`Agerpoint/agent-images` is a fork of `lolay/agent-images`. As of 2026-12-11 it is
synced with upstream `main` (`5cd8ec4`, 134 commits pulled in) and carries one change on
top: prompt-free screen recording on `mac` runner VMs. Everything else, the GCP
backend, Android, the toolsets, the docs restructure, is upstream's.

The delta is about 1,000 lines across 24 files, all from one plan,
[specs/mac-screen-recording.md](../specs/mac-screen-recording.md), merged into the fork
as Agerpoint/agent-images#2. Diff it with `git diff upstream/main main`.

## The problem it fixes

Upstream pre-grants the macOS privacy permissions (Screen Recording, Accessibility,
synthetic input, Automation) to `/bin/zsh`, on the theory that the runner LaunchAgent
starts zsh and macOS holds it responsible for every session command. That theory is
wrong on current macOS: the runner's `claude` process disclaims its parent, so tccd
checks `claude` (`com.anthropic.claude-code`) for everything a session runs. No row
names `claude`, so `screencapture` is denied and a consent dialog sits on a screen
nobody is watching. Every `/bin/zsh` grant has been dead for session commands, not just
screen recording. This affects upstream too.

## What the fork does

The grant moves to the runner's `claude`, at runner start. `claude` changes path on
every release and the runner upgrades it at each VM start, so a build-time grant would
go stale. `images/shared/runners/claude.sh` now calls a new
`images/macos/files/agent-grant-tcc.sh` (installed as `~/bin/agent-grant-tcc`) after
the upgrade and before the runner starts, so tccd has no cached decision for the new
binary. It writes both TCC databases and the replayd screen-capture approvals, and
checks the rows took. Microphone joins the granted services, for `claude` as well (the
Simulator asks for it), and DeviceHub
joins the Automation targets (Xcode 27.2 ships it in place of `Simulator.app`).

`images/macos/scripts/grant-privacy.sh` shrinks to a caller of the same helper for the
build-time clients (`/bin/zsh`, the Tart guest agent, and Microphone alone for the
Simulator's `SimulatorTrampoline.xpc` by bundle id), and now fails the build if a new
Cirrus base image turns SIP on, since the grants depend on SIP being off.

The host runner never grants. It runs on someone's own Mac, so `scripts/host-runner-run.sh`
sets `CLAUDE_GRANT_TCC=false`, and the helper only exists in the image anyway.

Runner VMs get a fixed 1920x1080-point display (`VM_DISPLAY`, passed as
`tart set --display` by `make vm-create` and `scripts/runner-once.sh`), so captures come
out at 3840x2160, an exact 2x of the Mac App Store preview size. The image gains
`ffmpeg` for transcoding previews and for the smoke check.

`agent-screen-smoke` (`images/macos/files/agent-screen-smoke.sh`) records five seconds
and checks the result is present, the right length, not black and the right size.
[tests/sessions/screen-recording.md](../tests/sessions/screen-recording.md) runs it on
a fresh VM.

## Decided along the way

One image, SIP stays off (2026-12-08). A SIP-on variant would double the ~150 GB image
per host, and re-enabling SIP as a last build step would block the runtime grant. Each
session already has root in a throwaway VM, so SIP buys little there. Recorded in
[specs/design.md](../specs/design.md) §3.

## Still open

s5 of the plan, the Owner gate: build the image on the Mac host and run the
screen-recording session test on a fresh VM. Until that passes, the change is unit
tested (`tests/unit/test_grant_tcc.py`, `test_shared_runner.py`) but not proven on a
real VM.

## Worth sending upstream

The `/bin/zsh` finding is an upstream bug, and nothing in the fix is Agerpoint-specific.
Upstreaming it would leave this fork with no delta and make future syncs trivial. The
2026-12-11 sync had four conflicts, all from upstream rewriting files this change
touches (`README.md`, `claude.sh`, `setup-user.sh`, `specs/design.md`).
