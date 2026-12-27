#!/usr/bin/env python3
"""One Dux transaction interface for live and transactional Leap 16.1.

    zypper_helper.py selftest | pending
    zypper_helper.py [plan] --mode=live|transactional install|remove|upgrade|sysupgrade NAME...

Only sysupgrade requests the whole system. Its names identify the displayed
updates for verification; an empty selection can never become an upgrade.
"""
import collections
import json
import os
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

import outlive
import pkg_backend
import transactional_update as snapshots
import zypper_backend as zypp


ACTIONS = {"install": "install", "remove": "remove", "upgrade": "update", "sysupgrade": "update"}
SUCCESS = (0, 102, 103)  # 102: reboot; 103: restart package management
TU = "/usr/sbin/transactional-update"
PROBLEM = re.compile(r"^(error|problem|nothing provides|no provider)\b|\b(failed|not found|is locked)\b", re.I)


def emit(event, **fields):
    outlive.emit({"event": event, **fields})


def check_mode(expected=None):
    info = pkg_backend.system_info()
    if not info.get("zyppWrites") or (expected is not None and info["mode"] != expected):
        raise RuntimeError("Cannot confirm the selected Leap 16.1 package manager and root filesystem mode")


def validate(action, names):
    if action not in ACTIONS or not names:
        raise ValueError("Select an operation and at least one package")
    for name in names:
        if not zypp.PACKAGE.fullmatch(name) or name.endswith(".rpm"):
            raise ValueError(f"Invalid package name: {name!r}")


def command(mode, action, names, *, preview=False):
    validate(action, names)
    selected = action != "sysupgrade"
    if mode == "transactional" and not preview:
        # Let transactional-update select the current default under its lock.
        # A snapshot number read here could be stale after a timer run.
        args = [TU, "--non-interactive", "--drop-if-no-change", "--continue"]
        # No package command means use the configured UPDATE_METHOD.
        if selected:
            args += ["pkg", ACTIONS[action]]
    elif mode == "live" or (mode == "transactional" and preview and selected):
        args = ["zypper", "--non-interactive", "--xmlout"]
        if preview:
            args.append("--no-refresh")
        args.append(ACTIONS[action])
        if preview:
            args.append("--dry-run")
    else:
        raise ValueError("Cannot use this package manager mode")
    return args + (["--", *names] if selected else [])


def plan_fields(summary):
    ops = []
    for group in summary:
        if not group.tag.startswith("to-"):
            continue
        action = group.tag.split("-")[1].capitalize()
        for item in group.findall("solvable"):
            name = item.get("name", "")
            if item.get("type", item.get("kind", "package")) != "package" or not name:
                continue
            ops.append({"name": name, "action": action, "evr": item.get("edition", ""),
                        "fromEvr": item.get("edition-old", ""), "downloadBytes": 0, "installBytes": 0})
    if not ops and summary.get("packages-to-change") != "0":
        raise RuntimeError("Zypper did not report the packages in this transaction")
    return {"ops": ops, "totalDownloadBytes": int(summary.get("download-size", 0)),
            "installDeltaBytes": int(summary.get("space-usage-diff", 0))}


def preview(mode, action, names):
    try:
        if mode == "transactional":
            # Never open a snapshot to get a preview. The running database is
            # not the solver's input when continuing a pending transaction.
            if action == "sysupgrade":
                raise RuntimeError("The update method is selected inside transactional-update")
            current = snapshots.state()
            if current.active != current.default:
                raise RuntimeError("The pending snapshot differs from the running system")
        result = subprocess.run(command(mode, action, names, preview=True), stdin=subprocess.DEVNULL,
                                capture_output=True, text=True, errors="replace", timeout=60)
        xml = ET.fromstring(result.stdout)
        summary = xml.find("install-summary")
        if result.returncode or summary is None:
            raise RuntimeError(xml.findtext("message[@type='error']") or result.stderr.strip()
                               or "Zypper did not provide a cached preview")
        emit("plan", **plan_fields(summary))
        return {}
    except (OSError, RuntimeError, subprocess.SubprocessError, ET.ParseError, ValueError) as error:
        emit("warning", message=f"Preview unavailable: {error}")
        return {"previewUnavailable": True}


def verify_request(action, names, installed):
    if action not in ("install", "remove"):
        return
    failed = [name for name in names if (name in installed) != (action == "install")]
    if failed:
        raise RuntimeError("RPM verification failed: " + ", ".join(failed))


