#!/usr/bin/env python3
"""Setup invariants with command responses replaced; never open a keychain."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("setup_signing", ROOT / "scripts/setup-signing.py")
setup = importlib.util.module_from_spec(spec)
spec.loader.exec_module(setup)
CERTIFICATE = "A" * 40


class SigningSetup(unittest.TestCase):
    def test_make_and_shell_metacharacters_in_keychain_path_are_refused(self):
        for character in '\n\r$#\\"`':
            with self.subTest(character=repr(character)):
                result = subprocess.CompletedProcess([], 0,
                    ('"/test/log' + character + 'in.keychain-db"\n').encode())
                def run(arguments, **_):
                    self.assertEqual(arguments[1], "default-keychain")
                    return result

                with mock.patch.object(setup, "run", side_effect=run) as command, \
                     mock.patch("os.geteuid", return_value=501), \
                     mock.patch("sys.argv", ["setup-signing.py"]):
                    with self.assertRaisesRegex(SystemExit, "cannot be stored safely"):
                        setup.main()
                    self.assertEqual(command.call_count, 1)

    def test_help_and_unknown_options_do_not_open_a_keychain(self):
        for argument, exit_code in (("--help", 0), ("--unsupported", 2)):
            with self.subTest(argument=argument), mock.patch.object(setup, "run") as command, \
                 mock.patch("sys.argv", ["setup-signing.py", argument]):
                with self.assertRaises(SystemExit) as stopped:
                    setup.main()
                self.assertEqual(stopped.exception.code, exit_code)
                command.assert_not_called()

    def test_saved_identity_is_reused_and_never_silently_replaced(self):
        for available in (True, False):
            with self.subTest(available=available), tempfile.TemporaryDirectory() as temporary:
                profile = Path(temporary) / ".local-signing.mk"
                original = "SIGNING_IDENTITY := " + CERTIFICATE + "\nSIGNING_KEYCHAIN := /test/login.keychain-db\n"
                profile.write_text(original)
                commands = []

                def run(arguments, **_):
                    commands.append(arguments)
                    if arguments[1] == "default-keychain":
                        return subprocess.CompletedProcess(arguments, 0, b'"/test/login.keychain-db"\n')
                    self.assertEqual(arguments[1], "find-identity")
                    output = ('1) ' + CERTIFICATE + ' "MC203SE Local Development"\n') if available else "0 valid identities found\n"
                    return subprocess.CompletedProcess(arguments, 0, output.encode())

                with mock.patch.object(setup, "PROFILE", profile), mock.patch.object(setup, "run", run), \
                     mock.patch("os.geteuid", return_value=501), mock.patch("sys.argv", ["setup-signing.py"]):
                    if available:
                        setup.main()
                    else:
                        with self.assertRaisesRegex(SystemExit, "do not silently create a replacement"):
                            setup.main()
                self.assertEqual(profile.read_text(), original)
                self.assertEqual([command[1] for command in commands], ["default-keychain", "find-identity"])

    def test_setup_refuses_root_before_any_keychain_operation(self):
        with mock.patch.object(setup, "run") as command, mock.patch("os.geteuid", return_value=0), \
             mock.patch("sys.argv", ["setup-signing.py"]):
            with self.assertRaisesRegex(SystemExit, "without sudo"):
                setup.main()
            command.assert_not_called()


if __name__ == "__main__":
    unittest.main()
