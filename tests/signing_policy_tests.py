#!/usr/bin/env python3
"""Read-only signing-policy checks; no keychain, TCC or installed app is used."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
POLICY = ROOT / "scripts/signing-policy.sh"
CERT_A = "a" * 40
CERT_B = "b" * 40


def pin(certificate):
    return f'identifier "org.mc203se.input" and certificate leaf = H"{certificate}"'


def app_fixture(path, *, certificate=CERT_A, code="1" * 40, requirement=None, signed=True):
    (path / "Contents/MacOS").mkdir(parents=True)
    (path / "Contents/_CodeSignature").mkdir()
    binary = path / "Contents/MacOS/mc203se"
    binary.write_text("fixture\n")
    binary.chmod(0o755)
    with (path / "Contents/Info.plist").open("wb") as stream:
        plistlib.dump({"CFBundleIdentifier": "org.mc203se.input", "CFBundleExecutable": "mc203se",
                       "CFBundlePackageType": "APPL", "CFBundleVersion": "1"}, stream)
    (path / "Contents/_CodeSignature/CodeResources").write_text("fixture")
    metadata = {"certificate": certificate, "code": code, "signed": signed,
                "requirement": requirement if requirement is not None else pin(certificate) if certificate else f'cdhash H"{code}"'}
    Path(str(path) + ".json").write_text(json.dumps(metadata))
    return path


def snapshot(directory):
    return {str(path.relative_to(directory)): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in directory.rglob("*") if path.is_file()}


class SigningPolicy(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="mc203se-signing-policy-")
        self.directory = Path(self.temp.name)
        self.bin = self.directory / "bin"
        self.bin.mkdir()
        codesign = self.bin / "codesign"
        codesign.write_text('''#!/usr/bin/python3
import json,os,re,sys
from pathlib import Path
args=sys.argv[1:]
with open(os.environ["SIGN_TRACE"],"a") as trace: trace.write(json.dumps(args)+"\\n")
try: metadata=json.loads(Path(args[-1]+".json").read_text())
except (OSError,ValueError): sys.exit(1)
if not metadata.get("signed",False): sys.exit(1)
if "-d" in args:
    if "-r-" in args:
        print("designated => "+metadata["requirement"])
        if metadata.get("duplicate_requirement"): print("designated => "+metadata["requirement"])
    else:
        print("CDHash="+metadata["code"],file=sys.stderr)
        if metadata.get("duplicate_hash"): print("CDHash="+metadata["code"],file=sys.stderr)
    sys.exit(0)
requirement=None
for index,arg in enumerate(args):
    if arg=="-R": requirement=args[index+1].removeprefix("=")
    elif arg.startswith("-R="): requirement=arg[3:]
if requirement is None: sys.exit(0)
if metadata.get("daemon"): sys.exit(0)
if requirement=='identifier "org.mc203se.input"': sys.exit(0)
cert=re.fullmatch(r'identifier "org\\.mc203se\\.input" and certificate leaf = H"([0-9a-f]{40})"',requirement)
if cert: sys.exit(0 if metadata.get("certificate")==cert.group(1) else 1)
code=re.fullmatch(r'cdhash H"([0-9a-f]{40})"',requirement)
if code: sys.exit(0 if metadata["code"]==code.group(1) else 1)
sys.exit(1)
''')
        codesign.chmod(0o755)
        self.trace = self.directory / "trace"
        self.trace.write_text("")
        self.env = {**os.environ, "PATH": f"{self.bin}:/usr/bin:/bin:/usr/sbin:/sbin", "SIGN_TRACE": str(self.trace)}

    def tearDown(self):
        self.temp.cleanup()

    def run_policy(self, candidate, previous="-", migration=False):
        arguments = ["/bin/sh", str(POLICY), str(candidate), str(previous)]
        if migration:
            arguments.append("--allow-signing-change")
        return subprocess.run(arguments, env=self.env, capture_output=True, text=True, timeout=10)

    def test_same_certificate_accepts_changed_code_and_canonical_snapshot(self):
        old = app_fixture(self.directory / "old.app", code="1" * 40)
        new = app_fixture(self.directory / "new.app", code="2" * 40)
        before = snapshot(self.directory)
        result = self.run_policy(new, old)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), [f"candidate_requirement={pin(CERT_A)}",
            "candidate_cdhash=" + "2" * 40, f"installed_requirement={pin(CERT_A)}", "installed_cdhash=" + "1" * 40])
        after = snapshot(self.directory)
        before.pop("trace"); after.pop("trace")
        self.assertEqual(before, after)
        calls = [json.loads(line) for line in self.trace.read_text().splitlines()]
        self.assertTrue(any("-R" in call and "=" + pin(CERT_A) in call and call[-1] == str(new) for call in calls))

    def test_changed_certificate_needs_explicit_migration(self):
        old = app_fixture(self.directory / "old.app")
        new = app_fixture(self.directory / "new.app", certificate=CERT_B, code="2" * 40)
        refused = self.run_policy(new, old)
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn("--allow-signing-change", refused.stderr)
        allowed = self.run_policy(new, old, migration=True)
        self.assertEqual(allowed.returncode, 0, allowed.stderr)
        self.assertIn("manual Accessibility reauthorization", allowed.stderr)

    def test_migration_never_accepts_adhoc_weak_missing_or_forged_certificate(self):
        old = app_fixture(self.directory / "old.app")
        candidates = [
            dict(certificate=None),
            dict(requirement='identifier "org.mc203se.input"'),
            dict(requirement=pin(CERT_A) + ' or identifier "org.mc203se.input"'),
            dict(requirement=pin(CERT_A), certificate=None),
            dict(requirement=pin(CERT_A), certificate=CERT_B),
            dict(requirement=pin(CERT_A).replace("org.mc203se.input", "org.example.other")),
            dict(signed=False),
        ]
        for index, options in enumerate(candidates):
            candidate = app_fixture(self.directory / f"candidate-{index}.app", **options)
            with self.subTest(options=options):
                before = snapshot(self.directory)
                self.assertNotEqual(self.run_policy(candidate, old, migration=True).returncode, 0)
                after = snapshot(self.directory)
                before.pop("trace"); after.pop("trace")
                self.assertEqual(before, after)

    def test_legacy_adhoc_or_weakened_installed_identity_also_needs_migration(self):
        new = app_fixture(self.directory / "new.app")
        for index, options in enumerate((dict(certificate=None), dict(requirement='identifier "org.mc203se.input"'))):
            old = app_fixture(self.directory / f"old-{index}.app", **options)
            self.assertNotEqual(self.run_policy(new, old).returncode, 0)
            self.assertEqual(self.run_policy(new, old, migration=True).returncode, 0)
        self.assertNotEqual(self.run_policy(new, self.directory / "missing.app", migration=True).returncode, 0)

    def test_malformed_multiple_or_missing_signature_metadata_fails_closed(self):
        for index, field in enumerate(("duplicate_requirement", "duplicate_hash")):
            candidate = app_fixture(self.directory / f"candidate-{index}.app")
            path = Path(str(candidate) + ".json")
            value = json.loads(path.read_text()); value[field] = True; path.write_text(json.dumps(value))
            self.assertNotEqual(self.run_policy(candidate).returncode, 0)

    def test_staging_recheck_binds_original_candidate_and_installed_identity(self):
        old = app_fixture(self.directory / "old.app")
        original = app_fixture(self.directory / "original.app", code="2" * 40)
        initial = self.run_policy(original, old).stdout.rstrip("\n")
        installer = (ROOT / "scripts/install.sh").read_text()
        block = installer[installer.index('if [ "$signing_previous" = - ]'):installer.index('install -o root -g wheel -m 0755 "$project_dir/build/mc203se-receiver"')]
        marker = self.directory / "removal-allowed"
        cases = [(CERT_A, "2" * 40, CERT_A, True), (CERT_A, "3" * 40, CERT_A, False),
                 (CERT_B, "2" * 40, CERT_A, False), (CERT_A, "2" * 40, CERT_B, False)]
        for index, (certificate, code, old_certificate, expected) in enumerate(cases):
            old_metadata = Path(str(old) + ".json")
            value = json.loads(old_metadata.read_text())
            value["certificate"] = old_certificate; value["requirement"] = pin(old_certificate)
            old_metadata.write_text(json.dumps(value))
            staged = app_fixture(self.directory / f"staged-{index}.app", certificate=certificate, code=code)
            env = {**self.env, "PROJECT_DIR": str(ROOT), "STAGED": str(staged), "PREVIOUS": str(old),
                   "INITIAL": initial, "MARKER": str(marker)}
            body = ('set -eu\nfail() { echo "$*" >&2; exit 1; }\npath_exists() { [ -e "$1" ] || [ -L "$1" ]; }\n'
                    'project_dir="$PROJECT_DIR"; agent_new="$STAGED"; agent_app="$PREVIOUS"; signing_previous="$PREVIOUS"; '
                    'signing_change=--allow-signing-change; signing_snapshot="$INITIAL"\n' + block + '\n: > "$MARKER"\n')
            result = subprocess.run(["/bin/sh", "-c", body], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode == 0, expected, result.stderr)
            self.assertEqual(marker.exists(), expected)
            if marker.exists(): marker.unlink()
        # A destination that appeared after a fresh-install preflight cannot
        # silently become an owned replacement, even with the migration flag.
        body = body.replace('signing_previous="$PREVIOUS";', 'signing_previous=-;')
        result = subprocess.run(["/bin/sh", "-c", body], env=env, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("appeared during staging", result.stderr)
        self.assertFalse(marker.exists())

    def test_actual_installer_refuses_before_any_file_or_service_changes(self):
        for name, certificate, existing in (("adhoc", None, "absent"),
                                             ("changed", CERT_B, "present"),
                                             ("missing-baseline", CERT_A, "missing")):
            with self.subTest(name=name):
                base = self.directory / name
                scripts = base / "project/scripts"
                (scripts / "launchd").mkdir(parents=True)
                prefix = base / "installed"
                prefix.mkdir()
                jobs = base / "launchdaemons"
                jobs.mkdir()
                app_fixture(base / "project/build/MC203SE.app", certificate=certificate)
                (base / "project/build/mc203se-receiver").write_text("fixture")
                daemon = app_fixture(base / "daemon.app")
                metadata = Path(str(daemon) + ".json")
                value = json.loads(metadata.read_text()); value["daemon"] = True; metadata.write_text(json.dumps(value))
                daemon_binary = daemon / "Contents/MacOS/mc203se"
                with (daemon / "Contents/Info.plist").open("wb") as stream:
                    plistlib.dump({"CFBundleVersion": "8.6.0"}, stream)
                source = (ROOT / "scripts/install.sh").read_text()
                source = source.replace("PATH=/usr/bin:/bin:/usr/sbin:/sbin", f'PATH="{self.bin}:/usr/bin:/bin:/usr/sbin:/sbin"')
                source = source.replace("/Library/Application Support/MC203SE", str(prefix))
                source = source.replace("/Library/LaunchDaemons", str(jobs))
                original_daemon = "/Library/Application Support/org.pqrs/Karabiner-DriverKit-VirtualHIDDevice/Applications/Karabiner-VirtualHIDDevice-Daemon.app"
                source = source.replace(original_daemon, str(daemon))
                source = source.replace('daemon="$daemon_app/Contents/MacOS/Karabiner-VirtualHIDDevice-Daemon"', f'daemon="{daemon_binary}"')
                (scripts / "install.sh").write_text(source)
                shutil.copyfile(POLICY, scripts / "signing-policy.sh")
                shutil.copyfile(ROOT / "scripts/service.sh", scripts / "service.sh")
                for label, executable, arguments in (("org.mc203se.adapter", prefix / "mc203se-receiver", ["--run"]),
                                                      ("org.mc203se.karabiner-daemon", daemon_binary, [])):
                    with (scripts / "launchd" / f"{label}.plist").open("wb") as stream:
                        plistlib.dump({"Label": label, "ProgramArguments": [str(executable), *arguments]}, stream)
                if existing != "absent":
                    (prefix / "install-state").write_text("format=2\ndaemon_job_owned=no\nagent_bundle_owned=yes\n")
                if existing == "present": app_fixture(prefix / "MC203SE.app", certificate=CERT_A)
                mutations = base / "mutations"
                mutations.write_text("")
                commands = {
                    "stat": '#!/bin/sh\ncase "$2" in %u) echo 0;; %Lp) echo 755;; *) exit 2;; esac\n',
                    "id": '#!/bin/sh\necho 0\n',
                    "ps": '#!/bin/sh\necho "501 unrelated"\n',
                    "systemextensionsctl": '#!/bin/sh\necho "* * G43BCU2T37 org.pqrs.Karabiner-DriverKit-VirtualHIDDevice (1.8.0/1.8.0) [activated enabled]"\n',
                    "launchctl": '#!/bin/sh\n[ "$1" != print ] || exit 1\nprintf "launchctl %s\\n" "$*" >> "$MUTATIONS"\nexit 99\n',
                }
                for command in ("install", "mv", "rm", "chown", "chmod", "mkdir"):
                    commands[command] = f'#!/bin/sh\nprintf "{command} %s\\n" "$*" >> "$MUTATIONS"\nexit 99\n'
                for command, body in commands.items():
                    executable = self.bin / command
                    executable.write_text(body); executable.chmod(0o755)
                before = snapshot(base)
                result = subprocess.run(["/bin/sh", str(scripts / "install.sh"), "--install"],
                    env={**self.env, "MUTATIONS": str(mutations)}, capture_output=True, text=True, timeout=10)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("baseline" if existing == "missing" else "Signing policy preflight failed", result.stderr)
                self.assertEqual(mutations.read_text(), "")
                self.assertEqual(before, snapshot(base))

    def test_real_adhoc_app_is_rejected_even_with_migration(self):
        app = self.directory / "real-adhoc.app"
        (app / "Contents/MacOS").mkdir(parents=True)
        shutil.copyfile("/usr/bin/true", app / "Contents/MacOS/mc203se")
        (app / "Contents/MacOS/mc203se").chmod(0o755)
        shutil.copyfile(ROOT / "scripts/app/Info.plist", app / "Contents/Info.plist")
        signed = subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", "--identifier", "org.mc203se.input", str(app)], capture_output=True, text=True)
        self.assertEqual(signed.returncode, 0, signed.stderr)
        result = subprocess.run(["/bin/sh", str(POLICY), str(app), "-", "--allow-signing-change"],
                                env={**os.environ, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("ad-hoc", result.stderr)


@unittest.skipUnless(os.environ.get("MC203SE_SIGNING_SMOKE") == "1",
                     "Opt in with MC203SE_SIGNING_SMOKE=1 after local signing setup")
class NativeCertificate(unittest.TestCase):
    """Opt-in native signing; existing identity only, no trust or TCC changes."""
    def command(self, arguments, data=None):
        process = subprocess.Popen(arguments, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, start_new_session=True)
        try:
            output, error = process.communicate(data, timeout=60)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            process.communicate()
            self.fail("Native signing timed out; check this identity's codesign Keychain access")
        self.assertEqual(process.returncode, 0, error.decode(errors="replace"))
        return output

    def test_different_executables_keep_identity_and_weak_dr_is_refused(self):
        profile = (ROOT / ".local-signing.mk").read_text()
        identity = re.search(r"^SIGNING_IDENTITY := ([A-F0-9]{40})$", profile, re.MULTILINE)[1]
        keychain = re.search(r"^SIGNING_KEYCHAIN := (.+)$", profile, re.MULTILINE)[1]
        with tempfile.TemporaryDirectory(prefix="mc203se-native-signing-") as temporary:
            directory = Path(temporary)
            applications, hashes, requirements = [], [], []
            for version in (1, 2):
                app = directory / f"version-{version}.app"
                (app / "Contents/MacOS").mkdir(parents=True)
                shutil.copyfile(ROOT / "scripts/app/Info.plist", app / "Contents/Info.plist")
                binary = app / "Contents/MacOS/mc203se"
                self.command(["/usr/bin/xcrun", "clang", "-x", "c", "-", "-o", str(binary)],
                             f"int main(void) {{ return {version}; }}\n".encode())
                self.command(["/bin/sh", str(ROOT / "scripts/sign-app.sh"), str(app), identity, keychain])
                snapshot = self.command(["/bin/sh", str(POLICY), str(app), str(applications[0]) if applications else "-"]).decode()
                requirements.append(snapshot.splitlines()[0])
                applications.append(app)
                hashes.append(hashlib.sha256(binary.read_bytes()).digest())
            self.assertNotEqual(hashes[0], hashes[1])
            self.assertEqual(requirements[0], requirements[1])
            weak = directory / "weak.app"
            shutil.copytree(applications[1], weak)
            self.command(["/usr/bin/codesign", "--force", "--sign", identity, "--keychain", keychain,
                          "--identifier", "org.mc203se.input", "--timestamp=none", "--requirements",
                          '=designated => identifier "org.mc203se.input"', str(weak)])
            result = subprocess.run(["/bin/sh", str(POLICY), str(weak), str(applications[0]), "--allow-signing-change"],
                                    capture_output=True, text=True, timeout=10)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("weaker requirements", result.stderr)


if __name__ == "__main__":
    unittest.main()
