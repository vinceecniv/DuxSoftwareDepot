#!/usr/bin/env python3
"""Checks that no QML file names a variable, function or property after a
word Qt's JavaScript parser reserves.

Qt 6.10 refuses `const short = …` outright ("Expected token `identifier'"),
and one file that does not parse takes every component that uses it along:
in 2.3.1 LogView.qml did, so UpdaterWindow did, so the bar widget and its IPC
handler never loaded (#55). Newer Qt and qmllint accept it, so neither a
local run nor qmllint here shows it; this looks for the declarations.
"""
import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# The ECMAScript 1-3 future reserved words, which Qt's grammar keeps reserved,
# and the strict-mode ones
RESERVED = ("abstract boolean byte char double final float goto int long native short "
            "synchronized throws transient volatile implements interface package private "
            "protected public static enum").split()
WORDS = "|".join(RESERVED)
DECLARATION = re.compile(r"\b(?:const|let|var|function)\s+(%s)\b|\bproperty\s+\w+(?:<\w+>)?\s+(%s)\b" % (WORDS, WORDS))

failures = []
for path in sorted(glob.glob(os.path.join(ROOT, "**", "*.qml"), recursive=True)):
    for n, line in enumerate(open(path, encoding="utf-8"), 1):
        code = line.split("//", 1)[0]
        for m in DECLARATION.finditer(code):
            failures.append("%s:%d: `%s` is reserved in Qt's JavaScript" % (os.path.relpath(path, ROOT), n, m.group(1) or m.group(2)))

for line in failures:
    print("FAIL: " + line)
print("all passed" if not failures else "%d failed" % len(failures))
sys.exit(1 if failures else 0)
