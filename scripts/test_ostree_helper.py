#!/usr/bin/env python3
"""Exercise the rpm-ostree helper without an atomic box.

rpm-ostree's output is the only thing the helper reads, so the transcripts
below are what the tests are: an install that layers two packages, an upgrade
whose progress bar is one line rewritten with carriage returns, a failure, and
the two paths that must never reach the daemon at all — a plan (it would ask
for a password) and a downgrade (it has no meaning on a deployment).

Run from anywhere:  python3 scripts/test_ostree_helper.py
"""
import io
import json
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ostree_helper as oh

# A staged run ends by reading the next deployment, which is tested last
real_pending = oh.pending
oh.pending = lambda: {"default": "next"}

INSTALL_OUTPUT = """\
Checking out tree 5a9f0e1... done
Enabled rpm-md repositories: fedora updates copr:copr.fedorainfracloud.org:yalter:niri
Updating metadata for 'updates'... done
Importing rpm-md... done
Resolving dependencies... done
Will download: 2 packages (1.6 MB)
Downloading from 'updates'... done
Importing packages... done
Checking out packages... done
Running pre scripts... done
Running post scripts... done
Writing rpmdb... done
Staging deployment... done
Freed: 20.0 MB (pkgcache branches: 0)
Added:
  htop-3.3.0-1.fc44.x86_64
  lsof-4.99.0-1.fc44.x86_64
Changes queued for next boot. Run "systemctl reboot" to start a reboot
"""

UPGRADE_OUTPUT = """\
Receiving metadata objects: 12/(estimating) 180.0 kB/s 1.4 MB\r\
Receiving objects: 45% (1234/2700) 12.4 MB/s 120.0 MB\r\
Receiving objects: 100% (2700/2700) 260.0 MB
Staging deployment... done
Upgraded:
  kernel 6.14.0-1.fc44 -> 6.15.0-1.fc44
  vim-minimal 9.1-1.fc44 -> 9.1-2.fc44
Changes queued for next boot. Run "systemctl reboot" to start a reboot
"""

FAIL_OUTPUT = """\
Checking out tree 5a9f0e1... done
Resolving dependencies... done
error: Package/capability 'nosuchpkg' not found
"""


class FakeProcess:
    def __init__(self, text, code):
        self.stdout = io.StringIO(text)
        self._code = code

    def wait(self):
        return self._code


def capture(output, code, action, specs, dry_run=False):
    events = []
    oh.emit = lambda obj: events.append(obj)
    oh.shutil.which = lambda name: "/usr/bin/" + name
    oh.subprocess.Popen = lambda *a, **k: FakeProcess(output, code)
    exit_code = oh.run(action, specs, dry_run)
    return exit_code, events


def kinds(events):
    return [e["event"] for e in events]


def check(label, condition, detail=""):
    print(("  ok   " if condition else "  FAIL ") + label + (("  " + detail) if not condition else ""))
    return condition


ok = True

print("install (layering two packages)")
code, events = capture(INSTALL_OUTPUT, 0, "install", ["htop"])
ok &= check("exit 0", code == 0, str(code))
ok &= check("ends in done", kinds(events)[-1] == "done")
ok &= check("done ok", events[-1]["ok"] is True)
ok &= check("staged reported", events[-1].get("staged") is True, json.dumps(events[-1]))
plan = next((e for e in events if e["event"] == "plan"), None)
ok &= check("plan emitted", plan is not None)
ok &= check("plan size parsed (1.6 MB)", plan and plan["totalDownloadBytes"] == 1600000,
            plan and str(plan["totalDownloadBytes"]))
ok &= check("download phase seen", any(e["event"] == "op-start" and e["phase"] == "download" for e in events))
ok &= check("install phase seen", any(e["event"] == "op-start" and e["phase"] == "install" for e in events))
ok &= check("status/repos seen", any(e["event"] == "status" for e in events))

