"""Offline regression checks for the compatibility harness and Away profile checks."""
import datetime
import hashlib
from pathlib import Path
import runpy
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "compatibility"))
import probe
import rebase
from mock import responses

SIGNING = runpy.run_path(str(ROOT / "scripts" / "prepare-away-signing.py"))


class CaptureTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.home = self.root / "home"
        self.home.mkdir()
        output = patch.object(probe, "OUT", self.root)
        self.checks = {"active": {}, "finished": {}}
        checks = patch.object(probe, "CHECKS", self.checks)
        output.start()
        checks.start()
        self.addCleanup(output.stop)
        self.addCleanup(checks.stop)

    def test_opencode_selects_populated_schema_and_ignores_children(self):
        source = self.home / ".local/share/opencode/opencode.db"
        source.parent.mkdir(parents=True)
        with sqlite3.connect(source) as db:
            db.execute("CREATE TABLE session(id, parent_id)")
            db.execute("INSERT INTO session VALUES ('old', NULL)")
            db.execute("CREATE TABLE session_v2(id, parent_id)")
        probe.capture("opencode", self.home, "active")
        self.assertEqual(self.checks["active"]["opencode"]["id"], "old")
        with sqlite3.connect(source) as db:
            db.execute("INSERT INTO session_v2 VALUES ('new', NULL), ('child', 'new')")
        with self.assertRaisesRegex(RuntimeError, "Session ID changed"):
            probe.finish_session("opencode", self.home)
        self.assertEqual(self.checks["finished"]["opencode"]["id"], "new")

    def test_only_the_codex_copy_is_relocated(self):
        source = self.home / ".codex"
        sessions = source / "sessions"
        sessions.mkdir(parents=True)
        (sessions / "fixture.jsonl").write_text("{}")
        original = "/tmp/codex/.codex/sessions/fixture.jsonl"
        with sqlite3.connect(source / "state_5.sqlite") as db:
            db.execute("CREATE TABLE threads(id, archived, rollout_path)")
            db.execute("INSERT INTO threads VALUES ('probe', 0, ?)", (original,))
        probe.capture("codex", self.home, "active")
        probe.write(self.root / "checks.json", self.checks)
        rebase.relocate(self.root)
        copied = self.root / "active/codex"
        self.assertEqual(self.rollout(copied), str(copied / "sessions/fixture.jsonl"))
        self.assertEqual(self.rollout(source), original)

    def rollout(self, root):
        with sqlite3.connect(root / "state_5.sqlite") as db:
            return db.execute("SELECT rollout_path FROM threads").fetchone()[0]

    def test_grok_copies_only_fixture_files(self):
        session = self.home / ".grok/sessions/project/fixture"
        session.mkdir(parents=True)
        for file in ("events.jsonl", "summary.json", "other.log"):
            (session / file).write_text("{}")
        probe.capture("grok", self.home, "active")
        dest = self.root / "active/grok/sessions/project/fixture"
        self.assertEqual(sorted(p.name for p in dest.iterdir()), ["events.jsonl", "summary.json"])
        self.assertEqual(self.checks["active"]["grok"]["id"], "fixture")

    def test_pi_rejects_ambiguous_sessions(self):
        root = self.home / ".pi/agent/sessions"
        root.mkdir(parents=True)
        for file in ("a.jsonl", "b.jsonl"):
            (root / file).write_text('{"id":"test"}')
        with self.assertRaisesRegex(ValueError, "Expected one"):
            probe.capture("pi", self.home, "active")

    def test_turn_failure_releases_the_mock_and_reaps_the_process(self):
        server = Mock()
        process = Mock(pid=123)
        process.poll.return_value = None
        with patch.object(probe.subprocess, "Popen", return_value=process), \
                patch.object(probe, "await_model", side_effect=RuntimeError("probe failed")), \
                patch.object(probe.os, "killpg") as kill:
            with self.assertRaisesRegex(RuntimeError, "probe failed"):
                probe.run_turn("pi", server, ["fake"], self.home, {"HOME": str(self.home)})
        server.release.set.assert_called_once()
        kill.assert_called_once_with(process.pid, probe.signal.SIGKILL)
        process.wait.assert_called_once_with()

    def test_response_stream_links_events_to_the_completed_item(self):
        events = list(responses("probe"))
        item = events[-1]["response"]["output"][0]
        self.assertEqual(item["status"], "completed")
        self.assertEqual(item["content"][0]["text"], "READY")
        self.assertEqual({e["item_id"] for e in events if "item_id" in e}, {item["id"]})


class SigningTests(unittest.TestCase):
    def setUp(self):
        self.fingerprint = hashlib.sha1(b"synthetic").hexdigest().upper()
        self.profile = {
            "Platform": ["OSX"], "ProvisionsAllDevices": True,
            "ExpirationDate": datetime.datetime.max,
            "TeamIdentifier": ["TEAM"], "DeveloperCertificates": [b"synthetic"],
            "ApplicationIdentifierPrefix": ["ABCD123456"],
            "Entitlements": {
                "com.apple.developer.team-identifier": "TEAM",
                "com.apple.application-identifier": "ABCD123456." + SIGNING["BUNDLE_ID"],
                "com.apple.developer.icloud-container-identifiers": [SIGNING["CONTAINER"]],
                "com.apple.developer.icloud-services": "*",
                "com.apple.developer.icloud-container-environment": ["Production"],
            },
        }

    def entitlements(self):
        return SIGNING["away_entitlements"](self.profile, self.fingerprint, "TEAM")

    def test_wildcard_services_are_narrowed_to_cloudkit(self):
        self.assertEqual(self.entitlements()["com.apple.developer.icloud-services"], ["CloudKit"])

    def test_rejects_debug_or_expired_profiles(self):
        self.profile["Entitlements"]["get-task-allow"] = True
        with self.assertRaisesRegex(SystemExit, "distribution profile"):
            self.entitlements()
        del self.profile["Entitlements"]["get-task-allow"]
        self.profile["ExpirationDate"] = datetime.datetime.min
        with self.assertRaisesRegex(SystemExit, "expired"):
            self.entitlements()

    def test_rejects_development_environment(self):
        self.profile["Entitlements"]["com.apple.developer.icloud-container-environment"] = "Development"
        with self.assertRaisesRegex(SystemExit, "production CloudKit"):
            self.entitlements()


if __name__ == "__main__":
    unittest.main()