def live(action, names):
    parser = ET.XMLPullParser(events=("end",))
    errors = []
    summary = None
    plan = None
    total = completed = percent = 0
    # Drain output even if a scriptlet breaks the XML. Never interrupt rpm
    # or repeat a transaction just because its progress stream was invalid.
    # Our own stderr is a pipe to the window, which can go away before Zypper
    # is done. Writing into it then would end Zypper mid-transaction.
    with tempfile.TemporaryFile(mode="w+", errors="replace") as stderr, \
            subprocess.Popen(command("live", action, names), stdin=subprocess.DEVNULL, stderr=stderr,
                             stdout=subprocess.PIPE, text=True, errors="replace") as proc:
        for line in proc.stdout:
            if parser is None:
                continue
            try:
                parser.feed(line)
                for _, node in parser.read_events():
                    if node.tag == "message" and node.get("type") == "error":
                        errors.append(node.text or "")
                    elif node.tag == "install-summary":
                        summary = node
                        plan = plan_fields(node)
                        emit("plan", **plan)
                        total = int(node.get("packages-to-change", len(plan["ops"])))
                        if total:
                            emit("transaction", percent=0)
                    elif node.tag == "progress":
                        # The name is a translated description, not an RPM name.
                        if total and node.get("id") in ("install-resolvable", "remove-resolvable"):
                            if node.get("done") in ("true", "1"):
                                completed += 1
                            current = min(99, 100 * completed // total)
                            if current > percent:
                                percent = current
                                emit("transaction", percent=percent)
                        node.clear()
                    elif node.tag == "download":
                        node.clear()
            except (ET.ParseError, ValueError, RuntimeError) as error:
                emit("warning", message=f"Incomplete Zypper progress: {error}")
                parser = None
        code = proc.wait()
        stderr.seek(0)
        said = stderr.read().strip()
    if code not in SUCCESS or errors:
        detail = {7: "Package management is locked. Wait for the other transaction to finish.",
                  106: "Zypper skipped unavailable repositories. Check for incomplete updates.",
                  107: "An RPM script failed. Check the installed packages."}
        raise RuntimeError(" · ".join(errors[-3:]) or detail.get(code) or said[-500:]
                           or f"Zypper exited with code {code}")
    if action in ("install", "remove"):
        verify_request(action, names, snapshots.inventory())
    if total:
        emit("transaction", percent=100)
    if code == 103:
        emit("warning", message="Restart package management and check for more updates")
    return {"nothingToDo": plan is not None and not plan["ops"],
            "needsReboot": code == 102 or (summary is not None and summary.get("need-reboot") in ("true", "1"))}


def staged(action, names):
    args = command("transactional", action, names)
    log = collections.deque(maxlen=8)
    problems = collections.deque(maxlen=3)
    created = None
    before = snapshots.state()
    with subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          text=True, errors="replace") as proc:
        for line in proc.stdout:
            text = line.strip()
            if text:
                log.append(text)
                # What went wrong comes before a page of snapshot cleanup
                if PROBLEM.search(text):
                    problems.append(text)
            # tukit open prints this ID. Do not infer it from the largest
            # snapshot number or attribute another updater's default to us.
            match = re.fullmatch(r"ID: ([1-9][0-9]*)", text)
            if match and created is None:
                created = match[1]
                emit("transaction", percent=0)
        code = proc.wait()
    if code:
        raise RuntimeError(" · ".join(problems or log) or f"transactional-update exited with code {code}")
    after = snapshots.state()
    if before == after:
        if action in ("install", "remove"):
            verify_request(action, names, snapshots.inventory(before.default))
        return {"nothingToDo": True}
    if after.active != before.active or after.default != created or created == before.active:
        raise RuntimeError("Cannot confirm which snapshot is pending. Check the default snapshot before continuing.")
    try:
        running = snapshots.inventory()
        target = snapshots.inventory(created)
        verify_request(action, names, target)
        if snapshots.state() != after:
            raise RuntimeError("The default snapshot changed during verification")
        data = snapshots.record(after, running, target)
    except (RuntimeError, ValueError, OSError, subprocess.SubprocessError) as error:
        raise RuntimeError(f"Check snapshot {created} before reboot. Cannot verify the pending changes: {error}") from error
    emit("transaction", percent=100)
    return {"staged": True, "pending": data}


def run(args):
    if args == ["selftest"]:
        check_mode()
        return {}
    planning = args[:1] == ["plan"]
    if planning:
        args = args[1:]
    if len(args) < 3 or args[0] not in ("--mode=live", "--mode=transactional"):
        raise ValueError("Expected --mode=live or --mode=transactional, an action and package names")
    mode, action, names = args[0].split("=")[1], args[1], args[2:]
    validate(action, names)
    check_mode(mode)
    if planning:
        return preview(mode, action, names)
    if os.geteuid() != 0:
        raise RuntimeError("Package changes require authorization")
    outlive.the_caller()
    emit("status", message="repos")
    return staged(action, names) if mode == "transactional" else live(action, names)


def main(args):
    if args == ["pending"]:
        try:
            print(json.dumps(snapshots.pending()))
        except (RuntimeError, ValueError, OSError, subprocess.SubprocessError):
            print("{}")
        return 0
    try:
        fields = run(args)
    except (RuntimeError, ValueError, OSError, subprocess.SubprocessError) as error:
        emit("error", message=str(error))
        emit("done", ok=False, failed=[])
        return 1
    emit("done", ok=True, failed=[], **fields)
    return 0


if __name__ == "__main__":
    os.environ.update(PATH="/usr/sbin:/usr/bin:/sbin:/bin", LC_ALL="C", ZYPPER_USE_TRANSACTIONAL_WRAPPER="0")
    sys.exit(main(sys.argv[1:]))