print("summary parsing")
ops = oh.parse_summary(INSTALL_OUTPUT.splitlines())
ok &= check("two ops from Added block", len(ops) == 2, str(ops))
ok &= check("name/evr split", ops and ops[0] == {"name": "htop", "evr": "3.3.0-1.fc44",
                                                 "action": "Install", "downloadBytes": 0,
                                                 "installBytes": 0}, str(ops[:1]))
ops = oh.parse_summary(UPGRADE_OUTPUT.splitlines())
ok &= check("arrow form parsed", [o["name"] for o in ops] == ["kernel", "vim-minimal"], str(ops))
ok &= check("arrow takes the new evr", ops and ops[0]["evr"] == "6.15.0-1.fc44", str(ops[:1]))
ok &= check("arrow action is Upgrade", ops and ops[0]["action"] == "Upgrade")

print("upgrade (whole deployment, \\r progress)")
code, events = capture(UPGRADE_OUTPUT, 0, "upgrade", ["kernel", "vim-minimal"])
ok &= check("exit 0", code == 0)
ok &= check("warns that packages cannot be chosen",
            any(e["event"] == "warning" for e in events))
percents = [e["percent"] for e in events if e["event"] == "progress"]
ok &= check("percent from \\r-rewritten line", 45 in percents, str(percents))
ok &= check("staged reported", events[-1].get("staged") is True)

print("failure")
code, events = capture(FAIL_OUTPUT, 1, "install", ["nosuchpkg"])
ok &= check("exit 1", code == 1)
ok &= check("error carries rpm-ostree's words",
            any(e["event"] == "error" and "not found" in e["message"] for e in events),
            json.dumps([e for e in events if e["event"] == "error"]))
ok &= check("done ok false", events[-1]["ok"] is False)
ok &= check("failed lists the spec", events[-1]["failed"] == ["nosuchpkg"])

print("plan (must not run rpm-ostree)")
def explode(*a, **k):
    raise AssertionError("plan ran rpm-ostree, which would ask for a password")
oh.subprocess.Popen = explode
events = []
oh.emit = lambda obj: events.append(obj)
code = oh.run("install", ["htop"], dry_run=True)
ok &= check("exit 0", code == 0)
ok &= check("plan emitted from the specs",
            any(e["event"] == "plan" and e["ops"] and e["ops"][0]["name"] == "htop" for e in events))
ok &= check("warns that sizes are unknown", any(e["event"] == "warning" for e in events))
ok &= check("ends in done ok", events[-1]["event"] == "done" and events[-1]["ok"] is True)

print("waits for another rpm-ostree transaction")
answers = [("error: Transaction in progress: upgrade --check\n You can cancel the current transaction with `rpm-ostree cancel`", 1),
           ("Staging deployment... done", 0)]
real_command, oh.BUSY_WAIT = oh.run_command, 0
def answer(argv, reporter):
    text, code = answers.pop(0)
    for line in text.split("\n"):
        reporter.line(line)
    return code
oh.run_command = answer
events = []
oh.emit = lambda obj: events.append(obj)
ok &= check("and then goes ahead", oh.run("upgrade", ["x"]) == 0 and not answers and events[-1]["staged"] is True
            and not any(e["event"] == "error" for e in events), json.dumps(events))
answers = [("No change.", 0)]
events = []
ok &= check("removing what came with the image is refused", oh.run("remove", ["bash"]) == 1
            and events[-1]["ok"] is False and any(oh.IN_IMAGE == e.get("message") for e in events))
oh.run_command = real_command

print("downgrade is refused, not guessed")
events = []
oh.emit = lambda obj: events.append(obj)
code = oh.run("downgrade", ["htop"], False)
ok &= check("exit 1", code == 1)
ok &= check("says why", any(e["event"] == "error" and "rollback" in e["message"] for e in events))

print("what the next boot changes")
IMAGE = "fedora:fedora/45/x86_64/silverblue"
NOW = {"id": "f-aaa.0", "checksum": "aaa", "version": "45.1", "origin": IMAGE, "booted": True}
NEXT = {"id": "f-bbb.0", "checksum": "bbb", "version": "45.2", "origin": IMAGE, "booted": False, "staged": True}
DIFF = {"pkgdiff": [["htop", 0, {"NewPackage": ["htop", "3-1", "x86_64"]}],
                    ["nano", 1, {"PreviousPackage": ["nano", "8-1", "x86_64"]}],
                    ["vim", 2, {"PreviousPackage": ["vim", "1-1", "x86_64"], "NewPackage": ["vim", "2-1", "x86_64"]}]]}
