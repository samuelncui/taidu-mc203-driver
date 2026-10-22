#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Create/reuse this user's local signing identity. Never reset TCC or use root."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import secrets
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PROFILE = ROOT / ".local-signing.mk"
NAME = "MC203SE Local Development"


def run(arguments, *, data=None, check=True):
    result = subprocess.run(arguments, input=data, capture_output=True)
    if check and result.returncode:
        # Command arguments can contain a disposable PKCS12 password.
        raise SystemExit(result.stderr.decode(errors="replace").strip() or "Signing setup failed")
    return result


def main():
    argparse.ArgumentParser(description=__doc__).parse_args()
    if os.geteuid() == 0:
        raise SystemExit("Run as the logged-in user, without sudo.")
    keychain = run(["/usr/bin/security", "default-keychain", "-d", "user"]).stdout.decode().strip().strip('"')
    if not keychain or any(character in keychain for character in '\n\r$#\\"`'):
        raise SystemExit("Default keychain path cannot be stored safely in the local Make profile.")
    existing = run(["/usr/bin/security", "find-identity", "-p", "codesigning", keychain]).stdout.decode()
    identities = set(re.findall(r'\b([A-F0-9]{40}) "' + re.escape(NAME) + '"', existing))
    if len(identities) > 1:
        raise SystemExit("Multiple MC203SE signing identities exist; choose the intended certificate explicitly.")
    if PROFILE.exists():
        profile = PROFILE.read_text()
        match = re.search(r"^SIGNING_IDENTITY := ([A-F0-9]{40})$", profile, re.MULTILINE)
        if not match or match[1] not in identities:
            raise SystemExit("Saved signing identity is unavailable. Restore it; do not silently create a replacement.")
        print("Reusing saved MC203SE signing identity: " + match[1])
        return
    with tempfile.TemporaryDirectory(prefix="mc203se-local-signing-") as temporary:
        directory = Path(temporary)
        certificate, key, archive = [directory / name for name in ("certificate.pem", "key.pem", "identity.p12")]
        if identities:
            fingerprint = next(iter(identities))
            certificate.write_bytes(run(["/usr/bin/security", "find-certificate", "-c", NAME, "-p", keychain]).stdout)
        else:
            configuration = directory / "openssl.cnf"
            configuration.write_text(
                "[req]\nprompt=no\ndistinguished_name=subject\nx509_extensions=code_signing\n"
                "[subject]\nCN=" + NAME + "\n[code_signing]\n"
                "basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\n"
                "extendedKeyUsage=critical,codeSigning\n"
            )
            run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256",
                 "-days", "3650", "-config", str(configuration), "-keyout", str(key), "-out", str(certificate)])
            password = secrets.token_hex(24)
            # These encodings are accepted by macOS's native PKCS12 importer.
            run(["/usr/bin/openssl", "pkcs12", "-export", "-inkey", str(key), "-in", str(certificate),
                 "-out", str(archive), "-keypbe", "PBE-SHA1-3DES", "-certpbe", "PBE-SHA1-3DES",
                 "-macalg", "sha1", "-passout", "stdin"], data=(password + "\n").encode())
            run(["/usr/bin/security", "import", str(archive), "-k", keychain, "-f", "pkcs12",
                 "-P", password, "-T", "/usr/bin/codesign"])
            key.unlink()
            archive.unlink()
            fingerprint = None
        der = run(["/usr/bin/openssl", "x509", "-in", str(certificate), "-outform", "DER"]).stdout
        certificate_id = hashlib.sha1(der).hexdigest().upper()
        if fingerprint and fingerprint != certificate_id:
            raise SystemExit("Existing certificate does not match its private-key identity; nothing was replaced.")
        # Scope trust to code signing in this user's domain, not system/TLS trust.
        print("macOS may request approval for this user's MC203SE code-signing certificate.", flush=True)
        run(["/usr/bin/security", "add-trusted-cert", "-r", "trustRoot", "-p", "codeSign",
             "-k", keychain, str(certificate)])
        probe = directory / "probe"
        run(["/usr/bin/xcrun", "clang", "-x", "c", "-", "-o", str(probe)], data=b"int main(void) { return 0; }\n")
        run(["/bin/sh", str(ROOT / "scripts/sign-app.sh"), str(probe), certificate_id, keychain])
        descriptor = os.open(PROFILE, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(descriptor, "w") as stream:
            stream.write("# Local public signing settings; private key stays in Keychain.\n"
                         "SIGNING_IDENTITY := " + certificate_id + "\nSIGNING_KEYCHAIN := " + keychain + "\n")
        print("Configured persistent local signing identity: " + certificate_id)


if __name__ == "__main__":
    main()
