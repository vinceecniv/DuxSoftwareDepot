#!/usr/bin/env python3
"""Run, here, what CI checks on main: before a release, not after it.

2.3.0 went out with 209 strings missing from fourteen translation catalogs;
CI said so once the tag was already public. This runs the same checks
locally, so a release that would fail them is stopped before it is pushed.

The checks are read from .github/workflows/checks.yml — every single-line
`run: python3 …` step of the "python" job — so there is one list, and a
check added there is checked here too. The jobs that need a distribution's
own packages (python-apt, libflatpak) are left to CI. The release metadata
job is repeated below: plugin.json's version needs a changelog section.

    python3 scripts/release_check.py [--tag vX.Y.Z] [--root DIR]

--tag also checks that the tag names plugin.json's version. --root runs
against another checkout (the pre-push hook passes the commit being pushed,
checked out apart). Exit code 0 when everything passes.
"""

import json
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def ci_steps(root):
    """(name, command) of each one-line python3 step of the python job."""
    text = open(os.path.join(root, ".github", "workflows", "checks.yml"), encoding="utf-8").read()
    steps, job, name = [], None, None
    for line in text.splitlines():
        m = re.match(r"^  ([\w-]+):\s*$", line)
        if m:
            job = m.group(1)
            continue
        if job != "python":
            continue
        m = re.match(r"^\s+- name:\s*(.+?)\s*$", line)
        if m:
            name = m.group(1)
            continue
        m = re.match(r"^\s+run:\s*(python3 .+?)\s*$", line)
        if m:
            steps.append((name or m.group(1), m.group(1)))
            name = None
    return steps


def metadata(root, tag):
    """What the Release metadata job checks, and the tag against it."""
    problems = []
    try:
        version = json.load(open(os.path.join(root, "plugin.json"), encoding="utf-8"))["version"]
    except (OSError, ValueError, KeyError) as exc:
        return ["plugin.json: %s" % exc]
    changelog = open(os.path.join(root, "CHANGELOG.md"), encoding="utf-8").read()
    if not re.search(r"^## %s — " % re.escape(version), changelog, re.M):
        problems.append("plugin.json says %s, CHANGELOG.md has no '## %s — …' section" % (version, version))
    if tag and tag != "v" + version:
        problems.append("tag %s does not name plugin.json's version %s" % (tag, version))
    if tag:
        problems += notes_length(changelog, version)
    return problems


# Release notes are read in the update banner, so they stay short: a bold
# title and one sentence per change (see CLAUDE.md). Checked only for the
# release being made, so the older, longer sections do not block a push.
BULLET_WORDS = 30
OPENING_WORDS = 20


def notes_length(changelog, version):
    match = re.search(r"^## %s — .*?\n(.*?)(?=^## |\Z)" % re.escape(version), changelog, re.M | re.S)
    if not match:
        return []
    problems, items, current = [], [], None
    for line in match.group(1).splitlines():
        bullet = re.match(r"^\s*[-*]\s+(.*)$", line)
        if bullet:
            current = ["bullet", bullet.group(1)]
            items.append(current)
        elif not line.strip():
            current = None
        elif current is None:
            current = ["opening", line.strip()]
            items.append(current)
        else:
            current[1] += " " + line.strip()
    for kind, text in items:
        words = len(re.sub(r"[*`]", "", text).split())
        limit = BULLET_WORDS if kind == "bullet" else OPENING_WORDS
        if words > limit:
            problems.append("CHANGELOG %s: %s of %d words (at most %d): %s…" % (
                version, "a bullet" if kind == "bullet" else "the opening line", words, limit, text[:60]))
    return problems


def main(argv):
    tag, root = None, HERE
    if "--tag" in argv:
        tag = argv[argv.index("--tag") + 1]
    if "--root" in argv:
        root = os.path.abspath(argv[argv.index("--root") + 1])

    failed = []
    for problem in metadata(root, tag):
        print("FAIL release metadata: " + problem)
        failed.append("release metadata")
    if not failed:
        print("ok   release metadata")

    steps = ci_steps(root)
    if not steps:
        print("FAIL no checks found in .github/workflows/checks.yml")
        return 1
    for name, command in steps:
        started = time.monotonic()
        proc = subprocess.run(command, shell=True, cwd=root, capture_output=True, text=True)
        took = time.monotonic() - started
        if proc.returncode == 0:
            print("ok   %s (%.1fs)" % (name, took))
            continue
        failed.append(name)
        print("FAIL %s — %s" % (name, command))
        out = (proc.stdout + proc.stderr).strip().splitlines()
        errors = [l for l in out if re.match(r"^\s*(error|FAIL|Traceback)", l)] or out
        for line in errors[:15]:
            print("       " + line)
        if len(errors) > 15:
            print("       … %d more" % (len(errors) - 15))

    print()
    if failed:
        print("%d of %d checks failed: %s" % (len(failed), len(steps) + 1, ", ".join(failed)))
        return 1
    print("all %d checks passed" % (len(steps) + 1))
    _remember(root, tag)
    return 0


def _remember(root, tag):
    """Tell the pre-push hook this commit passed, when the tree is the
    commit: run before tagging, the push itself then waits for nothing."""
    try:
        dirty = subprocess.run(["git", "status", "--porcelain", "--untracked-files=no"], cwd=root,
                               capture_output=True, text=True, check=True).stdout.strip()
        if dirty:
            return
        commit = subprocess.run(["git", "rev-parse", "HEAD"], cwd=root, capture_output=True,
                                text=True, check=True).stdout.strip()
        gitdir = subprocess.run(["git", "rev-parse", "--git-common-dir"], cwd=root, capture_output=True,
                                text=True, check=True).stdout.strip()
        with open(os.path.join(root, gitdir, "release-checked"), "a") as fh:
            fh.write("%s %s\n" % (commit, tag or ""))
            if tag:
                fh.write("%s \n" % commit)
    except (OSError, subprocess.CalledProcessError):
        pass


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
