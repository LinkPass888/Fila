#!/usr/bin/env python3
"""Integration regressions against freshly built products; writes only in tmp."""
import hashlib
import json
import plistlib
import zipfile
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS = ROOT / "Scripts"
if len(sys.argv) != 2:
    sys.exit("usage: test-packaging.py <sandboxed products>")
# The .ipa comes out of the sandboxed build; the packager refuses any other
# composition's directory.
sandboxed = Path(sys.argv[1]).resolve()
version = subprocess.check_output(["make", "--no-print-directory", "print-version"], cwd=ROOT, text=True).strip()


def run(args, *, success=True, env=None):
    result = subprocess.run([str(a) for a in args], cwd=ROOT, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if (result.returncode == 0) != success:
        raise AssertionError(result.stdout)
    return result.stdout


with tempfile.TemporaryDirectory(prefix="fila-package-test-") as workspace:
    work = Path(workspace)
    run(["python3", SCRIPTS / "build-package-inputs.py", "verify", sandboxed])
    # A failed build must invalidate its previous receipt, even if products remain.
    failed = work / "failed"
    failed.mkdir()
    (failed / "FilaBuild.json").write_text('{}')
    run(["python3", SCRIPTS / "build-package-inputs.py", "build", failed, "/usr/bin/false"], success=False)
    assert not (failed / "FilaBuild.json").exists()
    print("PASS failed build invalidates receipt")

    copied = work / "products"
    run(["/usr/bin/ditto", sandboxed, copied])
    run(["python3", SCRIPTS / "build-package-inputs.py", "verify", copied])
    with (copied / "Fila.app/WebUI/app.js").open("ab") as stream:
        stream.write(b"\n/* test changed product */\n")
    output = run(["python3", SCRIPTS / "build-package-inputs.py", "verify", copied], success=False)
    assert "build products changed" in output
    print("PASS changed build product rejected")
    receipt = copied / "FilaBuild.json"
    value = json.loads(receipt.read_text())
    value["source"] = "different source"
    receipt.write_text(json.dumps(value))
    output = run(["python3", SCRIPTS / "build-package-inputs.py", "verify", copied], success=False)
    assert "source differs" in output
    print("PASS stale source receipt rejected")

    # A receipt covering another product set is refused before packaging.
    other = work / "other"
    other.mkdir()
    run(["/usr/bin/ditto", sandboxed / "Fila.app", other / "Fila.app"])
    (other / "filad").write_bytes(b"daemon")
    (other / "fila-archive").write_bytes(b"helper")
    run(["python3", SCRIPTS / "build-package-inputs.py", "--products", "Fila.app,filad,fila-archive",
         "build", other, "/usr/bin/true"])
    output = run(["bash", SCRIPTS / "package-ipa.sh", other / "Fila.app", work / "wrong.ipa", version], success=False)
    assert "other composition" in output, output
    print("PASS full composition refused as the sandboxed ipa")

    good = work / "good.ipa"
    run(["bash", SCRIPTS / "package-ipa.sh", sandboxed / "Fila.app", good, version])
    payload = work / "payload"
    with zipfile.ZipFile(good) as archive:
        archive.extractall(payload)
    app = payload / "Payload/Fila.app"
    # zipfile does not restore Unix executable modes; verification below is
    # concerned with the signed bytes and metadata of this known-good archive.
    verifier = ["python3", SCRIPTS / "verify-payload.py", app, version]
    run(verifier)
    executable = app / "Fila"
    original = executable.read_bytes()
    changed = bytearray(original)
    changed[32768] ^= 1
    executable.write_bytes(changed)
    result = run(verifier, success=False)
    assert "invalid signature" in result or "modified" in result, result
    executable.write_bytes(original)
    print("PASS altered signed code rejected")
    info_path = app / "Info.plist"
    original_info = info_path.read_bytes()
    info = plistlib.loads(original_info)
    info["CFBundleVersion"] = "999999"
    info_path.write_bytes(plistlib.dumps(info))
    result = run(verifier, success=False)
    assert "CFBundleVersion" in result
    info_path.write_bytes(original_info)
    print("PASS mismatched build number rejected")
    (app / ".jbroot").symlink_to("/nonexistent-fila-test-target")
    result = run(verifier, success=False)
    assert "invalid bundle symlink" in result
    (app / ".jbroot").unlink()
    print("PASS installed-device symlink rejected")

    # Corrupt the packager's output after compression. It must reject the
    # archive before replacing an already published artifact.
    wrappers = work / "bin"
    wrappers.mkdir()
    real = shutil.which("zip")
    wrapper = wrappers / "zip"
    wrapper.write_text(f'#!/bin/bash\nif [[ "$1" == -qry ]]; then printf broken > "$2"; exit 0; fi\nexec "{real}" "$@"\n')
    wrapper.chmod(0o755)
    environment = os.environ.copy()
    environment["PATH"] = str(wrappers) + os.pathsep + environment["PATH"]
    output = work / "published.ipa"
    output.write_bytes(b"previous verified artifact")
    previous = hashlib.sha256(output.read_bytes()).digest()
    command = ["bash", SCRIPTS / "package-ipa.sh", sandboxed / "Fila.app", output, version]
    result = run(command, success=False, env=environment)
    assert "other composition" not in result, result  # reached compression, not a stale-input rejection
    assert "source differs" not in result, result
    assert hashlib.sha256(output.read_bytes()).digest() == previous
    assert not list(work.glob(".fila-package.*"))
    print("PASS corrupted ipa rejected; published artifact preserved; staging cleaned")
print("Packaging regression tests passed.")
