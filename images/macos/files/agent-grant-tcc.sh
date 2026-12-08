#!/bin/bash
# Pre-approves the macOS privacy permissions (TCC) a session's commands need for
# UI testing and screen recording, for one client. Installed as
# ~/bin/agent-grant-tcc. Two callers: grant-privacy.sh at image build time
# (/bin/zsh and the Tart guest agent), and agent-runner-claude at every runner
# start (the `claude` binary, whose path moves with each release).
#
# Usage:
#   agent-grant-tcc PROGRAM_PATH
#       Every service below plus Automation of every target below, for the
#       program at PROGRAM_PATH (a client of type 1, with a csreq taken from the
#       binary), in both TCC databases, and replayd's screen-capture approvals.
#   agent-grant-tcc --bundle BUNDLE_ID SERVICE...
#       Only the named services, for a client known by bundle identifier (type 0).
#
# Why a path per release: tccd holds the process that disclaimed its parent
# responsible, here the runner's `claude`, for every command a session runs, so
# a grant to /bin/zsh doesn't cover them (specs/design.md §3). Nobody is at a
# runner VM's screen, so an unanswered consent dialog blocks the command that
# asked and every later request behind it.
#
# Deliberate (specs/design.md §3): any code a session runs can record the VM's
# screen and drive its UI. The VM serves one session, is thrown away after it,
# and its user already has passwordless sudo. Never run this on a host that is
# somebody's own Mac (scripts/host-runner-run.sh sets CLAUDE_GRANT_TCC=false).
#
# Automation is granted per target app: a target not listed here still prompts,
# so add it to automation_targets.
#
# Writes both TCC databases the way the Cirrus base image does (sqlite3 as root,
# SIP is off). Runs in the guest as the guest user (passwordless sudo), who is
# logged in, so the per-user tccd is running.
set -euo pipefail

readonly services=(
	kTCCServiceScreenCapture # Screen Recording
	kTCCServiceAccessibility # control the computer, read UI (menu bar, Dock)
	kTCCServicePostEvent     # synthetic keyboard and mouse events
	kTCCServiceListenEvent   # Input Monitoring
	kTCCServiceMicrophone    # the Simulator's SimulatorTrampoline.xpc asks for it
)
readonly automation_targets=(
	com.apple.systemevents # UI scripting: menu bar, Dock, app windows
	com.apple.dock
	com.apple.dt.Devices # DeviceHub, which replaced Simulator.app in Xcode 27
	com.apple.iphonesimulator
	com.apple.dt.Xcode
	com.apple.finder
	com.apple.Safari
	com.apple.Terminal
)
# What an access row must have; the rest comes from the table's own defaults.
readonly required_columns=(service client client_type auth_value auth_reason auth_version
	indirect_object_identifier_type indirect_object_identifier)

log() { printf '==> agent-grant-tcc: %s\n' "$*"; }
die() {
	printf 'agent-grant-tcc: %s\n' "$*" >&2
	exit 1
}

# macOS 27 moved the per-user database into a ProtectedSystem container; find it
# through the files the user's tccd has open, as the Cirrus base image does.
user_tcc_database() {
	local major
	major="$(sw_vers -productVersion | cut -d. -f1)"
	if ((major < 27)); then
		printf '%s\n' "$HOME/Library/Application Support/com.apple.TCC/TCC.db"
		return
	fi
	sudo lsof -a -u "$(id -u)" -c tccd -Fn |
		sed -n 's|^n\(/private/var/containers/Data/ProtectedSystem/.*/Data/Library/Application Support/com.apple.TCC/TCC.db\)$|\1|p' |
		sort -u
}

# At runner start the GUI session may be seconds old, and tccd opens its
# database when it starts: wait for it.
find_user_database() {
	local db attempt
	for attempt in 1 2 3 4 5 6 7 8 9 10; do
		db="$(user_tcc_database)"
		if [[ -n "$db" ]]; then
			break
		fi
		((attempt == 10)) || sleep 2
	done
	[[ -n "$db" && "$(printf '%s\n' "$db" | wc -l | tr -d ' ')" == 1 ]] ||
		die "expected exactly one user TCC database, found: ${db:-none}"
	sudo test -f "$db" || die "user TCC database does not exist: $db"
	printf '%s\n' "$db"
}

# The program's designated requirement compiled to the blob tccd stores, as
# hex for a SQL X'..' literal. Empty when the binary has none (unsigned): the
# row then has no csreq, which tccd accepts for a path client.
csreq_hex() {
	local program="$1" requirement blob hex
	requirement="$(codesign -d -r- "$program" 2>&1 | sed -n 's/^designated => //p')"
	[[ -n "$requirement" ]] || return 0
	blob="$(mktemp)"
	if printf '%s\n' "$requirement" | csreq -r- -b "$blob" 2>/dev/null; then
		hex="$(od -An -v -tx1 "$blob" | tr -d ' \n')"
	fi
	rm -f "$blob"
	printf '%s' "${hex:-}"
}