listed = [NEXT, NOW]
oh._query = lambda *args: {"deployments": listed} if args[0] == "status" else DIFF
found = real_pending()
ok &= check("names the image as the update list does", found["changes"][IMAGE] == {"action": "upgrade", "versions": ["45.2"]})
ok &= check("and every package", {n: c["action"] for n, c in found["changes"].items() if n != IMAGE}
            == {"htop": "install", "nano": "remove", "vim": "upgrade"}, json.dumps(found))
ok &= check("identifies and labels the deployment", (found["default"], found["label"]) == ("f-bbb.0", "45.2"))
listed = [dict(NEXT, version="45.1"), NOW]
ok &= check("a layered package is not an image update", IMAGE not in real_pending()["changes"])
full, DIFF = DIFF, {"pkgdiff": []}
ok &= check("nor is one that was added and taken off again", real_pending() == {})
DIFF = full
listed = [NOW, NEXT]
ok &= check("nothing pending once the running one is next again", real_pending() == {})

print("a container image is looked up in its registry")
from types import SimpleNamespace
BLUEFIN = "ghcr.io/ublue-os/bluefin:stable"
for prefix in ("ostree-unverified-registry:", "ostree-image-signed:docker://", "ostree-unverified-image:docker://",
               "ostree-remote-registry:fedora:", "ostree-remote-image:fedora:docker://"):
    ok &= check(prefix, oh.registry_image({"container-image-reference": prefix + BLUEFIN}) == BLUEFIN)
NOW = {"id": "a.0", "checksum": "aaa", "version": "45.1", "booted": True, "container-image-reference-digest": "sha256:old",
       "container-image-reference": "ostree-image-signed:docker://" + BLUEFIN}
NEXT = dict(NOW, id="b.0", checksum="bbb", booted=False, **{"container-image-reference-digest": "sha256:new"})
oh.subprocess.run = lambda *a, **k: SimpleNamespace(returncode=0, stderr="", stdout=json.dumps(
    {"Digest": "sha256:new", "Labels": {"org.opencontainers.image.version": "45.2"}}))
listed = [NOW]
ok &= check("a newer one is an update", oh.updates() == [{"name": BLUEFIN, "repo": "ostree", "backend": "rpm-ostree",
                                                       "fromVersion": "45.1", "toVersion": "45.2"}])
listed = [NEXT, NOW]
ok &= check("not once it is staged", oh.updates() == [])
ok &= check("a rebuild with the same version is pending", real_pending()["changes"][BLUEFIN]["versions"] == ["45.1"])
listed = [dict(NOW, **{"container-image-reference": None, "origin": IMAGE})]
ok &= check("a classic image is left to the daemon", oh.updates() == [])
events = []
oh.emit = lambda obj: events.append(obj)
reporter = oh.Reporter([BLUEFIN])
for text in ("ostree chunk layers needed: 2 (3.0 MB)", "custom layers needed: 1 (1.0 MB)",
             "[1/3] Fetching ostree chunk e9999e91bc64361f14a (2.0 MB)...done", "[2/3] Fetching layer ad86f09c730a9c3fd69 (1.0 MB)...done",
             "Checking out tree 5a9f0e1... done"):
    reporter.line(text)
ok &= check("layers give a size and a percentage", [e["totalDownloadBytes"] for e in events if e["event"] == "plan"] == [4000000]
            and [e["percent"] for e in events if e["event"] == "progress"] == [50, 75]
            and [e["totalTransferred"] for e in events if e["event"] == "progress"] == [2000000, 3000000], json.dumps(events))
ok &= check("after the last layer it installs", events[-1]["event"] == "op-start" and events[-1]["phase"] == "install")

print()
print("ALL OK" if ok else "FAILURES")
sys.exit(0 if ok else 1)
