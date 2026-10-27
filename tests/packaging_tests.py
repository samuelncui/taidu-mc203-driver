#!/usr/bin/env python3
"""Packaging contracts and real shell helpers with fake launchd/process commands."""

import json
import os
import plistlib
import re
import shutil
import socket
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
INSTALL_PATH = ROOT / "scripts/install.sh"
UNINSTALL_PATH = ROOT / "scripts/uninstall.sh"
STATUS_PATH = ROOT / "scripts/status.sh"
SERVICE_PATH = ROOT / "scripts/service.sh"
SESSION_PATH = ROOT / "scripts/session.sh"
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

    def test_bundle_signing_retries_and_tracks_signing_configuration(self):
        # Use the real bundle recipe with a fixture executable and a failing
        # signing authority. No project binaries are built or signed here.
        with tempfile.TemporaryDirectory(prefix="mc203se-sign-retry-") as temporary:
            directory = Path(temporary)
            shutil.copyfile(ROOT / "Makefile", directory / "Makefile")
            (directory / "build").mkdir()
            (directory / "scripts/app").mkdir(parents=True)
            shutil.copyfile(ROOT / "scripts/sign-app.sh", directory / "scripts/sign-app.sh")
            binary = directory / "build/mc203se"
            binary.write_text("unsigned fixture\n")
            plist = directory / "scripts/app/Info.plist"
            shutil.copyfile(ROOT / "scripts/app/Info.plist", plist)
            for path in (binary, plist):
                os.utime(path, (1, 1))
            fake_bin = directory / "bin"
            fake_bin.mkdir()
            signer = fake_bin / "codesign"
            signer.write_text('''#!/usr/bin/env python3
import json, os, sys
if "--force" in sys.argv:
    with open(os.environ["SIGN_TRACE"], "a") as stream:
        stream.write(json.dumps({"target": os.environ["MACOSX_DEPLOYMENT_TARGET"], "arguments": sys.argv[1:]}) + "\\n")
    sys.exit(int(os.environ["SIGN_RESULT"]))
sys.exit(0)
''')
            signer.chmod(0o755)
            trace = directory / "sign-trace"
            env = {**os.environ, "PATH": f"{fake_bin}:{os.environ['PATH']}",
                   "SIGN_TRACE": str(trace), "MACOSX_DEPLOYMENT_TARGET": "99.0"}
            env.pop("MAKEFLAGS", None)
            env.pop("MFLAGS", None)
            target = "build/MC203SE.app/Contents/MacOS/mc203se"
            command = ["make", "-o", "build/mc203se", target]
            run = lambda result, *settings: subprocess.run(command + list(settings), cwd=directory,
                env={**env, "SIGN_RESULT": str(result)}, capture_output=True, text=True)
            failed = run(1)
            self.assertNotEqual(failed.returncode, 0)
            self.assertFalse((directory / target).exists(), failed.stdout + failed.stderr)
            retried = run(0)
            self.assertEqual(retried.returncode, 0, retried.stdout + retried.stderr)
            self.assertTrue((directory / target).exists())
            calls = lambda: [json.loads(line) for line in trace.read_text().splitlines()]
            self.assertEqual([call["target"] for call in calls()], ["13.0", "13.0"])
            self.assertEqual(run(0).returncode, 0)
            self.assertEqual(len(calls()), 3)  # Explicitly re-sign even without a compile.
            certificate = "A" * 40
            configured = run(0, "SIGNING_IDENTITY=" + certificate, "SIGNING_KEYCHAIN=/tmp/test keychain")
            self.assertEqual(configured.returncode, 0, configured.stdout + configured.stderr)
            arguments = calls()[-1]["arguments"]
            self.assertEqual(arguments[arguments.index("--sign") + 1], certificate)
            self.assertEqual(arguments[arguments.index("--keychain") + 1], "/tmp/test keychain")
            self.assertEqual(arguments[arguments.index("--requirements") + 1],
                '=designated => identifier "org.mc203se.input" and certificate leaf = H"' + certificate + '"')
            rejected = run(1, "SIGNING_IDENTITY=" + certificate)
            self.assertNotEqual(rejected.returncode, 0)
            self.assertFalse((directory / target).exists())
            self.assertEqual(calls()[-1]["arguments"][2], certificate)  # No ad-hoc fallback.
            before = len(calls())
            self.assertNotEqual(run(0, "SIGNING_IDENTITY=not-a-certificate").returncode, 0)
            self.assertEqual(len(calls()), before)  # Reject before invoking signing authority.

    def test_actual_path_helpers_accept_private_readable_receipt_and_reject_unsafe_paths(self):
        helpers = extract_functions(INSTALL_PATH, ["fail", "path_exists", "root_directory", "root_file"])
        with tempfile.TemporaryDirectory() as temporary:
            base = Path(temporary)
            plain_dir = base / "safe-dir"
            plain_dir.mkdir()
            receipt = base / "install-state"
            receipt.write_text("format=2\ndaemon_job_owned=no\nagent_bundle_owned=yes\n")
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

    def test_install_and_uninstall_accept_only_current_receipts(self):
        install_reader = extract_functions(INSTALL_PATH, ["read_state"]) + '\nread_state'
        uninstall_reader = UNINSTALL[UNINSTALL.index("state_lines="):UNINSTALL.index('for bundle in "$agent_app"')]
        helpers = extract_functions(INSTALL_PATH, ["fail", "path_exists", "root_file"])
        with tempfile.TemporaryDirectory() as temporary:
            receipt = Path(temporary) / "install-state"
            for reader in (install_reader, uninstall_reader):
                for ownership in ("yes", "no"):
                    with self.subTest(reader=reader, ownership=ownership):
                        receipt.write_text(f"format=2\ndaemon_job_owned={ownership}\nagent_bundle_owned=yes\n")
                        result = self.run_shell(
                            f'{helpers}\nstate_file="$TARGET"\n{reader}\nprintf "%s" "$state_daemon_owned"',
                            receipt, mock_mode="644",
                        )
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertEqual(result.stdout, f"daemon_job_owned={ownership}")
                for invalid in (
                    "format=1\ndaemon_job_owned=yes\n",
                    "format=2\ndaemon_job_owned=maybe\nagent_bundle_owned=yes\n",
                    "format=2\ndaemon_job_owned=no\nagent_bundle_owned=no\n",
                    "format=2\ndaemon_job_owned=no\n",
                    "format=2\ndaemon_job_owned=no\nagent_bundle_owned=yes\nextra=value\n",
                ):
                    with self.subTest(reader=reader, invalid=invalid):
                        receipt.write_text(invalid)
                        result = self.run_shell(
                            f'{helpers}\nstate_file="$TARGET"\n{reader}', receipt, mock_mode="644",
                        )
                        self.assertNotEqual(result.returncode, 0)

    def test_bundle_preflight_and_removal_enforce_exact_manifest_and_signature(self):
        functions = extract_functions(INSTALL_PATH, ["fail", "path_exists", "root_directory", "root_file", "agent_bundle_paths", "agent_bundle_check", "agent_bundle_remove"])
        with tempfile.TemporaryDirectory() as temporary:
            app = Path(temporary) / "MC203SE.app"
            (app / "Contents/MacOS").mkdir(parents=True)
            (app / "Contents/_CodeSignature").mkdir()
            executable = app / "Contents/MacOS/mc203se"
            executable.write_text("#!/bin/sh\nexit 0\n")
            executable.chmod(0o755)
            with (app / "Contents/Info.plist").open("wb") as stream:
                plistlib.dump({"CFBundleIdentifier": "org.mc203se.input", "CFBundleExecutable": "mc203se"}, stream)
            (app / "Contents/_CodeSignature/CodeResources").write_text("fixture")
            commands = {"codesign": '#!/bin/sh\n[ "$MOCK_SIGNATURE" = valid ]\n'}
            body = f'{functions}\nagent_bundle_check "$TARGET" root'
            self.assertEqual(self.run_shell(body, app, fake_commands=commands, extra_env={"MOCK_SIGNATURE": "valid"}).returncode, 0)
            self.assertNotEqual(self.run_shell(body, app, fake_commands=commands, extra_env={"MOCK_SIGNATURE": "invalid"}).returncode, 0)
            self.assertNotEqual(self.run_shell(body, app, fake_commands=commands, mock_uid="501", extra_env={"MOCK_SIGNATURE": "valid"}).returncode, 0)
            extra = app / "unowned-data"
            extra.write_text("preserve")
            remove = f'{functions}\nagent_bundle_remove "$TARGET"'
            self.assertNotEqual(self.run_shell(remove, app, fake_commands=commands, extra_env={"MOCK_SIGNATURE": "valid"}).returncode, 0)
            self.assertTrue(extra.exists() and executable.exists())
            extra.unlink()
            original = executable.read_text()
            executable.unlink()
            executable.symlink_to(app / "Contents/Info.plist")
            self.assertNotEqual(self.run_shell(body, app, fake_commands=commands, extra_env={"MOCK_SIGNATURE": "valid"}).returncode, 0)
            executable.unlink()
            executable.write_text(original)
            executable.chmod(0o755)
            result = self.run_shell(remove, app, fake_commands=commands, extra_env={"MOCK_SIGNATURE": "valid"})
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(app.exists())
            # An owned interrupted staging copy is removable without executing
            # or trusting a partial signature; unknown entries remain forbidden.
            (app / "Contents/MacOS").mkdir(parents=True)
            executable.write_text(original)
            executable.chmod(0o755)
            result = self.run_shell(remove, app, fake_commands=commands)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(app.exists())

    def test_running_or_loaded_session_blocks_root_bundle_changes(self):
        functions = extract_functions(INSTALL_PATH, ["fail", "agent_process_running", "agent_must_be_stopped"])
        commands = {
            "ps": '#!/bin/sh\nprintf "%s\\n" "$MOCK_PROCESSES"\n',
            "launchctl": '#!/bin/sh\n[ "$MOCK_LOADED" = yes ]\n',
        }
        body = f'{functions}\nagent_binary=/installed/MC203SE.app/Contents/MacOS/mc203se\nagent_must_be_stopped'
        for processes, loaded, expected in (("/installed/MC203SE.app/Contents/MacOS/mc203se --agent", "no", False),
                                            ("other process", "yes", False), ("other process", "no", True)):
            result = self.run_shell(body, "/", mock_uid="501", fake_commands=commands,
                                    extra_env={"MOCK_PROCESSES": processes, "MOCK_LOADED": loaded})
            self.assertEqual(result.returncode == 0, expected, result.stderr)

    def installer_fixture(self, directory):
        """Run the real installer against temporary files and fake OS authorities."""
        project = directory / "project"
        scripts = project / "scripts"
        (scripts / "launchd").mkdir(parents=True)
        prefix = directory / "installed"
        jobs = directory / "jobs"
        jobs.mkdir()
        daemon_app = directory / "daemon.app"
        (daemon_app / "Contents/MacOS").mkdir(parents=True)
        daemon = daemon_app / "Contents/MacOS/Karabiner-VirtualHIDDevice-Daemon"
        daemon.write_text("fixture daemon\n")
        daemon.chmod(0o755)
        with (daemon_app / "Contents/Info.plist").open("wb") as stream:
            plistlib.dump({"CFBundleVersion": "8.6.0"}, stream)
        daemon_socket = directory / "daemon.sock"
        service_socket = socket.socket(socket.AF_UNIX)
        service_socket.bind(str(daemon_socket))
        self.addCleanup(service_socket.close)
        users = directory / "Users"
        users.mkdir()
        for path in (INSTALL_PATH, UNINSTALL_PATH):
            source = path.read_text().replace("PATH=/usr/bin:/bin:/usr/sbin:/sbin", 'PATH="$TEST_PATH"')
            source = source.replace("/Library/Application Support/MC203SE", str(prefix))
            source = source.replace("/Library/LaunchDaemons", str(jobs))
            source = source.replace("/Library/Application Support/org.pqrs/Karabiner-DriverKit-VirtualHIDDevice/Applications/Karabiner-VirtualHIDDevice-Daemon.app", str(daemon_app))
            source = source.replace("/Library/Application Support/org.pqrs/tmp/rootonly/karabiner_virtual_hid_device_service.sock", str(daemon_socket))
            source = source.replace("/Users/*", f"{users}/*")
            (scripts / path.name).write_text(source)
        for name in ("service.sh", "signing-policy.sh"):
            shutil.copyfile(ROOT / "scripts" / name, scripts / name)
        for name, executable, arguments in (("org.mc203se.adapter", prefix / "mc203se-receiver", ["--run"]),
                                             ("org.mc203se.karabiner-daemon", daemon, [])):
            with (scripts / "launchd" / f"{name}.plist").open("wb") as stream:
                plistlib.dump({"Label": name, "ProgramArguments": [str(executable), *arguments]}, stream)
        app = project / "build/MC203SE.app"
        (app / "Contents/MacOS").mkdir(parents=True)
        (app / "Contents/_CodeSignature").mkdir()
        (app / "Contents/MacOS/mc203se").write_text("candidate app\n")
        (app / "Contents/MacOS/mc203se").chmod(0o755)
        shutil.copyfile(ROOT / "scripts/app/Info.plist", app / "Contents/Info.plist")
        (app / "Contents/_CodeSignature/CodeResources").write_text("fixture signature\n")
        (project / "build/mc203se-receiver").write_text("candidate receiver\n")
        fake_bin = directory / "bin"
        fake_bin.mkdir()
        commands = {
            "id": '#!/bin/sh\necho 0\n',
            "stat": f'#!/bin/sh\ncase "$2:$3" in %u:{users}/*) echo 501;; %u:*) echo 0;; %Lp:*) echo 755;; *) exit 2;; esac\n',
            "chown": '#!/bin/sh\nexit 0\n',
            "systemextensionsctl": '#!/bin/sh\necho "* * G43BCU2T37 org.pqrs.Karabiner-DriverKit-VirtualHIDDevice (1.8.0/1.8.0) [activated enabled]"\n',
            # The daemon runs when MOCK_DAEMON names it or a loaded daemon job
            # starts it, unless MOCK_DAEMON_STALLS keeps that job from starting.
            "ps": '''#!/bin/sh
case "$*" in *pid=,state=*) echo "777 S";; *uid=) echo 501;; *)
  printf "0 %s\\n" "$MOCK_DAEMON"
  for job in "$MOCK_STATE"/jobs/*daemon*; do
    [ ! -f "$job" ] || [ "${MOCK_DAEMON_STALLS:-}" = yes ] || printf "0 %s\\n" "$(cat "$job")"
  done ;;
esac
''',
            # A loaded system job is a file named by its label holding its
            # program; a fail-LABEL file makes that label's next bootstrap fail.
            "launchctl": '''#!/bin/sh
case "$1" in
 print) job="$MOCK_STATE/jobs/${2#*/}"; [ -f "$job" ] || exit 1
   printf 'program = %s\\npid = 4242\\n' "$(cat "$job")" ;;
 bootout) printf 'bootout %s\\n' "${2#system/}" >> "$MOCK_STATE/trace"; rm -f "$MOCK_STATE/jobs/${2#system/}" ;;
 bootstrap) label=$(basename "$3" .plist); printf 'bootstrap %s\\n' "$label" >> "$MOCK_STATE/trace"
   if [ -f "$MOCK_STATE/fail-$label" ]; then rm -f "$MOCK_STATE/fail-$label"; exit 5; fi
   /usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$3" > "$MOCK_STATE/jobs/$label" ;;
 *) exit 2 ;;
esac
''',
            "sleep": '#!/bin/sh\nexit 0\n',
            "sudo": '#!/bin/sh\n[ "$1" = -u ] || exit 2\nshift 2\nexec "$@"\n',
            "codesign": '''#!/usr/bin/python3
import hashlib, sys
from pathlib import Path
if "-d" in sys.argv:
    if "-r-" in sys.argv:
        print('designated => identifier "org.mc203se.input" and certificate leaf = H"' + 'a' * 40 + '"')
    else:
        print("CDHash=" + hashlib.sha1((Path(sys.argv[-1]) / "Contents/MacOS/mc203se").read_bytes()).hexdigest())
''',
            "install": '''#!/usr/bin/python3
import os, subprocess, sys
args = sys.argv[1:]
if os.environ.get("MOCK_FAIL_COPY") and args[-1].endswith(os.environ["MOCK_FAIL_COPY"]):
    sys.exit(73)
for flag in ("-o", "-g"):
    if flag in args:
        at = args.index(flag); del args[at:at + 2]
sys.exit(subprocess.call(["/usr/bin/install", *args]))
''',
            "mv": '''#!/usr/bin/python3
import os, subprocess, sys
from pathlib import Path
if os.environ.get("MOCK_FAIL_PUBLISH") == Path(sys.argv[-2]).name:
    sys.exit(74)
sys.exit(subprocess.call(["/bin/mv", *sys.argv[1:]]))
''',
        }
        for name, contents in commands.items():
            command = fake_bin / name
            command.write_text(contents)
            command.chmod(0o755)
        state = directory / "state"
        state.mkdir()
        (state / "jobs").mkdir()
        (state / "trace").write_text("")
        env = {**os.environ, "TEST_PATH": f"{fake_bin}:/usr/bin:/bin:/usr/sbin:/sbin",
               "MOCK_DAEMON": str(daemon), "MOCK_STATE": str(state)}
        return scripts / "install.sh", prefix, app, state, env

    def test_fresh_install_staging_failure_is_retryable_without_an_install_receipt(self):
        for failure, status in (({"MOCK_FAIL_COPY": "MC203SE.new.app/Contents/Info.plist"}, 73),
                                ({"MOCK_FAIL_COPY": "mc203se-receiver.new"}, 73),
                                ({"MOCK_FAIL_PUBLISH": "MC203SE.new.app"}, 74),
                                ({"MOCK_FAIL_PUBLISH": "mc203se-receiver.new"}, 74)):
            with self.subTest(failure=failure), tempfile.TemporaryDirectory() as temporary:
                script, prefix, app, state, env = self.installer_fixture(Path(temporary))
                run = lambda **changes: subprocess.run(["/bin/sh", str(script), "--install"],
                    env={**env, **changes}, capture_output=True, text=True, timeout=15)
                failed = run(**failure)
                self.assertEqual(failed.returncode, status, failed.stdout + failed.stderr)
                self.assertFalse((prefix / "install-state").exists())
                self.assertFalse((prefix / "MC203SE.app").exists())
                self.assertFalse((prefix / "mc203se-receiver").exists())
                self.assertFalse((prefix / "MC203SE.new.app").exists())
                self.assertFalse((prefix / "mc203se-receiver.new").exists())
                self.assertEqual((state / "trace").read_text(), "")
                retry = run()
                self.assertEqual(retry.returncode, 0, retry.stdout + retry.stderr)
                self.assertFalse((prefix / "MC203SE.previous.app").exists())
                self.assertEqual((prefix / "MC203SE.app/Contents/MacOS/mc203se").read_bytes(),
                                 (app / "Contents/MacOS/mc203se").read_bytes())

    def test_update_publish_failure_preserves_previous_app_and_allows_retry(self):
        for publication in ("MC203SE.new.app", "mc203se-receiver.new"):
            with self.subTest(publication=publication), tempfile.TemporaryDirectory() as temporary:
                script, prefix, app, state, env = self.installer_fixture(Path(temporary))
                run = lambda **changes: subprocess.run(["/bin/sh", str(script), "--install"],
                    env={**env, **changes}, capture_output=True, text=True, timeout=15)
                installed = run()
                self.assertEqual(installed.returncode, 0, installed.stdout + installed.stderr)
                self.assertFalse((prefix / "MC203SE.previous.app").exists())
                previous = (prefix / "MC203SE.app/Contents/MacOS/mc203se").read_bytes()
                previous_receiver = (prefix / "mc203se-receiver").read_bytes()
                previous_receipt = (prefix / "install-state").read_bytes()
                (state / "trace").write_text("")
                (app / "Contents/MacOS/mc203se").write_text("updated candidate app\n")
                (app.parent / "mc203se-receiver").write_text("updated candidate receiver\n")
                failed = run(MOCK_FAIL_PUBLISH=publication)
                self.assertEqual(failed.returncode, 74, failed.stdout + failed.stderr)
                self.assertEqual((prefix / "MC203SE.app/Contents/MacOS/mc203se").read_bytes(), previous)
                self.assertEqual((prefix / "mc203se-receiver").read_bytes(), previous_receiver)
                self.assertEqual((prefix / "install-state").read_bytes(), previous_receipt)
                # The previous receiver is restarted instead of staying unloaded.
                self.assertEqual((state / "trace").read_text(),
                                 "bootout org.mc203se.adapter\nbootstrap org.mc203se.adapter\n")
                self.assertTrue((state / "jobs/org.mc203se.adapter").exists())
                self.assert_no_install_leftovers(prefix)
                retry = run()
                self.assertEqual(retry.returncode, 0, retry.stdout + retry.stderr)
                self.assertFalse((prefix / "MC203SE.previous.app").exists())
                self.assertEqual((prefix / "MC203SE.app/Contents/MacOS/mc203se").read_bytes(),
                                 (app / "Contents/MacOS/mc203se").read_bytes())
                self.assertEqual((prefix / "mc203se-receiver").read_bytes(),
                                 (app.parent / "mc203se-receiver").read_bytes())

    def assert_no_install_leftovers(self, prefix):
        for name in ("MC203SE.new.app", "MC203SE.previous.app", "mc203se-receiver.new",
                     "mc203se-receiver.previous", "install-state.new"):
            self.assertFalse((prefix / name).exists(), name)

    def installed_update(self, directory):
        """Install once, then prepare a different candidate for an update."""
        script, prefix, app, state, env = self.installer_fixture(directory)
        run = lambda **changes: subprocess.run(["/bin/sh", str(script), *changes.pop("args", ["--install"])],
            env={**env, **changes}, capture_output=True, text=True, timeout=15)
        installed = run()
        self.assertEqual(installed.returncode, 0, installed.stdout + installed.stderr)
        previous = {name: (prefix / name).read_bytes() for name in
                    ("MC203SE.app/Contents/MacOS/mc203se", "mc203se-receiver", "install-state")}
        (state / "trace").write_text("")
        (app / "Contents/MacOS/mc203se").write_text("updated candidate app\n")
        (app.parent / "mc203se-receiver").write_text("updated candidate receiver\n")
        return run, prefix, app, state, previous

    def test_failure_after_publication_restores_both_artifacts_and_previous_receiver(self):
        with tempfile.TemporaryDirectory() as temporary:
            run, prefix, app, state, previous = self.installed_update(Path(temporary))
            (state / "fail-org.mc203se.adapter").write_text("")
            failed = run()
            self.assertEqual(failed.returncode, 5, failed.stdout + failed.stderr)
            for name, contents in previous.items():
                self.assertEqual((prefix / name).read_bytes(), contents, name)
            self.assertEqual((state / "trace").read_text(), "bootout org.mc203se.adapter\n"
                             "bootstrap org.mc203se.adapter\nbootstrap org.mc203se.adapter\n")
            self.assertTrue((state / "jobs/org.mc203se.adapter").exists())
            self.assert_no_install_leftovers(prefix)
            retry = run()
            self.assertEqual(retry.returncode, 0, retry.stdout + retry.stderr)
            self.assertEqual((prefix / "mc203se-receiver").read_bytes(), (app.parent / "mc203se-receiver").read_bytes())
            self.assert_no_install_leftovers(prefix)

    def test_daemon_readiness_failure_leaves_installed_receiver_running(self):
        with tempfile.TemporaryDirectory() as temporary:
            run, prefix, app, state, previous = self.installed_update(Path(temporary))
            failed = run(MOCK_DAEMON="/not-running", MOCK_DAEMON_STALLS="yes")
            self.assertNotEqual(failed.returncode, 0)
            self.assertIn("did not become ready", failed.stderr)
            # The daemon is started before the receiver is touched; its
            # ownership is recorded so uninstall can remove it.
            self.assertEqual((state / "trace").read_text(), "bootstrap org.mc203se.karabiner-daemon\n")
            self.assertTrue((state / "jobs/org.mc203se.adapter").exists())
            for name in ("MC203SE.app/Contents/MacOS/mc203se", "mc203se-receiver"):
                self.assertEqual((prefix / name).read_bytes(), previous[name], name)
            self.assertIn("daemon_job_owned=yes", (prefix / "install-state").read_text())
            self.assert_no_install_leftovers(prefix)

    def test_fresh_install_rolls_back_a_daemon_it_started_and_respects_karabiner_elements(self):
        external = "org.pqrs.service.daemon.Karabiner-VirtualHIDDevice-Daemon"
        for external_loaded in (False, True):
            with self.subTest(external_loaded=external_loaded), tempfile.TemporaryDirectory() as temporary:
                script, prefix, app, state, env = self.installer_fixture(Path(temporary))
                if external_loaded:
                    (state / "jobs" / external).write_text(env["MOCK_DAEMON"])
                run = lambda **changes: subprocess.run(["/bin/sh", str(script), "--install"],
                    env={**env, "MOCK_DAEMON": "/not-running", **changes}, capture_output=True, text=True, timeout=15)
                failed = run(MOCK_DAEMON_STALLS="yes")
                self.assertNotEqual(failed.returncode, 0)
                expected = "" if external_loaded else (
                    "bootstrap org.mc203se.karabiner-daemon\nbootout org.mc203se.karabiner-daemon\n")
                self.assertEqual((state / "trace").read_text(), expected)
                self.assertEqual(sorted(path.name for path in prefix.iterdir()), [])
                self.assertEqual(list((prefix.parent / "jobs").iterdir()), [])
                installed = run()
                self.assertEqual(installed.returncode, 0, installed.stdout + installed.stderr)
                owned = "no" if external_loaded else "yes"
                self.assertIn(f"daemon_job_owned={owned}", (prefix / "install-state").read_text())

    def test_interrupted_swap_is_recovered_by_the_next_install(self):
        with tempfile.TemporaryDirectory() as temporary:
            run, prefix, app, state, previous = self.installed_update(Path(temporary))
            (prefix / "MC203SE.app").rename(prefix / "MC203SE.previous.app")
            (prefix / "mc203se-receiver").rename(prefix / "mc203se-receiver.previous")
            checked = run(args=["--check"])
            self.assertEqual(checked.returncode, 0, checked.stdout + checked.stderr)
            self.assertIn("interrupted update", checked.stdout)
            self.assertFalse((prefix / "MC203SE.app").exists())  # --check changes nothing.
            installed = run()
            self.assertEqual(installed.returncode, 0, installed.stdout + installed.stderr)
            self.assertEqual((prefix / "MC203SE.app/Contents/MacOS/mc203se").read_bytes(),
                             (app / "Contents/MacOS/mc203se").read_bytes())
            self.assert_no_install_leftovers(prefix)
            # Backups next to a complete installation are stale and removed.
            shutil.copytree(prefix / "MC203SE.app", prefix / "MC203SE.previous.app")
            shutil.copyfile(prefix / "mc203se-receiver", prefix / "mc203se-receiver.previous")
            self.assertEqual(run().returncode, 0)
            self.assert_no_install_leftovers(prefix)

    def test_uninstall_removes_backups_stale_socket_and_logged_out_session_plists(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            run, prefix, app, state, previous = self.installed_update(directory)
            shutil.copytree(prefix / "MC203SE.app", prefix / "MC203SE.previous.app")
            shutil.copyfile(prefix / "mc203se-receiver", prefix / "mc203se-receiver.previous")
            stale = socket.socket(socket.AF_UNIX)
            stale.bind(str(prefix / "control.sock"))
            stale.close()
            agents = {}
            for user, label in (("alice", "org.mc203se.input"), ("bob", "org.example.other")):
                agents[user] = directory / "Users" / user / "Library/LaunchAgents/org.mc203se.input.plist"
                agents[user].parent.mkdir(parents=True)
                with agents[user].open("wb") as stream:
                    plistlib.dump({"Label": label}, stream)
            uninstall = prefix.parent / "project/scripts/uninstall.sh"
            env = {**os.environ, "TEST_PATH": f"{directory / 'bin'}:/usr/bin:/bin:/usr/sbin:/sbin",
                   "MOCK_DAEMON": str(directory / "daemon.app/Contents/MacOS/Karabiner-VirtualHIDDevice-Daemon"),
                   "MOCK_STATE": str(state)}
            result = subprocess.run(["/bin/sh", str(uninstall)], env=env, capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertFalse(prefix.exists())
            self.assertFalse(agents["alice"].exists())
            self.assertTrue(agents["bob"].exists())

    def session_fixture(self, directory):
        """Execute the complete script in a temp home with fake OS authorities.

        File operations are real; only id/stat/launchctl/ps/codesign/sleep are
        replaced. No real GUI domain, root installation or TCC is changed.
        """
        scripts = directory / "project/scripts"
        (scripts / "launchd").mkdir(parents=True)
        shutil.copyfile(SERVICE_PATH, scripts / "service.sh")
        home = directory / "home"
        home.mkdir()
        prefix = directory / "installed"
        app = prefix / "MC203SE.app"
        (app / "Contents/MacOS").mkdir(parents=True)
        (app / "Contents/_CodeSignature").mkdir()
        executable = app / "Contents/MacOS/mc203se"
        executable.write_text("#!/bin/sh\nexit 0\n")
        executable.chmod(0o755)
        (app / "Contents/_CodeSignature/CodeResources").write_text("fixture")
        with (app / "Contents/Info.plist").open("wb") as stream:
            plistlib.dump({"CFBundleIdentifier": "org.mc203se.input", "CFBundleExecutable": "mc203se"}, stream)
        source = SESSION_PATH.read_text().replace("PATH=/usr/bin:/bin:/usr/sbin:/sbin", 'PATH="$TEST_PATH"')
        source = source.replace("/Library/Application Support/MC203SE", str(prefix))
        (scripts / "session.sh").write_text(source)
        template = (ROOT / "scripts/launchd/org.mc203se.input.plist").read_text().replace("/Library/Application Support/MC203SE", str(prefix))
        (scripts / "launchd/org.mc203se.input.plist").write_text(template)
        fake_bin = directory / "bin"
        fake_bin.mkdir()
        commands = {
            "id": '#!/bin/sh\nprintf "501\\n"\n',
            "stat": '#!/bin/sh\ncase "$2" in %u) case "$3" in "$HOME"|"$HOME/"*) echo 501;; *) echo 0;; esac;; %Lp) echo 755;; *) exit 2;; esac\n',
            "codesign": '#!/bin/sh\n[ "${MOCK_SIGNATURE:-valid}" = valid ]\n',
            "sleep": '#!/bin/sh\nexit 0\n',
            "ps": '#!/bin/sh\ncase "$*" in *pid=,state=*) cat "$MOCK_STATE/pids";; *) cat "$MOCK_STATE/processes";; esac\n',
            "launchctl": '''#!/bin/sh
printf '%s %s\\n' "$1" "$2" >> "$MOCK_STATE/trace"
case "$1" in
 print) [ -f "$MOCK_STATE/job" ] || exit 1; cat "$MOCK_STATE/job" ;;
 bootstrap) [ "$2" = gui/501 ] || exit 2
   printf 'program = %s\\npid = 4242\\n' "$MOCK_BINARY" > "$MOCK_STATE/job"
   printf '501 %s --agent\\n' "$MOCK_BINARY" > "$MOCK_STATE/processes"
   printf '4242 S\\n777 S\\n' > "$MOCK_STATE/pids" ;;
 bootout) [ "$2" = gui/501/org.mc203se.input ] || exit 2
   [ "${MOCK_STALL:-no}" != yes ] || exit 0
   rm -f "$MOCK_STATE/job"
   printf '501 unrelated\\n' > "$MOCK_STATE/processes"
   printf '777 S\\n' > "$MOCK_STATE/pids" ;;
 *) exit 2 ;;
esac
''',
        }
        for name, content in commands.items():
            path = fake_bin / name
            path.write_text(content)
            path.chmod(0o755)
        state = directory / "state"
        state.mkdir()
        (state / "pids").write_text("777 S\n")
        (state / "processes").write_text("501 unrelated\n")
        (state / "trace").write_text("")
        env = os.environ.copy()
        env.update(HOME=str(home), TEST_PATH=f"{fake_bin}:/usr/bin:/bin:/usr/sbin:/sbin",
                   MOCK_STATE=str(state), MOCK_BINARY=str(executable))
        return scripts / "session.sh", home, state, env

    def test_session_enable_disable_real_file_lifecycle_and_preserved_configuration(self):
        with tempfile.TemporaryDirectory() as temporary:
            script, home, state, env = self.session_fixture(Path(temporary))
            config = home / "Library/Application Support/MC203SE/config.yaml"
            config.parent.mkdir(parents=True)
            config.write_text("version: 1\n")
            run = lambda action, **changes: subprocess.run(["/bin/sh", str(script), action], env={**env, **changes}, capture_output=True, text=True)
            enabled = run("enable")
            self.assertEqual(enabled.returncode, 0, enabled.stderr)
            plist = home / "Library/LaunchAgents/org.mc203se.input.plist"
            with plist.open("rb") as stream:
                self.assertEqual(plistlib.load(stream)["ProgramArguments"], [env["MOCK_BINARY"], "--agent"])
            self.assertEqual(run("enable").returncode, 0)
            self.assertEqual((state / "trace").read_text().count("bootstrap "), 1)
            stalled = run("disable", MOCK_STALL="yes")
            self.assertNotEqual(stalled.returncode, 0)
            self.assertTrue(plist.exists() and config.exists())
            disabled = run("disable")
            self.assertEqual(disabled.returncode, 0, disabled.stderr)
            self.assertFalse(plist.exists())
            self.assertEqual(config.read_text(), "version: 1\n")
            trace = (state / "trace").read_text()
            self.assertIn("bootout gui/501/org.mc203se.input", trace)
            self.assertNotIn("bootstrap system", trace)

    def test_session_rejects_foreign_plist_and_bad_signature_before_bootstrap(self):
        with tempfile.TemporaryDirectory() as temporary:
            script, home, state, env = self.session_fixture(Path(temporary))
            run = lambda action, **changes: subprocess.run(["/bin/sh", str(script), action], env={**env, **changes}, capture_output=True, text=True)
            bad_signature = run("enable", MOCK_SIGNATURE="invalid")
            self.assertNotEqual(bad_signature.returncode, 0)
            self.assertNotIn("bootstrap", (state / "trace").read_text())
            plist = home / "Library/LaunchAgents/org.mc203se.input.plist"
            plist.parent.mkdir(parents=True)
            with plist.open("wb") as stream:
                plistlib.dump({"Label": "org.mc203se.input", "ProgramArguments": ["/unexpected/program", "--agent"]}, stream)
            result = run("disable")
            self.assertNotEqual(result.returncode, 0)
            self.assertTrue(plist.exists())
            self.assertNotIn("bootout", (state / "trace").read_text())

    def test_session_job_is_user_only_and_invokes_installed_bundle(self):
        job = read_plist("org.mc203se.input.plist")
        self.assertEqual(job["Label"], "org.mc203se.input")
        self.assertEqual(job["ProgramArguments"], ["/Library/Application Support/MC203SE/MC203SE.app/Contents/MacOS/mc203se", "--agent"])
        self.assertEqual(job["LimitLoadToSessionType"], "Aqua")
        self.assertNotIn("UserName", job)
        self.assertNotIn("Program", job)
        self.assertNotIn("EnvironmentVariables", job)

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
            stop_block = UNINSTALL[UNINSTALL.index("stop_job org.mc203se.adapter 20"):].split("\nagent_must_be_stopped\n", 1)[0]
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
        self.assertLess(INSTALL.index("wait_for_daemon_ready ||"), install_stop)
        self.assertLess(install_stop, INSTALL.index('write_state "$daemon_owned"', install_stop))
        self.assertLess(install_stop, INSTALL.index('mv "$agent_app" "$agent_old"', install_stop))
        self.assertLess(install_stop, INSTALL.index('mv -f "$binary_new" "$binary"', install_stop))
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

    def test_service_jobs_restart_after_any_exit(self):
        # Both binaries exit 0 on SIGTERM; an out-of-band kill must not leave
        # the service down until the next boot or login. bootout still stops it.
        for name in ("org.mc203se.adapter.plist", "org.mc203se.input.plist"):
            self.assertIs(read_plist(name)["KeepAlive"], True, name)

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

    def test_status_reports_failed_receiver_check_and_continues(self):
        with tempfile.TemporaryDirectory() as temporary:
            prefix = Path(temporary) / "installed"
            prefix.mkdir()
            receiver = prefix / "mc203se-receiver"
            receiver.write_text("#!/bin/sh\nexit 4\n")
            receiver.chmod(0o755)
            script = Path(temporary) / "status.sh"
            script.write_text(STATUS.replace("PATH=/usr/bin:/bin:/usr/sbin:/sbin", 'PATH="$PATH"')
                              .replace("/Library/Application Support/MC203SE", str(prefix)))
            result = self.run_shell(f'sh "$TARGET"', script, fake_commands={
                "launchctl": "#!/bin/sh\nexit 1\n", "log": "#!/bin/sh\necho log-shown\n"})
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("exit status 4", result.stderr)
            self.assertIn("org.mc203se.karabiner-daemon: not loaded", result.stdout)
            self.assertIn("log-shown", result.stdout)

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
