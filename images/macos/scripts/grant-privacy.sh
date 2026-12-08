#!/bin/bash
# Pre-approves the macOS privacy permissions (TCC) that session commands need
# for UI testing and screen recording, for the clients known at build time:
# /bin/zsh, the Tart guest agent, and the Simulator's microphone client.
# agent-grant-tcc does the writing (one copy of the services, the Automation
# targets and the database code); the runner start grants `claude`, whose path
# changes with every release (images/shared/runners/claude.sh).
#
# Deliberate (specs/design.md §3): any code a session runs can record the VM's
# screen and drive its UI. The VM serves one session, is thrown away after it,
# and its user already has passwordless sudo. That rests on SIP being off, which
# the Cirrus `-xcode` base image is built with; this script checks it, so a base
# image that turns it on fails the build here rather than at the first session.
#
# Commands over `tart exec` are checked as the Tart guest agent, which the base
# image already grants. Runs in the guest as the guest user, who is logged in, so
# the per-user tccd is running.
set -euo pipefail

readonly grant="$HOME/bin/agent-grant-tcc"

log() { printf '==> grant-privacy: %s\n' "$*"; }

sip="$(csrutil status 2>&1 || true)"
if [[ "$sip" != *"System Integrity Protection status: disabled"* ]]; then
	echo "SIP is not disabled (csrutil status: ${sip:-no output}); the TCC databases can't be written." >&2
	echo "The Cirrus -xcode base image is built with SIP off; check the base image." >&2
	exit 1
fi

"$grant" /bin/zsh

tart_guest_agent="$(realpath /opt/homebrew/bin/tart-guest-agent 2>/dev/null || true)"
if [[ -n "$tart_guest_agent" ]]; then
	"$grant" "$tart_guest_agent"
fi

# Xcode 27's Simulator asks for the microphone from SimulatorTrampoline.xpc, a
# client of its own, not a child of the session's shell. Find its bundle
# identifier in the Xcode bundle. If it isn't found, the runner's `claude` still
# gets Microphone at start, and the smoke's TCC log says which client asked
# (tests/sessions/screen-recording.md).
developer_dir="$(xcode-select -p 2>/dev/null || true)"
trampoline=""
if [[ -n "$developer_dir" ]]; then
	trampoline="$(find "$developer_dir/Library" "$developer_dir/Platforms" /Library/Developer \
		-maxdepth 8 -name 'SimulatorTrampoline.xpc' -print -quit 2>/dev/null || true)"
fi
trampoline_id=""
if [[ -n "$trampoline" ]]; then
	trampoline_id="$(codesign -d --verbose=2 "$trampoline" 2>&1 | sed -n 's/^Identifier=//p' | head -n 1)" || true
fi
if [[ -n "$trampoline_id" ]]; then
	log "SimulatorTrampoline.xpc is $trampoline_id ($trampoline)"
	"$grant" --bundle "$trampoline_id" kTCCServiceMicrophone
else
	log "no SimulatorTrampoline.xpc under $developer_dir; its Microphone prompt isn't pre-approved"
fi
