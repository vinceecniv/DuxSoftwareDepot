#!/usr/bin/env python3
"""Checks that --run starts an AppImage in place and installs nothing.

The stand-in AppImage is a copy of a small system binary with the AppImage
magic written into its ELF header, where the kernel does not look.

Run from anywhere:  python3 scripts/test_appimage_run.py
"""
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "appimage.py")
failures = []


def check(label, got, want):
    ok = got == want
    print(("ok   " if ok else "FOUT ") + label + ("" if ok else f": {got!r} != {want!r}"))
    if not ok:
        failures.append(label)


def fake(path, binary):
    shutil.copyfile(shutil.which(binary), path)
    with open(path, "r+b") as f:
        f.seek(8)
        f.write(b"AI\x02")
    os.chmod(path, 0o644)


with tempfile.TemporaryDirectory() as home:
    env = dict(os.environ, HOME=home)

    def run(path):
        out = subprocess.run([sys.executable, SCRIPT, "--run", path], env=env,
                             capture_output=True, text=True, timeout=30)
        return json.loads(out.stdout).get("ok")

    good = os.path.join(home, "It's $good.AppImage")
    fake(good, "true")
    before = sorted(os.listdir(home))
    check("start", run(good), True)
    check("uitvoerbaar voor de eigenaar, verder niets", stat.S_IMODE(os.stat(good).st_mode), 0o744)
    check("niets gekopieerd of geregistreerd", sorted(os.listdir(home)), before)

    bad = os.path.join(home, "bad.AppImage")
    fake(bad, "false")
    check("meteen mislukt wordt gemeld", run(bad), False)

    script = os.path.join(home, "script.AppImage")
    with open(script, "w") as f:
        f.write("#!/bin/sh\ntouch '%s/ran'\n" % home)
    os.chmod(script, 0o644)
    check("geen AppImage wordt geweigerd", run(script), False)
    check("en niet uitvoerbaar gemaakt", stat.S_IMODE(os.stat(script).st_mode), 0o644)
    check("en niet gestart", os.path.exists(os.path.join(home, "ran")), False)
    check("ontbrekend bestand", run(os.path.join(home, "weg.AppImage")), False)

if failures:
    print(f"\n{len(failures)} mislukt")
    sys.exit(1)
print("\nalles ok")
