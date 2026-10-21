#!/usr/bin/env python3
"""CLI-only checks. Never start an agent, request TCC or apply valid settings."""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
BINARY = ROOT / "build" / "mc203se"
MAX_BYTES = 128 * 1024


class SessionCLI(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="mc203se-cli-")
        self.directory = Path(self.temporary.name)
        self.source = b"version: 1\nbindings: []\n"
        self.valid = self.directory / "valid.yaml"
        self.valid.write_bytes(self.source)

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def run_cli(self, *arguments: str, expected: int | None = None) -> subprocess.CompletedProcess[str]:
        # Do not expand this allowlist to commands that can mutate system/user
        # state. Invalid apply files are tested only after their local rejection.
        self.assertNotIn("--agent", arguments)
        self.assertNotIn("permissions", arguments)
        result = subprocess.run([str(BINARY), *map(str, arguments)],
                                capture_output=True, text=True, timeout=5,
                                cwd=ROOT, check=False)
        if expected is not None:
            self.assertEqual(result.returncode, expected, (arguments, result.stdout, result.stderr))
        self.assertEqual(result.stderr, "", (arguments, result.stderr))
        return result

    def rejected(self, path: Path, text: str = "") -> dict:
        result = self.run_cli("config", "validate", path, "--json", expected=2)
        value = json.loads(result.stdout)
        self.assertFalse(value["ok"])
        self.assertIsInstance(value["error"], str)
        if text:
            self.assertIn(text, value["error"])
        return value

    def test_valid_json_and_pretty(self) -> None:
        compact = self.run_cli("config", "validate", self.valid, "--json", expected=0)
        value = json.loads(compact.stdout)
        self.assertTrue(value["ok"])
        self.assertEqual(value["schema_version"], 1)
        self.assertEqual(value["bindings"], 0)
        self.assertFalse(value["runtime_checked"])
        self.assertEqual(value["revision"], hashlib.sha256(self.source).hexdigest())
        self.assertEqual(len(compact.stdout.splitlines()), 1)
        pretty = self.run_cli("config", "validate", self.valid, expected=0)
        self.assertEqual(json.loads(pretty.stdout), value)

    def test_every_repository_example_validates(self) -> None:
        files = [ROOT / "config" / "default.yaml", *sorted((ROOT / "config" / "examples").glob("*.yaml"))]
        self.assertGreater(len(files), 1)
        for path in files:
            with self.subTest(path=path.name):
                value = json.loads(self.run_cli("config", "validate", path, "--json", expected=0).stdout)
                self.assertTrue(value["ok"])
                self.assertFalse(value["runtime_checked"])

    def test_exact_file_bound(self) -> None:
        exact = self.directory / "exact.yaml"
        prefix = self.source + b"#"
        exact.write_bytes(prefix + b"x" * (MAX_BYTES - len(prefix)))
        value = json.loads(self.run_cli("config", "validate", exact, "--json", expected=0).stdout)
        self.assertTrue(value["ok"])
        oversized = self.directory / "oversized.yaml"
        oversized.write_bytes(exact.read_bytes() + b"x")
        self.rejected(oversized, "128 KiB")

    def test_regular_files_only_and_no_symlink(self) -> None:
        link = self.directory / "link.yaml"
        link.symlink_to(self.valid)
        self.rejected(link, "Cannot read")
        self.rejected(self.directory, "regular file")
        self.rejected(self.directory / "missing.yaml", "Cannot read")
        fifo = self.directory / "config.fifo"
        os.mkfifo(fifo, 0o600)
        # No writer: opening this must not block before the regular-file check.
        self.rejected(fifo, "regular file")

    def test_yaml_errors_remain_local(self) -> None:
        invalid = self.directory / "invalid.yaml"
        invalid.write_text("version: 1\nscroll: {pixels_per_step: 999}\n", encoding="utf-8")
        self.rejected(invalid, "pixels_per_step")
        duplicate = self.directory / "duplicate.yaml"
        duplicate.write_text("version: 1\nversion: 1\n", encoding="utf-8")
        self.rejected(duplicate, "duplicate")
        unknown = self.directory / "unknown.yaml"
        unknown.write_text("version: 1\nunknown: true\n", encoding="utf-8")
        self.rejected(unknown, "unknown")
        malformed = self.directory / "malformed.yaml"
        malformed.write_text("version: [\n", encoding="utf-8")
        self.rejected(malformed)
        # Parsing fails before query(), so this cannot modify an existing agent.
        result = self.run_cli("config", "apply", invalid, "--json", expected=2)
        self.assertIn("pixels_per_step", json.loads(result.stdout)["error"])

    def test_directional_drag_conflicts_remain_local(self) -> None:
        continuous = "  - {button: middle, trigger: drag, action: mission_control_spaces}\n"
        directional = "  - {button: middle, trigger: drag, direction: up, action: mission_control}\n"
        for index, rules in enumerate((continuous + directional, directional + continuous)):
            with self.subTest(order=index):
                conflict = self.directory / f"drag-conflict-{index}.yaml"
                conflict.write_text("version: 1\nbindings:\n" + rules, encoding="utf-8")
                value = self.rejected(conflict, "continuous drag conflicts with directional drag")
                self.assertIn("line 4 $.bindings[1]", value["error"])
                self.assertIn("$.bindings[0] (line 3)", value["error"])
                self.assertIn("choose continuous", value["error"])
                # This exact parser error is returned before querying the service.
                applied = json.loads(self.run_cli("config", "apply", conflict, "--json", expected=2).stdout)
                self.assertFalse(applied["ok"])
                self.assertEqual(applied["error"], value["error"])

    def test_directional_drag_validates_without_runtime(self) -> None:
        directional = self.directory / "directional.yaml"
        directional.write_text("version: 1\nbindings:\n" + "".join(
            f"  - {{button: middle, trigger: drag, direction: {direction}, action: {action}}}\n"
            for direction, action in (("up", "mission_control"), ("down", "show_desktop"),
                                      ("left", "space_left"), ("right", "space_right"))), encoding="utf-8")
        value = json.loads(self.run_cli("config", "validate", directional, "--json", expected=0).stdout)
        self.assertTrue(value["ok"])
        self.assertEqual(value["bindings"], 4)
        self.assertFalse(value["runtime_checked"])

    def test_status_is_read_only_and_always_json(self) -> None:
        result = self.run_cli("status", "--json")
        value = json.loads(result.stdout)
        self.assertIn(result.returncode, (0, 2))
        self.assertEqual(bool(value["ok"]), result.returncode == 0)
        if result.returncode == 0:
            self.assertTrue(value["agent_running"])
        else:
            self.assertIsInstance(value["error"], str)

    def test_capabilities_reports_the_session_actor(self) -> None:
        result = self.run_cli("capabilities", "--json")
        value = json.loads(result.stdout)
        self.assertIn(result.returncode, (0, 2))
        self.assertEqual(bool(value["ok"]), result.returncode == 0)
        if result.returncode == 0:
            self.assertFalse(value["runtime_behavior_verified"])
            self.assertEqual(len(value["actions"]), 22)
        else:
            self.assertIn("session agent", value["error"].lower())

    def test_usage_and_malformed_arguments(self) -> None:
        for args in ((), ("--help",)):
            with self.subTest(args=args):
                self.assertIn("Usage:", self.run_cli(*args, expected=0).stdout)
        malformed = [
            ("unknown",), ("config",), ("config", "validate"),
            ("config", "apply"), ("status", "extra"),
            ("--json", "status"),
            ("config", "validate", str(self.valid), "extra", "--json"),
        ]
        for args in malformed:
            with self.subTest(args=args):
                self.run_cli(*args, expected=2)


if __name__ == "__main__":
    if not BINARY.is_file():
        raise SystemExit("Build build/mc203se before running the CLI tests")
    unittest.main()
