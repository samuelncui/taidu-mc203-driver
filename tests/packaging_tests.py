#!/usr/bin/env python3
"""Packaging contracts and real shell helpers with fake launchd/process commands."""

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
SERVICE_PATH = ROOT / "scripts/service.sh"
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
                SERVICE_HELPER=str(SERVICE_PATH),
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
        functions = '. "$SERVICE_HELPER"'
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

            job_file.write_text("pid = 4242\n")
            process_file.write_text("4242 S\n")
            final_check = self.run_shell(
                f'{functions}\nwait_for_job_stop org.mc203se.adapter 4242 1',
                temp,
                fake_commands=fake_commands,
                extra_env={**common_env, "MOCK_SLEEP_ACTION": "stop"},
            )
            self.assertEqual(final_check.returncode, 0, final_check.stderr)

    def test_actual_process_stopped_helper_distinguishes_absent_and_live_pid(self):
        functions = '. "$SERVICE_HELPER"'
        result = self.run_shell(
            f'{functions}\nprocess_stopped 99999999 || exit 1; '
            'process_stopped "$$" && exit 1; exit 0',
            Path("/"),
        )
        self.assertEqual(result.returncode, 0, result.stderr)

    def run_stop_sequence(self, *, adapter_pid="4242", daemon_pid="5050", action="ordered", fail_bootout=""):
        """Run the actual uninstall stop block; all launchctl/ps/sleep are fakes."""
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            for label, pid in (("org.mc203se.adapter", adapter_pid), ("org.mc203se.karabiner-daemon", daemon_pid)):
                if pid is not None:
                    (directory / f"{label}.job").write_text(f"pid = {pid}\n" if pid else "state = waiting\n")
            processes = ["777 S"]
            for pid in (adapter_pid, daemon_pid):
                if pid and pid.isdigit() and int(pid) > 0:
                    processes.append(f"{pid} S")
            (directory / "processes").write_text("\n".join(processes) + "\n")
            (directory / "ticks").write_text("0\n")
            trace_path = directory / "trace"
            trace_path.write_text("")
            commands = {
                "launchctl": (
                    "#!/bin/sh\n"
                    "label=${2#system/}\n"
                    "job=\"$MOCK_SERVICE_DIR/$label.job\"\n"
                    "case \"$1\" in\n"
                    " print) [ -f \"$job\" ] || exit 1; cat \"$job\" ;;\n"
                    " bootout)\n"
                    "   printf 'bootout %s\\n' \"$label\" >> \"$MOCK_SERVICE_DIR/trace\"\n"
                    "   [ \"$label\" != \"$MOCK_FAIL_BOOTOUT\" ] || exit 1\n"
                    "   rm -f \"$job\" ;;\n"
                    " *) exit 2 ;;\n"
                    "esac\n"
                ),
                "ps": "#!/bin/sh\ncat \"$MOCK_SERVICE_DIR/processes\"\n",
                "sleep": (
                    "#!/bin/sh\n"
                    "printf 'wait\\n' >> \"$MOCK_SERVICE_DIR/trace\"\n"
                    "tick=$(cat \"$MOCK_SERVICE_DIR/ticks\")\n"
                    "tick=$((tick + 1))\n"
                    "printf '%s\\n' \"$tick\" > \"$MOCK_SERVICE_DIR/ticks\"\n"
                    "case \"$MOCK_STOP_ACTION\" in\n"
                    " ordered)\n"
                    "   if [ \"$tick\" -eq 1 ]; then printf '5050 S\\n777 S\\n'; else printf '777 S\\n'; fi > \"$MOCK_SERVICE_DIR/processes\" ;;\n"
                    " adapter-only) printf '5050 S\\n777 S\\n' > \"$MOCK_SERVICE_DIR/processes\" ;;\n"
                    " stop-all) printf '777 S\\n' > \"$MOCK_SERVICE_DIR/processes\" ;;\n"
                    "esac\n"
                ),
            }
            # Preserve the real caller's error gates and ownership condition.
            stop_block = UNINSTALL[UNINSTALL.index("stop_job org.mc203se.adapter 20"):].split('rm -f "$adapter_job"', 1)[0]
            body = (
                'set -eu\n. "$SERVICE_HELPER"\n'
                'fail() { echo "$*" >&2; exit 1; }\n'
                'state_daemon_owned=daemon_job_owned=yes\n'
                f"{stop_block}\n"
                'printf "files-removable\\n" >> "$MOCK_SERVICE_DIR/trace"\n'
            )
            result = self.run_shell(
                body, directory, fake_commands=commands,
                extra_env={"MOCK_SERVICE_DIR": str(directory), "MOCK_STOP_ACTION": action,
                           "MOCK_FAIL_BOOTOUT": fail_bootout},
            )
            return result, trace_path.read_text().splitlines()

    def test_uninstall_waits_for_adapter_cleanup_before_daemon_then_file_removal(self):
        result, trace = self.run_stop_sequence()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(trace, ["bootout org.mc203se.adapter", "wait",
                                 "bootout org.mc203se.karabiner-daemon", "wait", "files-removable"])

    def test_adapter_timeout_preserves_daemon_and_files(self):
        result, trace = self.run_stop_sequence(action="keep")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("bootout org.mc203se.karabiner-daemon", trace)
        self.assertNotIn("files-removable", trace)
        self.assertIn("inspect launchd and process state before retrying", result.stderr)

    def test_daemon_timeout_preserves_files_after_adapter_has_stopped(self):
        result, trace = self.run_stop_sequence(action="adapter-only")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("bootout org.mc203se.karabiner-daemon", trace)
        self.assertNotIn("files-removable", trace)
        self.assertIn("Owned daemon stop failed", result.stderr)

    def test_loaded_jobs_without_pid_are_booted_out_without_process_wait(self):
        result, trace = self.run_stop_sequence(adapter_pid="", daemon_pid="")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(trace, ["bootout org.mc203se.adapter", "bootout org.mc203se.karabiner-daemon", "files-removable"])

    def test_already_unloaded_jobs_need_no_bootout(self):
        result, trace = self.run_stop_sequence(adapter_pid=None, daemon_pid=None)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(trace, ["files-removable"])

    def test_invalid_pid_and_failed_bootout_preserve_daemon_and_files(self):
        for pid, fail_bootout in (("invalid", ""), ("0", ""), ("4242", "org.mc203se.adapter")):
            with self.subTest(pid=pid, fail_bootout=fail_bootout):
                result, trace = self.run_stop_sequence(adapter_pid=pid, fail_bootout=fail_bootout)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("bootout org.mc203se.karabiner-daemon", trace)
                self.assertNotIn("files-removable", trace)

    def test_install_and_uninstall_share_the_stop_barrier_before_mutating_files(self):
        for content in (INSTALL, UNINSTALL):
            self.assertIn('. "$project_dir/scripts/service.sh"', content)
            self.assertIn("stop_job org.mc203se.adapter 20 || fail", content)
        install_stop = INSTALL.index("stop_job org.mc203se.adapter 20")
        self.assertLess(install_stop, INSTALL.index('write_state "$daemon_owned"', install_stop))
        self.assertLess(install_stop, INSTALL.index('install -o root -g wheel -m 0755'))
        self.assertLess(UNINSTALL.index("stop_job org.mc203se.adapter 20"),
                        UNINSTALL.index("stop_job org.mc203se.karabiner-daemon 20"))
        self.assertLess(UNINSTALL.index("stop_job org.mc203se.karabiner-daemon 20"),
                        UNINSTALL.index('rm -f "$adapter_job"'))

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
        self.assertIn('if [ "$state_daemon_owned" = daemon_job_owned=yes ]; then\n    stop_job', UNINSTALL)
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
