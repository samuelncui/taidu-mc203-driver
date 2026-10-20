#!/usr/bin/env python3
"""Static packaging contracts; tests use temporary fixtures and never call launchd."""

import os
import plistlib
import re
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
INSTALL_PATH = ROOT / "scripts/install.sh"
UNINSTALL_PATH = ROOT / "scripts/uninstall.sh"
STATUS_PATH = ROOT / "scripts/status.sh"
INSTALL = INSTALL_PATH.read_text()
UNINSTALL = UNINSTALL_PATH.read_text()
STATUS = STATUS_PATH.read_text()


def read_plist(name):
    with (ROOT / "scripts/launchd" / name).open("rb") as stream:
        return plistlib.load(stream)


def extract_functions(path, names):
    source = path.read_text()
    functions = []
    for name in names:
        match = re.search(rf"(?ms)^{re.escape(name)}\(\) \{{\n.*?^\}}", source)
        if match is None:
            raise AssertionError(f"Could not find shell function {name} in {path}")
        functions.append(match.group(0))
    return "\n".join(functions)


class PackagingContracts(unittest.TestCase):
    def run_shell(self, body, target, *, mock_uid="0", mock_mode="755", fake_commands=None, extra_env=None):
        with tempfile.TemporaryDirectory() as temporary:
            temp = Path(temporary)
            fake_bin = temp / "bin"
            fake_bin.mkdir()
            stat = fake_bin / "stat"
            stat.write_text(
                "#!/bin/sh\n"
                "case \"$2\" in\n"
                "  %u) printf '%s\\n' \"$MOCK_UID\" ;;\n"
                "  %Lp) printf '%s\\n' \"$MOCK_MODE\" ;;\n"
                "  *) exit 2 ;;\n"
                "esac\n"
            )
            stat.chmod(0o755)
            for name, contents in (fake_commands or {}).items():
                command = fake_bin / name
                command.write_text(contents)
                command.chmod(0o755)
            env = os.environ.copy()
            env.update(
                PATH=f"{fake_bin}:/usr/bin:/bin",
                MOCK_UID=mock_uid,
                MOCK_MODE=mock_mode,
                TARGET=str(target),
            )
            env.update(extra_env or {})
            return subprocess.run(
                ["/bin/sh", "-c", body],
                env=env,
                text=True,
                capture_output=True,
                check=False,
            )

    def test_actual_path_helpers_accept_private_readable_receipt_and_reject_unsafe_paths(self):
        helpers = extract_functions(INSTALL_PATH, ["fail", "path_exists", "root_directory", "root_file"])
        with tempfile.TemporaryDirectory() as temporary:
            base = Path(temporary)
            plain_dir = base / "safe-dir"
            plain_dir.mkdir()
            receipt = base / "install-state"
            receipt.write_text("format=1\ndaemon_job_owned=no\n")
            receipt.chmod(0o644)

            self.assertEqual(self.run_shell(f"{helpers}\nroot_directory \"$TARGET\"", plain_dir).returncode, 0)
            self.assertEqual(self.run_shell(f"{helpers}\nroot_file \"$TARGET\"", receipt).returncode, 0)
            self.assertNotEqual(
                self.run_shell(f"{helpers}\nroot_directory \"$TARGET\"", plain_dir, mock_mode="775").returncode,
                0,
            )
            self.assertNotEqual(
                self.run_shell(f"{helpers}\nroot_file \"$TARGET\"", receipt, mock_uid="501").returncode,
                0,
            )

            link = base / "directory-link"
            link.symlink_to(plain_dir, target_is_directory=True)
            dangling = base / "dangling-link"
            dangling.symlink_to(base / "missing-target")
            for unsafe in (link, dangling):
                self.assertNotEqual(
                    self.run_shell(f"{helpers}\nroot_directory \"$TARGET\"", unsafe).returncode,
                    0,
                )

    def test_actual_receipt_reader_accepts_nonsecret_daemon_ownership_values(self):
        functions = extract_functions(INSTALL_PATH, ["fail", "path_exists", "root_file", "read_state"])
        with tempfile.TemporaryDirectory() as temporary:
            receipt = Path(temporary) / "install-state"
            receipt.write_text("format=1\ndaemon_job_owned=yes\n")
            receipt.chmod(0o644)
            result = self.run_shell(
                f"{functions}\nstate_file=\"$TARGET\"; read_state; printf '%s' \"$state_daemon_owned\"",
                receipt,
                mock_mode="644",
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, "daemon_job_owned=yes")

            receipt.write_text("format=1\ndaemon_job_owned=maybe\n")
            result = self.run_shell(
                f"{functions}\nstate_file=\"$TARGET\"; read_state",
                receipt,
                mock_mode="644",
            )
            self.assertNotEqual(result.returncode, 0)

    def test_update_waits_for_job_and_previous_pid_to_exit(self):
        functions = extract_functions(
            INSTALL_PATH, ["job_pid", "process_stopped", "wait_for_job_stop"]
        )
        with tempfile.TemporaryDirectory() as temporary:
            temp = Path(temporary)
            job_file = temp / "job"
            process_file = temp / "process-state"
            job_file.write_text("pid = 4242\n")
            process_file.write_text("4242 S\n")
            fake_commands = {
                "launchctl": (
                    "#!/bin/sh\n"
                    "[ -f \"$MOCK_JOB_FILE\" ] || exit 1\n"
                    "cat \"$MOCK_JOB_FILE\"\n"
                ),
                "ps": (
                    "#!/bin/sh\n"
                    "[ -f \"$MOCK_PROCESS_FILE\" ] || exit 1\n"
                    "cat \"$MOCK_PROCESS_FILE\"\n"
                ),
                "sleep": (
                    "#!/bin/sh\n"
                    "case \"$MOCK_SLEEP_ACTION\" in\n"
                    "  stop) rm -f \"$MOCK_JOB_FILE\"; printf '777 S\\n' > \"$MOCK_PROCESS_FILE\" ;;\n"
                    "  zombie) rm -f \"$MOCK_JOB_FILE\"; printf '4242 Z\\n' > \"$MOCK_PROCESS_FILE\" ;;\n"
                    "esac\n"
                ),
            }
            common_env = {
                "MOCK_JOB_FILE": str(job_file),
                "MOCK_PROCESS_FILE": str(process_file),
            }

            successful = self.run_shell(
                f'{functions}\npid=$(job_pid org.mc203se.adapter); '
                '[ "$pid" = 4242 ] && wait_for_job_stop org.mc203se.adapter "$pid" 3',
                temp,
                fake_commands=fake_commands,
                extra_env={**common_env, "MOCK_SLEEP_ACTION": "stop"},
            )
            self.assertEqual(successful.returncode, 0, successful.stderr)

            job_file.write_text("pid = 4242\n")
            process_file.write_text("4242 S\n")
            timed_out = self.run_shell(
                f'{functions}\nwait_for_job_stop org.mc203se.adapter 4242 2',
                temp,
                fake_commands=fake_commands,
                extra_env={**common_env, "MOCK_SLEEP_ACTION": "keep"},
            )
            self.assertNotEqual(timed_out.returncode, 0)

            job_file.write_text("pid = 4242\n")
            process_file.write_text("4242 S\n")
            zombie = self.run_shell(
                f'{functions}\nwait_for_job_stop org.mc203se.adapter 4242 3',
                temp,
                fake_commands=fake_commands,
                extra_env={**common_env, "MOCK_SLEEP_ACTION": "zombie"},
            )
            self.assertEqual(zombie.returncode, 0, zombie.stderr)

    def test_actual_process_stopped_helper_distinguishes_absent_and_live_pid(self):
        functions = extract_functions(INSTALL_PATH, ["process_stopped"])
        result = self.run_shell(
            f'{functions}\nprocess_stopped 99999999 || exit 1; '
            'process_stopped "$$" && exit 1; exit 0',
            Path("/"),
        )
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_adapter_job_is_limited_to_product_binary_and_unified_logging(self):
        job = read_plist("org.mc203se.adapter.plist")
        self.assertEqual(job["Label"], "org.mc203se.adapter")
        self.assertEqual(
            job["ProgramArguments"],
            ["/Library/Application Support/MC203SE/mc203se-receiver", "--run"],
        )
        self.assertNotIn("Program", job)
        self.assertNotIn("StandardOutPath", job)
        self.assertNotIn("StandardErrorPath", job)
        self.assertEqual(job["ProcessType"], "Interactive")

    def test_daemon_job_invokes_only_official_daemon_without_arguments(self):
        job = read_plist("org.mc203se.karabiner-daemon.plist")
        self.assertEqual(job["Label"], "org.mc203se.karabiner-daemon")
        self.assertEqual(
            job["ProgramArguments"],
            [
                "/Library/Application Support/org.pqrs/Karabiner-DriverKit-VirtualHIDDevice/"
                "Applications/Karabiner-VirtualHIDDevice-Daemon.app/Contents/MacOS/"
                "Karabiner-VirtualHIDDevice-Daemon"
            ],
        )
        self.assertNotIn("Program", job)
        self.assertTrue(job["KeepAlive"])
        self.assertEqual(job["ProcessType"], "Interactive")

    def test_uninstall_gates_daemon_removal_on_recorded_ownership(self):
        self.assertIn("daemon_job_owned=yes", UNINSTALL)
        self.assertIn('if [ "$state_daemon_owned" = daemon_job_owned=yes ] && job_loaded', UNINSTALL)
        self.assertIn('if [ "$state_daemon_owned" = daemon_job_owned=yes ]; then rm -f "$daemon_job"; fi', UNINSTALL)
        self.assertNotIn("rm -rf", UNINSTALL)
        self.assertNotIn("killall", UNINSTALL)
        self.assertNotIn("Karabiner-DriverKit-VirtualHIDDevice/scripts/uninstall", UNINSTALL)
        self.assertNotIn("org.pqrs/tmp", UNINSTALL)

    def test_unified_log_query_replaces_rotated_file_logging(self):
        self.assertIn(
            'subsystem == "org.mc203se.adapter" && process == "mc203se-receiver"',
            STATUS,
        )
        self.assertIn('echo "$label:"', STATUS)
        for content in (INSTALL, UNINSTALL, STATUS):
            self.assertNotIn("newsyslog", content)
            self.assertNotIn("/var/log/mc203se-adapter", content)
        self.assertIn("ProgramArguments:2", INSTALL)
        self.assertIn("ProgramArguments:2", UNINSTALL)
        self.assertIn("Unexpected launchd Program override", INSTALL)
        self.assertIn("Unexpected launchd Program override", UNINSTALL)


if __name__ == "__main__":
    unittest.main()
