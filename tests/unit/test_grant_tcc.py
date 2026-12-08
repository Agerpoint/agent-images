"""agent-grant-tcc against real sqlite3 databases shaped like macOS's TCC.db, with
fake macOS commands (sw_vers, sudo, codesign, csreq). What it can't check is what
tccd does with the rows; that is the session test (tests/sessions/screen-recording.md)."""

import plistlib
import sqlite3
import subprocess
import tempfile
import unittest
from pathlib import Path

from support import REPO, base_env, write_executable

GRANT = REPO / "images/macos/files/agent-grant-tcc.sh"
# macOS 26's access table; macOS 27 may differ, which is why the script reads it.
ACCESS_SCHEMA = """
CREATE TABLE access (
    service TEXT NOT NULL, client TEXT NOT NULL, client_type INTEGER NOT NULL,
    auth_value INTEGER NOT NULL, auth_reason INTEGER NOT NULL, auth_version INTEGER NOT NULL,
    csreq BLOB, policy_id INTEGER, indirect_object_identifier_type INTEGER,
    indirect_object_identifier TEXT NOT NULL DEFAULT 'UNUSED', indirect_object_code_identity BLOB,
    flags INTEGER, last_modified INTEGER NOT NULL DEFAULT (CAST(strftime('%s','now') AS INTEGER)),
    PRIMARY KEY (service, client, client_type, indirect_object_identifier))
"""
SERVICES = 5
AUTOMATION_TARGETS = 8
REQUIREMENT = 'identifier "com.example.tool" and anchor apple'


class GrantTccTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.home = self.tmp / "home"
        self.fake_bin = self.tmp / "bin"
        self.user_db = self.home / "Library/Application Support/com.apple.TCC/TCC.db"
        self.system_db = self.tmp / "system/TCC.db"
        for db in (self.user_db, self.system_db):
            self.make_db(db)
        self.program = write_executable(self.tmp / "tool", "true\n")
        write_executable(self.fake_bin / "sw_vers", 'echo "26.0"\n')
        write_executable(self.fake_bin / "sudo", 'exec "$@"\n')
        # codesign prints the requirement on stderr, as the real one does; an
        # unsigned binary has none.
        write_executable(
            self.fake_bin / "codesign",
            '[[ "$1 $2" == "-d -r-" ]] || { echo "codesign: bad args: $*" >&2; exit 2; }\n'
            'echo "Executable=$3" >&2\n'
            '[[ -z "${FAKE_UNSIGNED:-}" ]] && echo "designated => $FAKE_REQUIREMENT" >&2\n'
            "exit 0\n",
        )
        # csreq -r- -b FILE: the requirement text on stdin, which must not carry
        # the "designated =>" prefix, compiled (here: copied) to FILE.
        write_executable(
            self.fake_bin / "csreq",
            '[[ "$1 $2" == "-r- -b" && $# -eq 3 ]] || { echo "csreq: bad args: $*" >&2; exit 2; }\n'
            'read -r requirement\n'
            '[[ "$requirement" != designated* ]] || { echo "csreq: syntax error" >&2; exit 1; }\n'
            'printf "%s" "$requirement" >"$3"\n',
        )

    def tearDown(self):
        subprocess.run(["rm", "-rf", str(self.tmp)], check=True)

    def make_db(self, path: Path, schema: str = ACCESS_SCHEMA):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.unlink(missing_ok=True)
        with sqlite3.connect(path) as db:
            db.execute(schema)

    def grant(self, *args, **env):
        settings = {
            "AGENT_TCC_SYSTEM_DB": str(self.system_db),
            "FAKE_REQUIREMENT": REQUIREMENT,
            **env,
        }
        return subprocess.run(
            ["bash", str(GRANT), *args],
            env=base_env(self.home, self.fake_bin, **settings),
            stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60,
        )

    def rows(self, db: Path, client: str) -> list:
        with sqlite3.connect(db) as conn:
            return conn.execute(
                "SELECT service, client_type, auth_value, indirect_object_identifier, csreq "
                "FROM access WHERE client = ? ORDER BY service, indirect_object_identifier",
                (client,),
            ).fetchall()

    def test_a_program_gets_every_service_and_target_in_both_databases(self):
        result = self.grant(str(self.program))
        self.assertEqual(result.returncode, 0, result.stderr)
        for db in (self.user_db, self.system_db):
            rows = self.rows(db, str(self.program))
            self.assertEqual(len(rows), SERVICES + AUTOMATION_TARGETS, db)
            self.assertTrue(all(row[1:3] == (1, 2) for row in rows), "path clients, allowed")
            self.assertEqual({row[4] for row in rows}, {REQUIREMENT.encode()}, "csreq from the binary")
            services = {row[0] for row in rows}
            self.assertIn("kTCCServiceScreenCapture", services)
            self.assertIn("kTCCServiceMicrophone", services)
            targets = {row[3] for row in rows if row[0] == "kTCCServiceAppleEvents"}
            self.assertIn("com.apple.dt.Devices", targets)
            self.assertIn("com.apple.iphonesimulator", targets)

    def test_running_it_again_replaces_rather_than_adds(self):
        for _ in range(2):
            self.assertEqual(self.grant(str(self.program)).returncode, 0)
        self.assertEqual(len(self.rows(self.user_db, str(self.program))), SERVICES + AUTOMATION_TARGETS)

    def test_a_new_release_path_gets_its_own_rows(self):
        other = write_executable(self.tmp / "tool-2", "true\n")
        self.assertEqual(self.grant(str(self.program)).returncode, 0)
        self.assertEqual(self.grant(str(other)).returncode, 0)
        self.assertEqual(len(self.rows(self.user_db, str(other))), SERVICES + AUTOMATION_TARGETS)
        self.assertEqual(len(self.rows(self.user_db, str(self.program))), SERVICES + AUTOMATION_TARGETS)

    def test_an_unsigned_program_is_granted_without_a_csreq(self):
        result = self.grant(str(self.program), FAKE_UNSIGNED="1")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("no designated requirement", result.stdout)
        rows = self.rows(self.user_db, str(self.program))
        self.assertEqual(len(rows), SERVICES + AUTOMATION_TARGETS)
        self.assertEqual({row[4] for row in rows}, {None})

    def test_a_table_without_a_csreq_column_is_still_granted(self):
        for db in (self.user_db, self.system_db):
            self.make_db(db, ACCESS_SCHEMA.replace("csreq BLOB,", ""))
        result = self.grant(str(self.program))
        self.assertEqual(result.returncode, 0, result.stderr)
        with sqlite3.connect(self.user_db) as db:
            count = db.execute("SELECT count(*) FROM access WHERE client = ?", (str(self.program),)).fetchone()[0]
        self.assertEqual(count, SERVICES + AUTOMATION_TARGETS)

    def test_a_missing_column_fails_the_build_naming_it(self):
        self.make_db(self.user_db, ACCESS_SCHEMA.replace("auth_version INTEGER NOT NULL,", ""))
        result = self.grant(str(self.program))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("no auth_version column", result.stderr)
        self.assertEqual(self.rows(self.system_db, str(self.program)), [], "no half-applied grant")

    def test_a_new_required_column_fails_the_build_naming_it(self):
        self.make_db(self.user_db, ACCESS_SCHEMA.replace("flags INTEGER,", "flags INTEGER, quota INTEGER NOT NULL,"))
        result = self.grant(str(self.program))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("now requires quota", result.stderr)

    def test_a_bundle_client_gets_only_the_named_services(self):
        result = self.grant("--bundle", "com.example.Trampoline", "kTCCServiceMicrophone")
        self.assertEqual(result.returncode, 0, result.stderr)
        for db in (self.user_db, self.system_db):
            self.assertEqual(
                self.rows(db, "com.example.Trampoline"),
                [("kTCCServiceMicrophone", 0, 2, "UNUSED", None)],
            )
        self.assertFalse((self.home / "Library/Group Containers/group.com.apple.replayd").exists())

    def test_a_program_is_added_to_the_screen_capture_approvals(self):
        result = self.grant(str(self.program))
        self.assertEqual(result.returncode, 0, result.stderr)
        approvals = plistlib.loads(
            (self.home / "Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist").read_bytes()
        )
        entry = approvals[str(self.program)]
        self.assertEqual(entry["kScreenCapturePrivacyHintDate"].year, 2099)

    def test_bad_arguments_are_refused(self):
        for args in ((), ("--bundle", "com.example.App"), ("--nope",), (str(self.tmp / "missing"),)):
            with self.subTest(args=args):
                result = self.grant(*args)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("agent-grant-tcc:", result.stderr)

    def test_a_grant_that_did_not_take_fails(self):
        """A trigger that drops the rows stands in for tccd or SIP undoing a write."""
        with sqlite3.connect(self.user_db) as db:
            db.execute("CREATE TRIGGER drop_rows AFTER INSERT ON access BEGIN DELETE FROM access; END")
        result = self.grant(str(self.program))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("expected", result.stderr)


if __name__ == "__main__":
    unittest.main()
