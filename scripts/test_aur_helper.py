#!/usr/bin/env python3
"""Checks scripts/aur_helper.py against stub paru and yay, with neither installed.

What matters: the flags that keep paru/yay from waiting on a terminal, the
sudo stand-in, the events the engine reads, and a refused polkit prompt
being told apart from a failed build.
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
HELPER = os.path.join(HERE, "aur_helper.py")

# Recorded from paru 2.2.0 under LC_ALL=C: makepkg names a package several
# times per build, and the helper must report it once
STUB = """#!/bin/sh
# builtins only: PATH holds nothing but the stubs
printf '%s\\n' "$0 $*" > "$ARGV_LOG"
printf '%s\\n' "${DSD_AUR_USE_SUDO:-}" > "$ARGV_LOG.sudo"
echo ':: Resolving dependencies...'
[ "$MODE" = wait ] && echo ':: Pacman is currently in use, please wait...'
echo '==> Making package: foo-git r1.abc-1 (Tue Nov 10 15:12:04 2026)'
echo '==> Making package: foo-git r1.abc-1 (Tue Nov 10 15:12:04 2026)'
echo '==> Making package: bar 2-1 (Tue Nov 10 15:12:06 2026)'
case "$MODE" in
  fail) echo 'error: failed to build bar' >&2; exit 1 ;;
  refused) echo 'Error executing command as another user: Request dismissed' >&2; exit 1 ;;
