#!/usr/bin/env python3
"""A transaction is finished when the window that asked for it goes away.

A stand-in package manager works on for a second after the helper has been
sent SIGTERM and its reader has closed the pipe, which is what a restart of
the shell does to both. It has to reach its last line.

Run from anywhere:  python3 scripts/test_outlive.py
"""
import os
import signal
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
STAND_IN = """#!/bin/sh
i=0
while [ $i -lt 10 ]; do i=$((i+1)); echo "line $i"; echo "warning $i" >&2; echo $i > "$DSD_OUT"; sleep 0.15; done
trap 'exit 1' PIPE
echo finished > "$DSD_OUT"
"""
RUNS = {
    "zypper": """
import sys, zypper_helper as h
h.command = lambda *a, **k: [sys.argv[1]]
h.outlive.the_caller(); h.live("upgrade", ["foo"])""",
    "transactional-update": """
import sys, zypper_helper as h
h.command = lambda *a, **k: [sys.argv[1]]
h.snapshots.state = lambda: ("1", "1")
h.outlive.the_caller(); h.staged("upgrade", ["foo"])""",
    "rpm-ostree": """
import sys, ostree_helper as h
h.RPM_OSTREE = sys.argv[1]
h.run("upgrade", [])""",
}

failed = 0
with tempfile.TemporaryDirectory() as tmp:
    tool = os.path.join(tmp, "tool")
    with open(tool, "w") as f:
        f.write(STAND_IN)
    os.chmod(tool, 0o755)
    for name, code in RUNS.items():
        out = os.path.join(tmp, name)
        helper = subprocess.Popen([sys.executable, "-c", code, tool], cwd=HERE, env={**os.environ, "DSD_OUT": out},
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        while not os.path.exists(out):
            time.sleep(0.02)
        helper.stdout.close()
        helper.stderr.close()
        helper.send_signal(signal.SIGTERM)
        helper.wait(timeout=20)
        with open(out) as f:
            ok = f.read().strip() == "finished"
        failed += not ok
        print(("ok   " if ok else "FAIL ") + name + " is finished without its window")
sys.exit(1 if failed else 0)
