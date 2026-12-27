"""Leap snapshot state for the Zypper helper. No snapshots are mounted or modified here."""
import json
import os
import re
import stat
import subprocess
import tempfile
from collections import defaultdict
from typing import NamedTuple


# Keep the reboot notice across shell restarts, not across boots. This file
# describes the last verified result; it never selects a transaction base.
RECEIPT = "/run/dux-software-depot-zypper.json"
SNAPSHOT = re.compile(r"/\.snapshots/([1-9][0-9]*)/snapshot(?:/|$)")


class State(NamedTuple):
    active: str
    default: str


def _query(*args):
    result = subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True, text=True,
                            errors="replace", timeout=30, env={**os.environ, "LC_ALL": "C"})
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or f"Cannot query {args[0]}")
    return result.stdout.strip()


def _number(text):
    match = SNAPSHOT.search(text)
    if not match:
        raise RuntimeError("Cannot identify the root Btrfs snapshot")
    return match[1]


def active_snapshot():
    # After `transactional-update apply`, /usr can be newer than /. Snapper's
    # active flag then describes the booted snapshot, not the current RPMs.
    return _number(_query("findmnt", "--target", "/usr", "--raw", "--noheadings", "--output", "FSROOT",
                          "--first-only", "--direction", "backward", "--types", "btrfs"))


def default_snapshot():
    return _number(_query("btrfs", "subvolume", "get-default", "/"))


def state():
    return State(active_snapshot(), default_snapshot())


def receipt():
    try:
        fd = os.open(RECEIPT, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return {}
    with os.fdopen(fd) as stream:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != 0 or info.st_mode & 0o022:
            raise RuntimeError("Unsafe snapshot receipt")
        data = json.load(stream)
        if not isinstance(data, dict):
            raise RuntimeError("Invalid snapshot receipt")
        return data


def pending():
    """Unprivileged UI hint, never a source of authority for a write."""
    data = receipt()
    if not data or data.get("active") != active_snapshot():
        return {}
    try:
        if data.get("default") != default_snapshot():
            return {}
    except (RuntimeError, OSError, subprocess.SubprocessError):
        # Btrfs can restrict get-default to root. The privileged helper always
        # checks both IDs, even if the UI can only show our last known result.
        pass
    return data


def inventory(snapshot=None):
    """Read all versions, including multiversion kernels. Absence is meaningful for removals."""
    args = ["rpm"]
    if snapshot is not None:
        if not re.fullmatch(r"[1-9][0-9]*", snapshot):
            raise ValueError("Invalid snapshot number")
        args.extend(["--root", f"/.snapshots/{snapshot}/snapshot"])
    rows = _query(*args, "-qa", "--qf", "%{NAME}\t%{EVR}\\n")
    packages = defaultdict(list)
    for row in rows.splitlines():
        name, version = row.split("\t", 1)
        packages[name].append(version)
    if not packages:
        raise RuntimeError("Cannot verify the RPM database")
    return {name: sorted(versions) for name, versions in packages.items()}


def record(after, running, staged):
    # Compare against the running root, not the previous pending snapshot.
    # This preserves A after adding B, and cancels A if it was then removed.
    changes = {}
    for name in running.keys() | staged.keys():
        if running.get(name) != staged.get(name):
            action = "remove" if name not in staged else "install" if name not in running else "upgrade"
            changes[name] = {"action": action, "versions": staged.get(name, [])}
    data = {"active": after.active, "default": after.default, "changes": changes}
    with tempfile.NamedTemporaryFile(mode="w", dir=os.path.dirname(RECEIPT), delete=False) as stream:
        try:
            json.dump(data, stream)
            stream.flush()
            os.fchmod(stream.fileno(), 0o644)
            os.replace(stream.name, RECEIPT)
        except BaseException:
            os.unlink(stream.name)
            raise
    return data