esac
exit 0
"""

failures = []
# What the last run handed aur_sudo.sh: DSD_AUR_USE_SUDO as paru saw it
LAST = {}


def check(cond, what):
    if not cond:
        failures.append(what)


def fake_proc(root, shape):
    """A /proc with a bystander, and, for "busy", paru removing a package
    from another terminal — the case that held a run for two hours."""
    def proc(pid, comm, argv):
        os.makedirs(os.path.join(root, str(pid)))
        with open(os.path.join(root, str(pid), "comm"), "w") as fh:
            fh.write(comm + "\n")
        with open(os.path.join(root, str(pid), "cmdline"), "wb") as fh:
            fh.write(b"\0".join(w.encode() for w in argv) + b"\0")
        with open(os.path.join(root, str(pid), "status"), "w") as fh:
            fh.write("Name:\t%s\nPPid:\t1\n" % comm)
    proc(4242, "sleep", ["sleep", "60"])
    if shape == "busy":
        proc(4343, "paru", ["paru", "-Rns", "thunderbird"])
    return root


def run(tools, names, mode="", extra=(), lock=None):
    with tempfile.TemporaryDirectory() as tmp:
        bindir = os.path.join(tmp, "bin")
        os.mkdir(bindir)
        for tool in tools:
            path = os.path.join(bindir, tool)
            with open(path, "w") as f:
                f.write(STUB)
            os.chmod(path, 0o755)
        log = os.path.join(tmp, "argv")
        # The stubs' directory only: with /usr/bin on PATH a machine that has
        # the real paru would run it, and really build and install the target
        env = {"PATH": bindir, "ARGV_LOG": log, "MODE": mode}
        # Never the real database directory or /proc: a real pacman running
        # on the machine would change what the helper sees
        dbpath = os.path.join(tmp, "db")
        os.mkdir(dbpath)
        env["DSD_PACMAN_DBPATH"] = dbpath
        # "wait": paru reports the lock; the holder is a paru in another terminal
        env["DSD_PROC"] = fake_proc(os.path.join(tmp, "proc"), "busy" if mode == "wait" else lock)
        if lock:
            open(os.path.join(dbpath, "db.lck"), "w").close()
        proc = subprocess.run([sys.executable, "-I", HELPER] + list(extra) + names,
                              capture_output=True, text=True, env=env, cwd=tmp, timeout=30)
        events = [json.loads(l) for l in proc.stdout.splitlines() if l.strip()]
        argv = open(log).read().split() if os.path.exists(log) else []
        LAST["use_sudo"] = open(log + ".sudo").read().strip() if os.path.exists(log + ".sudo") else None
        return proc.returncode, events, argv


# paru: menus answered, no sudo loop, one install at the end, polkit as sudo
code, events, argv = run(["paru", "yay"], ["foo-git", "bar"])
check(code == 0, "paru success exits 0")
check(os.path.basename(argv[0]) == "paru", "paru is preferred over yay")
for flag in ("-S", "--skipreview", "--nosudoloop", "--batchinstall", "--noconfirm"):
    check(flag in argv, "paru gets " + flag)
check("--rebuild" not in argv, "a package built earlier is reused, not rebuilt")
check("-Sy" not in argv, "no refresh: the full official upgrade before it did that")
check(argv[argv.index("--sudo") + 1].endswith("aur_sudo.sh"), "sudo is replaced by aur_sudo.sh")
check(argv[-2:] == ["foo-git", "bar"], "the packages are passed as targets")
check(LAST["use_sudo"] == "", "without --use-sudo, aur_sudo.sh is told not to use sudo")
kinds = [(e["event"], e.get("name")) for e in events]
check(kinds == [("op-start", "foo-git"), ("op-done", "foo-git"), ("op-start", "bar"),
                ("op-done", "bar"), ("output", None), ("done", None)], "paru events: %r" % kinds)
check(events[-1] == {"event": "done", "ok": True, "failed": []}, "done reports success")
check("Making package: bar" in events[-2]["text"], "the output tail is passed on even on success")

# yay: its own menu answers, and no paru-only flags
code, events, argv = run(["yay"], ["bar"])
check(os.path.basename(argv[0]) == "yay", "yay is used when paru is missing")
for flag in ("--answerclean", "--answerdiff", "--answeredit"):
    check(flag in argv and argv[argv.index(flag) + 1] == "None", "yay gets %s None" % flag)
check("--nosudoloop" not in argv and "--skipreview" not in argv, "yay gets no paru-only flags")

# A failed build: the error carries the output, the packages are failed
code, events, _ = run(["paru"], ["foo-git", "bar"], mode="fail")
check(code == 1, "a failed build exits 1")
err = [e for e in events if e["event"] == "error"]
check(len(err) == 1 and "failed to build bar" in err[0]["message"] and err[0]["refused"] is False,
      "a failed build is an error with paru's words, not a refusal")
check(events[-1] == {"event": "done", "ok": False, "failed": ["foo-git", "bar"]}, "done names the packages")
check(("op-done", "bar") not in [(e["event"], e.get("name")) for e in events],
      "an unfinished build is not reported done")

# A dismissed polkit prompt is a refusal
_, events, _ = run(["paru"], ["bar"], mode="refused")
err = [e for e in events if e["event"] == "error"]
check(len(err) == 1 and err[0]["refused"] is True, "a dismissed prompt is reported as refused")


# pacman's lock: paru waits on it forever, so the helper does not start it
code, events, argv = run(["paru"], ["bar"], lock="busy")
check(code == 1 and argv == [], "a lock another package manager holds: paru is not started")
err = [e for e in events if e["event"] == "error"]
check(len(err) == 1 and err[0].get("busy") == "pid 4343 (paru -Rns thunderbird)"
      and events[-1] == {"event": "done", "ok": False, "failed": ["bar"]},
      "and the error names it: %r" % events)
code, events, argv = run(["paru"], ["bar"], lock="stale")
err = [e for e in events if e["event"] == "error"]
check(code == 1 and argv == [] and len(err) == 1 and err[0].get("stale") is True,
      "a lock nothing holds: paru is not started, and the lock is said to be stale: %r" % events)
# A lock taken while paru runs: what it waits for is said, before the build
code, events, argv = run(["paru"], ["foo-git"], mode="wait")
kinds = [e["event"] for e in events]
check(code == 0 and kinds[0] == "status" and events[0] == {"event": "status", "message": "waiting-lock",
                                                           "holder": "pid 4343 (paru -Rns thunderbird)"}
      and kinds[1] == "op-start", "paru waiting for the lock is a status naming the holder: %r" % events)

# Neither helper installed: said inside the protocol
code, events, _ = run([], ["bar"])
check(code == 1 and events[0]["event"] == "error" and events[-1]["failed"] == ["bar"],
      "no paru or yay is an error event, then done")

# "Authorise with sudo" on: aur_sudo.sh is told it may use sudo
code, _, argv = run(["paru"], ["foo-git"], extra=["--use-sudo"])
check(code == 0 and LAST["use_sudo"] == "1", "--use-sudo reaches aur_sudo.sh")
check("--use-sudo" not in argv, "--use-sudo is the helper's, not paru's")

# Nothing to do
code, events, _ = run(["paru"], [])
check(code == 0 and events == [{"event": "done", "ok": True, "failed": []}], "no names is a clean no-op")

# Who runs a privileged command: sudo, when it would run *that* command
# without a password (a sudoers line for pacman alone is enough), otherwise
# pkexec. aur_sudo.sh and Backend.privileged() must agree on it.
import re  # noqa: E402

src = open(os.path.join(os.path.dirname(HERE), "Backend.qml"), encoding="utf-8").read()
body = src[src.index("function privileged(words)"):]
body = body[body.index('["sh", "-c", '):body.index(', "sh", sudoCheck]')]
privileged = json.loads(re.findall(r'"((?:[^"\\]|\\.)*)"', body)[2].join('""'))
with tempfile.TemporaryDirectory() as tmp:
    bindir = os.path.join(tmp, "bin")
    os.mkdir(bindir)
    log = os.path.join(tmp, "log")
    # This sudo lets pacman run without a password, and nothing else
    # -V: classic sudo, unless $SUDO_RS stands in for sudo-rs, which answers
    # -l for every command a rule allows and needs NOPASSWD in the listing
    stubs = {"sudo": 'case "$*" in -V) [ -n "$SUDO_RS" ] && echo "sudo-rs 0.2.13" || echo "Sudo version 1.9.17"; exit 0;;\n'
                     '"-n -l") echo "    (root) $SUDO_RS"; exit 0;;\n'
                     '"-n -l "*) [ -n "$SUDO_RS" ] && exit 0;; "-n true") exit 1;; esac\n'
                     'echo "sudo $*" >> "$LOG"\necho "$PATH" > "$LOG.path"\n'
                     'case "$*" in "-n -l pacman "*|"-n pacman "*) exit 0;; *) exit 1;; esac\n',
             "pkexec": 'echo "pkexec $*" >> "$LOG"\n'}
    for name, text in stubs.items():
        with open(os.path.join(bindir, name), "w") as fh:
            fh.write("#!/bin/sh\n" + text)
        os.chmod(os.path.join(bindir, name), 0o755)

    def ran(argv, env_extra=None):
        open(log, "w").close()
        env = {"PATH": bindir, "LOG": log}
        env.update(env_extra or {})
        proc = subprocess.run(argv, capture_output=True, text=True, env=env)
        return [l for l in open(log).read().splitlines() if not l.startswith("sudo -n -l ")], proc.stderr

    # aur_sudo.sh finds sudo and pkexec on this PATH; anything but the
    # stand-ins is the real thing, which would run (or ask to run) for real
    for tool in ("sudo", "pkexec"):
        if shutil.which(tool, path=bindir) != os.path.join(bindir, tool):
            raise SystemExit("refusing to run: %s is not the stand-in" % tool)
    sudo_sh = os.path.join(HERE, "aur_sudo.sh")
    pacman_u = ["pacman", "--upgrade", "--noconfirm", "--", "/nonexistent/dsd-test.pkg.tar.zst"]
    use_sudo = {"DSD_AUR_USE_SUDO": "1"}
    got, err = ran(["/bin/sh", sudo_sh] + pacman_u, use_sudo)
    check(got == ["sudo -n " + " ".join(pacman_u)] and err == "", "aur_sudo.sh: a rule for pacman alone is enough: %r" % got)
    check(open(log + ".path").read().strip() == "/usr/local/sbin:/usr/local/bin:/usr/bin",
          "aur_sudo.sh: sudo, and the pacman it runs, get the system's PATH")
    got, _ = ran(["/bin/sh", sudo_sh, "/usr/bin/true", "dsd-test"], use_sudo)
    check(got == ["pkexec /usr/bin/true dsd-test"], "aur_sudo.sh: what the rule does not cover goes to polkit: %r" % got)
    # "Authorise with sudo" off: polkit, and sudo is not even asked
    open(log, "w").close()
    subprocess.run(["/bin/sh", sudo_sh] + pacman_u, capture_output=True, env={"PATH": bindir, "LOG": log})
    said = open(log).read().splitlines()
    check(said == ["pkexec " + " ".join(pacman_u)], "aur_sudo.sh: without the setting, polkit and no sudo at all: %r" % said)
    sudo_ok = os.path.join(HERE, "sudo_ok.sh")
    got, err = ran(["/bin/sh", "-c", privileged, "sh", sudo_ok] + pacman_u)
    check(got == ["sudo -n " + " ".join(pacman_u)] and err == "", "privileged(): sudo for a command it allows: %r" % got)
    helper_cmd = ["/usr/bin/python3", "/x/pacman_helper.py", "upgrade", "glibc"]
    got, _ = ran(["/bin/sh", "-c", privileged, "sh", sudo_ok] + helper_cmd)
    check(got == ["pkexec " + " ".join(helper_cmd)],
          "privileged(): pkexec for one it does not, never a failed sudo: %r" % got)

    # sudo-rs (#56): `-n -l` says yes to whatever a rule allows, password or
    # not, so only a NOPASSWD rule for the command, or for ALL, means sudo
    rs_ask = {"SUDO_RS": "ALL"}
    got, _ = ran(["/bin/sh", "-c", privileged, "sh", sudo_ok] + pacman_u, rs_ask)
    check(got == ["pkexec " + " ".join(pacman_u)], "sudo-rs, a rule that asks: pkexec, never a failed sudo: %r" % got)
    got, _ = ran(["/bin/sh", sudo_sh] + pacman_u, dict(rs_ask, **use_sudo))
    check(got == ["pkexec " + " ".join(pacman_u)], "sudo-rs, a rule that asks: aur_sudo.sh takes polkit: %r" % got)
    rs_pacman = {"SUDO_RS": "NOPASSWD: /usr/bin/pacman"}
    got, _ = ran(["/bin/sh", "-c", privileged, "sh", sudo_ok] + pacman_u, rs_pacman)
    check(got == ["sudo -n " + " ".join(pacman_u)], "sudo-rs, NOPASSWD for pacman: sudo for pacman: %r" % got)
    got, _ = ran(["/bin/sh", "-c", privileged, "sh", sudo_ok] + helper_cmd, rs_pacman)
    check(got == ["pkexec " + " ".join(helper_cmd)], "sudo-rs, NOPASSWD for pacman only: pkexec for the helper: %r" % got)
    got, _ = ran(["/bin/sh", "-c", privileged, "sh", sudo_ok] + helper_cmd, {"SUDO_RS": "NOPASSWD: ALL"})
    check(got == ["sudo -n " + " ".join(helper_cmd)], "sudo-rs, NOPASSWD: ALL: sudo for anything: %r" % got)

for line in failures:
    print("FAIL: " + line)
print("all passed" if not failures else "%d failed" % len(failures))
sys.exit(1 if failures else 0)