# The table's columns, read from the live database: macOS adds columns between
# releases, and the build must say so instead of writing a row the table would
# reject or half-fill.
check_schema() {
	local db="$1" columns column missing
	columns="$(sudo sqlite3 "$db" "SELECT name FROM pragma_table_info('access');")"
	for column in "${required_columns[@]}"; do
		grep -qx "$column" <<<"$columns" || die "$db: the access table has no $column column (columns: $(tr '\n' ' ' <<<"$columns"))"
	done
	# A NOT NULL column with no default that this script doesn't set would make
	# every insert fail, or fill it with a wrong value.
	missing="$(sudo sqlite3 "$db" "SELECT name FROM pragma_table_info('access')
		WHERE \"notnull\" = 1 AND dflt_value IS NULL
		AND name NOT IN ($(printf "'%s'," "${required_columns[@]}" | sed 's/,$//'));")"
	[[ -z "$missing" ]] || die "$db: the access table now requires $(tr '\n' ' ' <<<"$missing")"
	if grep -qx csreq <<<"$columns"; then
		printf 'csreq\n'
	fi
}

client="" client_type=1
granted=("${services[@]}")
case "${1:-}" in
--bundle)
	[[ $# -ge 3 ]] || die "usage: agent-grant-tcc --bundle BUNDLE_ID SERVICE..."
	client="$2"
	client_type=0
	shift 2
	granted=("$@")
	;;
-* | "") die "usage: agent-grant-tcc PROGRAM_PATH | --bundle BUNDLE_ID SERVICE..." ;;
*)
	[[ $# -eq 1 ]] || die "usage: agent-grant-tcc PROGRAM_PATH"
	client="$1"
	[[ -x "$client" ]] || die "$client is not an executable program"
	;;
esac

csreq=""
if ((client_type == 1)); then
	csreq="$(csreq_hex "$client")"
	[[ -n "$csreq" ]] || log "$client has no designated requirement; the grant has no csreq"
fi

rows=()
for service in "${granted[@]}"; do
	rows+=("('$service', '$client', $client_type, 2, 0, 1, NULL, 'UNUSED'@CSREQ@)")
done
if ((client_type == 1)); then
	for target in "${automation_targets[@]}"; do
		rows+=("('kTCCServiceAppleEvents', '$client', $client_type, 2, 0, 1, 0, '$target'@CSREQ@)")
	done
fi

user_db="$(find_user_database)"
# AGENT_TCC_SYSTEM_DB is the unit test's seam; nothing else sets it.
system_db="${AGENT_TCC_SYSTEM_DB:-/Library/Application Support/com.apple.TCC/TCC.db}"
# Both schemas first, so a table this script can't write fails before either
# database is touched, not after one has the rows.
csreq_in_system_db="$(check_schema "$system_db")"
csreq_in_user_db="$(check_schema "$user_db")"
for db in "$system_db" "$user_db"; do
	has_csreq_column="$csreq_in_system_db"
	[[ "$db" != "$user_db" ]] || has_csreq_column="$csreq_in_user_db"
	columns="service, client, client_type, auth_value, auth_reason, auth_version, indirect_object_identifier_type, indirect_object_identifier"
	values="$(
		IFS=,
		printf '%s' "${rows[*]}"
	)"
	if [[ -n "$has_csreq_column" && -n "$csreq" ]]; then
		columns="$columns, csreq"
		literal=", X'$csreq'"
		values="${values//@CSREQ@/$literal}"
	else
		values="${values//@CSREQ@/}"
	fi
	sudo sqlite3 "$db" "INSERT OR REPLACE INTO access ($columns) VALUES $values;"
	count="$(sudo sqlite3 "$db" "SELECT count(*) FROM access WHERE client = '$client' AND client_type = $client_type AND auth_value = 2;")"
	((count >= ${#rows[@]})) || die "$db: expected ${#rows[@]} grants for $client, found $count"
	log "$db: $count grants for $client"
done

((client_type == 1)) || exit 0

# Screen Recording has a second, separate prompt: "... is requesting to bypass
# the system private window picker and directly access your screen and audio."
# replayd shows it on a program's first direct capture and again every 30 days,
# tracked per program path in this plist. It doesn't block the capture, but it
# stays on screen and lands in every later screenshot. Setting the next alert
# date far out means it never shows.
readonly capture_approvals="$HOME/Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist"
python3 - "$capture_approvals" "$client" <<'PY'
import datetime
import os
import plistlib
import sys

path, program = sys.argv[1], sys.argv[2]
approvals = {}
if os.path.exists(path):
    with open(path, "rb") as f:
        approvals = plistlib.load(f)

now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None, microsecond=0)
never = datetime.datetime(2099, 1, 1)
entry = approvals.get(program, {})
entry.update({
    "kScreenCaptureAlertableUsageCount": max(1, entry.get("kScreenCaptureAlertableUsageCount", 0)),
    "kScreenCaptureApprovalLastAlerted": now,
    "kScreenCaptureApprovalLastUsed": now,
    "kScreenCapturePrivacyHintDate": never,
    "kScreenCapturePrivacyHintPolicy": 2592000,
})
approvals[program] = entry

os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
with open(path, "wb") as f:
    plistlib.dump(approvals, f, fmt=plistlib.FMT_BINARY)
print(f"==> agent-grant-tcc: {path}: no screen-capture alert before 2099 for {program}")
PY
