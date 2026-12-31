#!/usr/bin/env python3
"""rpm transactions through libdnf5 (the library dnf5 itself uses), emitting
newline-delimited JSON progress events on stdout — the same protocol family
as flatpak_helper.py, so the QML side needs no output scraping:

  {"event":"status","message":"repos"}                       metadata refresh
  {"event":"plan","ops":[{"name","evr","action","downloadBytes","installBytes"}],
   "totalDownloadBytes":N}
  {"event":"op-start","name":...,"phase":"download"|"install"|"remove",
   "index":I,"total":T}                                      (index/total: install phase)
  {"event":"progress","name":...,"phase":...,"percent":P,
   "bytesTransferred":N,"bytesTotal":N}                      (bytes: download phase)
  {"event":"op-done","name":...,"phase":...}
  {"event":"script","name":...,"type":"posttrans"|"trigger"|...}  scriptlet running
  {"event":"error","message":...}
  {"event":"done","ok":true|false,"failed":[names]}

Transactions need root — run via pkexec. Prefixing any action with `plan`
resolves it against the system cache, prints the plan and stops: no root,
no changes, so a caller can show what a transaction would do before asking
for a password. `selftest` only reports whether the bindings are present,
so callers can ask before starting a transaction.

Usage: rpm_helper.py [plan] <install|remove|upgrade|downgrade> <spec>...
       rpm_helper.py install --copr <owner/project> <spec>...
       rpm_helper.py selftest

`--copr`, which can be repeated, enables that Copr project before resolving, so installing something
found in Copr is one transaction and one password rather than two. It is an
rpm-only option: Copr is a dnf-family thing and no other helper has an
equivalent.

This event protocol is deliberately package-manager-agnostic: an apt or
pacman helper implementing the same events would slot into the same UI.
"""
import json
import shlex
import sys
import time


def emit(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


# The Python bindings ship as their own package (python3-libdnf5) which a
# working dnf5 system does not necessarily carry. Dying on the import would
# end the stream before its first event, leaving the caller with nothing to
# report but "every package failed" — so answer in the protocol instead.
import interp

interp.ensure("libdnf5")

def _hand_over_to_dnf4():
    """RHEL, CentOS Stream and their rebuilds have dnf 4 and no libdnf5 to
    install (#27). When dnf 4 is what this system has, its own helper answers
    instead, in the same protocol; the caller never knows the difference."""
    import os
    import subprocess

    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "dnf4_helper.py")
    candidates = [sys.executable] + [c for c in interp._candidates() if c != sys.executable]
    for candidate in candidates:
        try:
            probe = subprocess.run([candidate, "-c", "import dnf"], capture_output=True, timeout=20)
        except (OSError, subprocess.SubprocessError):
            continue
        if probe.returncode == 0:
            os.execv(candidate, [candidate, script] + sys.argv[1:])


try:
    import libdnf5
except ImportError as exc:
    _hand_over_to_dnf4()
    # Says which interpreter could not see it, because "not installed" is a
    # claim about the system and this is only ever a fact about one process
    emit({"event": "error",
          "message": "python3-libdnf5 cannot be imported by %s (%s)"
                     % (interp.describe(), exc)})
    emit({"event": "done", "ok": False, "failed": sys.argv[2:]})
    sys.exit(1)


def _name_of(description, plan_names):
    """Map a download description (nevra or url) onto a plan package name."""
    for name in sorted(plan_names, key=len, reverse=True):
        if description.startswith(name + "-"):
            return name
    return description


# Progress is reported per percent per package. Two hundred packages
# downloaded and then installed is tens of thousands of lines through the
# pipe, every one of them parsed by the shell — and nobody can see a bar
# move a hundred times. A package reports at most five times a second; the
# byte totals are counted in full regardless of what is sent, so nothing is
# lost but the lines themselves. The last percent always goes out.
PROGRESS_GAP = 0.2


def _due(last, pct):
    """Whether this percent is worth a line of its own."""
    return pct >= 100 or time.monotonic() - last >= PROGRESS_GAP


class DownloadProgress(libdnf5.repo.DownloadCallbacks):
    """Per-package download bytes. Repo metadata flows through the same
    callbacks; while `quiet` is set only a single status event is sent."""

    def __init__(self):
        super().__init__()
        self.quiet = True
        self.plan_names = set()
        self._downloads = {}
        self._next_key = 0
        self._announced_repos = False
        # Aggregate over all (parallel) downloads: the UI derives its overall
        # bar from this so interleaved per-package events can't make it jump
        self._total_transferred = 0

    def add_new_download(self, user_data, description, total_to_download):
        if self.quiet:
            if not self._announced_repos:
                self._announced_repos = True
                emit({"event": "status", "message": "repos"})
            return None
        self._next_key += 1
        name = _name_of(description or "", self.plan_names)
        self._downloads[self._next_key] = {"name": name, "total": total_to_download,
                                           "pct": -1, "transferred": 0}
        emit({"event": "op-start", "name": name, "phase": "download",
              "bytesTotal": int(total_to_download or 0)})
        return self._next_key

    def progress(self, user_cb_data, total_to_download, downloaded):
        info = self._downloads.get(user_cb_data)
        if not info:
            return 0
        total = total_to_download or info["total"] or 0
        self._total_transferred += max(0, downloaded - info["transferred"])
        info["transferred"] = downloaded
        pct = int(downloaded * 100 / total) if total else 0
        if pct != info["pct"] and _due(info.get("sent", 0.0), pct):
            info["pct"] = pct
            info["sent"] = time.monotonic()
            emit({"event": "progress", "name": info["name"], "phase": "download",
                  "percent": pct, "bytesTransferred": int(downloaded),
                  "bytesTotal": int(total),
                  "totalTransferred": int(self._total_transferred)})
        return 0

    def end(self, user_cb_data, status, msg):
        info = self._downloads.pop(user_cb_data, None)
        if not info:
            return 0
        if status == libdnf5.repo.DownloadCallbacks.TransferStatus_ERROR:
            emit({"event": "op-error", "name": info["name"], "phase": "download",
                  "message": msg or "download failed"})
        else:
            if info["total"]:
                self._total_transferred += max(0, info["total"] - info["transferred"])
            emit({"event": "op-done", "name": info["name"], "phase": "download",
                  "totalTransferred": int(self._total_transferred)})
        return 0


def _script_kind(script_type):
    """A scriptlet's type as one stable word: "pre", "post", "preun",
    "postun", "pretrans", "posttrans", "preuntrans", "postuntrans",
    "trigger", "sysusers" or "other"."""
    t = libdnf5.rpm.TransactionCallbacks
    kinds = {
        "ScriptType_PRE_INSTALL": "pre",
        "ScriptType_POST_INSTALL": "post",
        "ScriptType_PRE_UNINSTALL": "preun",
        "ScriptType_POST_UNINSTALL": "postun",
        "ScriptType_PRE_TRANSACTION": "pretrans",
        "ScriptType_POST_TRANSACTION": "posttrans",
        "ScriptType_PREUN_TRANSACTION": "preuntrans",
        "ScriptType_POSTUN_TRANSACTION": "postuntrans",
        "ScriptType_TRIGGER_PRE_INSTALL": "trigger",
        "ScriptType_TRIGGER_INSTALL": "trigger",
        "ScriptType_TRIGGER_UNINSTALL": "trigger",
        "ScriptType_TRIGGER_POST_UNINSTALL": "trigger",
        "ScriptType_SYSUSERS": "sysusers",
    }
    for attr, kind in kinds.items():
        if getattr(t, attr, None) == script_type:
            return kind
    return "other"


class RpmProgress(libdnf5.rpm.TransactionCallbacks):
    """Per-package install/remove progress from the rpm transaction."""

    def __init__(self):
        super().__init__()
        self.total = 0
        self.index = 0
        self._current = None
        self._pct = -1
        self._sent = 0.0
        self._tx_pct = -1
        self._tx_sent = 0.0

    @staticmethod
    def _pkg_name(item):
        try:
            return item.get_package().get_name()
        except Exception:
            return ""

    def before_begin(self, total):
        self.total = total
        # Between the last byte downloaded and the first package installed,
        # libdnf5 reads every header, checks the transaction for conflicts
        # and orders it. On a run of two hundred packages that was thirty-six
        # seconds in which nothing was reported at all, so the interface sat
        # on "downloading" with a full bar. It is work; it may as well say so.
        emit({"event": "transaction", "percent": 0})

    def transaction_start(self, total):
        self._tx_pct = -1
        self._tx_sent = 0.0

    def transaction_progress(self, amount, total):
        pct = int(amount * 100 / total) if total else 0
        if pct != self._tx_pct and _due(self._tx_sent, pct):
            self._tx_pct = pct
            self._tx_sent = time.monotonic()
            emit({"event": "transaction", "percent": pct})

    def transaction_stop(self, total):
        emit({"event": "transaction", "percent": 100})

    def _start(self, item, phase):
        name = self._pkg_name(item)
        self.index += 1
        self._current = (name, phase)
        self._pct = -1
        self._sent = 0.0
        emit({"event": "op-start", "name": name, "phase": phase,
              "index": self.index, "total": self.total})

    def _progress(self, item, amount, total, phase):
        name = self._pkg_name(item)
        pct = int(amount * 100 / total) if total else 0
        if pct != self._pct and _due(self._sent, pct):
            self._pct = pct
            self._sent = time.monotonic()
            emit({"event": "progress", "name": name, "phase": phase, "percent": pct})

    def install_start(self, item, total):
        self._start(item, "install")

    def install_progress(self, item, amount, total):
        self._progress(item, amount, total, "install")

    def install_stop(self, item, amount, total):
        emit({"event": "op-done", "name": self._pkg_name(item), "phase": "install"})

    def uninstall_start(self, item, total):
        self._start(item, "remove")

    def uninstall_progress(self, item, amount, total):
        self._progress(item, amount, total, "remove")

    def uninstall_stop(self, item, amount, total):
        emit({"event": "op-done", "name": self._pkg_name(item), "phase": "remove"})

    def script_start(self, item, nevra, type):
        # After the last package is in, rpm runs what the packages left for
        # the end: a kernel's %posttrans builds its boot image (twenty
        # seconds and more), a policy package rebuilds the policy, file
        # triggers reload systemd. Every row is full by then, so without a
        # word about it the run looked stuck. Triggers can come without a
        # package item; their nevra still names the package.
        name = self._pkg_name(item)
        if not name:
            try:
                name = nevra.get_name()
            except Exception:
                name = ""
        emit({"event": "script", "name": name, "type": _script_kind(type)})

    def script_error(self, item, nevra, type, return_code):
        emit({"event": "warning",
              "message": f"scriptlet failed for {self._pkg_name(item)} (exit {return_code})"})

    def unpack_error(self, item):
        emit({"event": "op-error", "name": self._pkg_name(item), "phase": "install",
              "message": "unpack error"})


INBOUND_ACTIONS = ("Install", "Upgrade", "Downgrade", "Reinstall")
# What leaves the disk. "Replaced" is the outgoing half of an upgrade, so
# counting both sides gives the real space delta rather than the gross size
# of everything arriving.
OUTBOUND_ACTIONS = ("Remove", "Replaced", "Obsoleted")


def _action_string(tp):
    try:
        return libdnf5.transaction.transaction_item_action_to_string(tp.get_action())
    except Exception:
        return str(tp.get_action())


def enable_copr(project):
    """Add a Copr repository as part of the transaction that needs it.

    Search can offer a package from a Copr nobody has enabled yet, and the
    repository is the smaller half of installing it. Doing it here keeps the
    whole thing to one authorisation: a second pkexec for the repository
    would ask for a password twice for what the user did once.
    """
    import subprocess

    emit({"event": "status", "message": "repos"})
    result = subprocess.run(["dnf", "-y", "copr", "enable", project],
                            capture_output=True, text=True)
    if result.returncode != 0:
        reason = (result.stderr or result.stdout or "").strip().splitlines()
        emit({"event": "error",
              "message": "could not enable the Copr %s: %s"
                         % (project, reason[-1] if reason else "unknown error")})
        return False
    return True


def _evr_newer(a, b):
    """Whether package a is a newer build than b: epoch, version, release."""
    ea, eb = int(a.get_epoch() or 0), int(b.get_epoch() or 0)
    if ea != eb:
        return ea > eb
    v = libdnf5.rpm.rpmvercmp(a.get_version(), b.get_version())
    if v:
        return v > 0
    return libdnf5.rpm.rpmvercmp(a.get_release(), b.get_release()) > 0


def _offered(base, names):
    """Per package: what is installed and the newest build each repository
    offers, as lines for the details panel."""
    lines = []
    for name in names:
        try:
            installed = libdnf5.rpm.PackageQuery(base)
            installed.filter_name([name])
            installed.filter_installed()
            have = sorted({p.get_evr() for p in installed})
            available = libdnf5.rpm.PackageQuery(base)
            available.filter_name([name])
            available.filter_available()
            best = {}
            for p in available:
                repo = p.get_repo_id()
                if repo not in best or _evr_newer(p, best[repo]):
                    best[repo] = p
            offers = ", ".join("%s %s" % (r, best[r].get_evr()) for r in sorted(best)) or "none"
            lines.append("%s: installed %s; offered: %s" % (name, ", ".join(have) or "none", offers))
        except Exception as exc:
            lines.append("%s: could not be looked up (%s)" % (name, exc))
    return lines


def _vendor_held(names):
    """{name: (installed vendor, new vendor)} for the packages dnf leaves alone
    only because their update comes from another vendor.

    dnf5 refuses such a switch by default and calls the result a success; its
    logs do not mention it, and the list libdnf5 keeps of what it skipped
    comes through the Python bindings as an opaque pointer. So ask the solver:
    the same upgrade, resolved once more with the switch allowed. Nothing is
    downloaded or installed, and it reads the metadata the run just loaded.
    """
    held = {}
    try:
        base = libdnf5.base.Base()
        base.load_config()
        config = base.get_config()
        # Older libdnf5 has no such option, and does not hold anything back
        if not hasattr(config, "get_allow_vendor_change_option"):
            return held
        option = config.get_allow_vendor_change_option()
        if option.get_value():
            return held
        option.set(True)
        config.get_cacheonly_option().set("all")
        base.setup()
        sack = base.get_repo_sack()
        sack.create_repos_from_system_configuration()
        if hasattr(sack, "load_repos"):
            sack.load_repos()
        else:
            sack.update_and_load_enabled_repos(True)
        goal = libdnf5.base.Goal(base)
        for name in names:
            goal.add_upgrade(name)
        transaction = goal.resolve()
        if transaction.get_problems() != libdnf5.base.GoalProblem_NO_PROBLEM:
            return held
        for tp in transaction.get_transaction_packages():
            pkg = tp.get_package()
            name = pkg.get_name()
            if name not in names or _action_string(tp) != "Upgrade":
                continue
            installed = libdnf5.rpm.PackageQuery(base)
            installed.filter_name([name])
            installed.filter_installed()
            have = {p.get_vendor() for p in installed}
            if have and pkg.get_vendor() not in have:
                held[name] = (sorted(have)[0], pkg.get_vendor())
    except Exception as exc:
        print("could not look for vendor changes: %s" % exc, file=sys.stderr)
    return held


def explain_skipped(names, logs):
    """Say per package why an upgrade that was asked for is not happening:
    an `op-skipped` event each, which the app words in the user's language."""
    held = _vendor_held(names)
    for name in names:
        if name in held:
            old, new = held[name]
            print("%s: installed from vendor \"%s\", the update is from \"%s\". To switch:\n"
                  "  sudo dnf upgrade --allow-vendor-change-to=%s %s"
                  % (name, old, new, shlex.quote(new), shlex.quote(name)), file=sys.stderr)
            emit({"event": "op-skipped", "name": name, "reason": "vendor", "from": old, "to": new})
        else:
            blocked = any(name in line for line in logs)
            emit({"event": "op-skipped", "name": name, "reason": "conflict" if blocked else "no-newer"})
    return held


def expire_repos(base):
    """`dnf5 --refresh`, done the way dnf5 does it.

    A transaction resolves against the metadata on disk; the list the user is
    looking at does not, because the daemon builds it with a forced refresh.
    When an update is published between the last expiry-driven refresh and the
    run, the two disagree — and the resolve quietly finds nothing to do for a
    package the window is offering. Not for one package: for every package in
    the repository that moved.

    Setting metadata_expire on the main configuration was meant to prevent
    that and never could. Every Fedora repository file carries its own value —
    6h for updates, 7d for fedora, 14d elsewhere — and a repository's own value
    wins over the main one, so the setting only ever reached the Coprs, which
    set none. On 26 August that showed: dnf-makecache had refreshed at 07:12,
    the updates repository counted as fresh for another six hours, and a run at
    07:27 resolved nineteen packages to nothing while the daemon's --refresh
    saw all of them.

    Expiring each repository is the only thing that overrides all of that, and
    it is exactly what --refresh does. That is the price of the transaction
    being about the same packages the list is.

    The price is not "a second or two", which this said until someone went
    looking: on 22 September a run of eleven packages spent about 150 of its
    346 seconds here, over fifteen enabled repositories. That looks like
    paying for the same refresh twice, since the daemon ran one minutes
    earlier — and it is not, which is the thing to know before trying to
    skip this.

    The daemon is a user service. Its `dnf5 check-upgrade --refresh` runs as
    the user and writes ~/.cache/libdnf5. This helper runs as root under
    pkexec and resolves against /var/cache/libdnf5. Two caches, and only one
    of them is the one the transaction reads. Measured on that machine, the
    daemon's copy of `fedora` and `updates` had been rewritten minutes
    earlier; root's `updates` was an hour old and root's `fedora` was two
    months old, because nothing but a run like this one ever refreshes it.
    (dnf5-makecache.timer does keep root's copy warm, but it honours the
    same per-repository metadata_expire described above, so it is no answer
    either.)

    So the refresh is not duplicated work. Skipping it when the daemon has
    "just refreshed" would resolve the transaction against months-old
    metadata while the window shows a list built seconds ago — the failure
    of 26 August, with a wider gap. If this is ever to get cheaper, the
    place to fix it is the two caches, not this call.
    """
    try:
        for repo in libdnf5.repo.RepoQuery(base):
            repo.expire()
    except Exception as exc:
        # Better to attempt the transaction against what is on disk than to
        # refuse to run; the verification afterwards is what catches a resolve
        # that came up empty.
        emit({"event": "warning", "message": "could not expire repositories: %s" % exc})


def run(action, specs, dry_run=False, coprs=()):
    if not dry_run and not all(enable_copr(copr) for copr in coprs):
        emit({"event": "done", "ok": False, "failed": list(specs)})
        return 1
    base = libdnf5.base.Base()
    base.load_config()
    if dry_run:
        # Unprivileged dry resolve against the existing system cache
        try:
            base.get_config().get_cacheonly_option().set("all")
        except Exception:
            pass
    base.setup()

    downloads = DownloadProgress()
    base.set_download_callbacks(libdnf5.repo.DownloadCallbacksUniquePtr(downloads))
    downloads.__disown__()

    sack = base.get_repo_sack()
    sack.create_repos_from_system_configuration()
    if not dry_run:
        expire_repos(base)
    if hasattr(sack, "load_repos"):
        sack.load_repos()
    else:
        sack.update_and_load_enabled_repos(True)

    goal = libdnf5.base.Goal(base)
    add = {
        "install": goal.add_install,
        "remove": goal.add_remove,
        "upgrade": goal.add_upgrade,
        "downgrade": goal.add_downgrade,
    }[action]
    for spec in specs:
        add(spec)

    transaction = goal.resolve()
    if transaction.get_problems() != libdnf5.base.GoalProblem_NO_PROBLEM:
        emit({"event": "error",
              "message": "; ".join(transaction.get_resolve_logs_as_strings()) or "resolution failed"})
        emit({"event": "done", "ok": False, "failed": list(specs)})
        return 1

    ops = []
    total_download = 0
    disk_delta = 0
    for tp in transaction.get_transaction_packages():
        pkg = tp.get_package()
        act = _action_string(tp)
        entry = {
            "name": pkg.get_name(),
            "evr": pkg.get_evr(),
            "action": act,
            "downloadBytes": pkg.get_download_size() if act in INBOUND_ACTIONS else 0,
            "installBytes": pkg.get_install_size(),
        }
        if act in INBOUND_ACTIONS:
            total_download += entry["downloadBytes"]
            disk_delta += entry["installBytes"]
            downloads.plan_names.add(pkg.get_name())
        elif act in OUTBOUND_ACTIONS:
            disk_delta -= entry["installBytes"]
        ops.append(entry)
    if not ops:
        # "Nothing to do" is not always the same as nothing to say. dnf skips
        # a package whose upgrade cannot be satisfied — a dependency pinned to
        # the installed version by a package from another repository is the
        # usual cause — and calls that a success, because skipping is what it
        # was asked to do. The caller is then left with rows that did not move
        # and "try again" as their reason, which is advice that cannot work:
        # the next resolve reaches the same conclusion, and the one after it.
        #
        # The solver does explain itself, but in its logs rather than in
        # get_problems(), which stays NO_PROBLEM for exactly this reason. So
        # pass the explanation on: a short line for the row, and the solver's
        # own report on stderr for the details panel. A genuine no-op — every
        # spec already at its newest build — logs nothing here, so this stays
        # quiet for the case it is named after.
        logs = [line for line in transaction.get_resolve_logs_as_strings() if line.strip()]
        if specs and logs:
            print("\n".join(logs), file=sys.stderr)
            if action == "upgrade" and not dry_run:
                explain_skipped([spec.partition("=")[0] for spec in specs], logs)
            emit({"event": "error",
                  "message": "a dependency conflict is holding back: "
                             + ", ".join(spec.partition("=")[0] for spec in specs)})
        elif specs and action == "upgrade" and not dry_run:
            # Nothing to do and nothing said: the repositories, as this
            # transaction sees them, have no newer build than what is
            # installed. The list said otherwise, so the two did not read the
            # same metadata — the list is built as the user, this as root,
            # each from its own cache and possibly its own mirror, and a
            # mirror that has not caught up yet offers yesterday's packages.
            # On 2 December a run of sixteen installed the shell alone that
            # way, the other fourteen "not updated — try again" with nothing
            # behind it. Say what the repositories offered, per package.
            #
            # Unless they do have one, from another vendor: that is no mirror
            # lagging, and trying again later never helps (31 December).
            names = [spec.partition("=")[0] for spec in specs]
            print("\n".join(_offered(base, names)), file=sys.stderr)
            held = explain_skipped(names, [])
            rest = [name for name in names if name not in held]
            emit({"event": "error",
                  "message": "the repositories offered no newer build just now (a mirror may not have caught up yet): "
                             + ", ".join(rest) if rest else
                             "the update comes from another vendor: " + ", ".join(names)})
        emit({"event": "done", "ok": True, "failed": [], "nothingToDo": True})
        return 0
    # A package the caller asked to upgrade that is not in the resolved
    # transaction has no candidate in the repositories — which is a fact worth
    # stating. Silently leaving it out is what made a run of twenty packages
    # install one and report the other nineteen as "not updated, try again",
    # with nothing behind it to explain why trying again would help.
    if action == "upgrade":
        planned = {o["name"] for o in ops}
        missing = [spec for spec in specs if spec.partition("=")[0] not in planned]
        if missing:
            if not dry_run:
                explain_skipped([spec.partition("=")[0] for spec in missing],
                                transaction.get_resolve_logs_as_strings())
            emit({"event": "error",
                  "message": "the repositories offer no newer build of: " + ", ".join(missing)})
    emit({"event": "plan", "ops": ops, "totalDownloadBytes": total_download,
          "installDeltaBytes": disk_delta})
    if dry_run:
        emit({"event": "done", "ok": True, "failed": []})
        return 0

    downloads.quiet = False
    transaction.download()
    downloads.quiet = True

    rpm_cb = RpmProgress()
    transaction.set_callbacks(libdnf5.rpm.TransactionCallbacksUniquePtr(rpm_cb))
    rpm_cb.__disown__()
    transaction.set_description(" ".join(["dankSoftwareDepot", action] + list(specs))[:200])
    result = transaction.run()
    if result != libdnf5.base.Transaction.TransactionRunResult_SUCCESS:
        problems = list(transaction.get_transaction_problems())
        emit({"event": "error", "message": "; ".join(problems) or f"transaction failed ({result})"})
        emit({"event": "done", "ok": False, "failed": list(specs)})
        return 1
    emit({"event": "done", "ok": True, "failed": []})
    return 0


# ── Advisories ─────────────────────────────────────────────────────────────
# Fedora ships updateinfo alongside its packages: which update fixes a
# security hole, which is a bug fix, which is a new feature, and the CVE it
# closes. Without it every update looks equally urgent, which is another way
# of saying none of them do.

SEVERITY_RANK = {"critical": 4, "important": 3, "moderate": 2, "low": 1}
TYPE_RANK = {"security": 3, "bugfix": 2, "enhancement": 1}


def run_advisories(names):
    """{name: {type, severity, ids, notes}} for the packages that have an
    advisory; notes: {evr: the update's description}, what the distribution
    wrote about each version it pushed.

    Read-only and cache-only, so it needs no root and no network.
    """
    base = libdnf5.base.Base()
    base.load_config()
    try:
        base.get_config().get_cacheonly_option().set("all")
    except Exception:
        pass
    base.setup()
    sack = base.get_repo_sack()
    sack.create_repos_from_system_configuration()
    if hasattr(sack, "load_repos"):
        sack.load_repos()
    else:
        sack.update_and_load_enabled_repos(True)

    wanted = set(names)
    out = {}
    texts = {}
    for adv in libdnf5.advisory.AdvisoryQuery(base):
        adv_type = (adv.get_type() or "").lower()
        severity = (adv.get_severity() or "").lower()
        ids = []
        try:
            ids = [r.get_id() for r in adv.get_references() if (r.get_type() or "").lower() == "cve"]
        except Exception:
            pass
        for collection in adv.get_collections():
            for pkg in collection.get_packages():
                name = pkg.get_name()
                if name not in wanted:
                    continue
                text = (adv.get_description() or "").strip()
                if text:
                    texts.setdefault(name, {})[pkg.get_evr()] = text[:3000]
                current = out.get(name)
                # Keep the most serious advisory a package appears in: one
                # security fix among five enhancements is what matters
                better = (TYPE_RANK.get(adv_type, 0), SEVERITY_RANK.get(severity, 0))
                if current is None or better > (TYPE_RANK.get(current["type"], 0),
                                                SEVERITY_RANK.get(current["severity"], 0)):
                    out[name] = {"type": adv_type, "severity": severity, "ids": ids}
                elif current["type"] == adv_type:
                    for cve in ids:
                        if cve not in current["ids"]:
                            current["ids"].append(cve)
    for name, by_evr in texts.items():
        if name in out:
            out[name]["notes"] = by_evr
    emit({"event": "advisories", "packages": out})
    emit({"event": "done", "ok": True, "failed": []})
    return 0


ACTIONS = ("install", "remove", "upgrade", "downgrade")


def main():
    # Reaching this point means the bindings imported: the answer selftest exists for
    if len(sys.argv) == 2 and sys.argv[1] == "selftest":
        emit({"event": "done", "ok": True, "failed": []})
        return 0
    # `plan <action> <spec>...` resolves without touching anything, so a
    # preview costs no root: the helper runs under pkexec, which prompts at
    # process start — asking for a password before showing what it is for
    # would be the wrong way round.
    argv = sys.argv[1:]
    if argv and argv[0] == "advisories":
        try:
            return run_advisories(argv[1:])
        except Exception as exc:
            emit({"event": "error", "message": str(exc)})
            emit({"event": "done", "ok": False, "failed": []})
            return 1
    dry_run = bool(argv) and argv[0] == "plan"
    if dry_run:
        argv = argv[1:]
    coprs = []
    while len(argv) > 2 and argv[1] == "--copr":
        coprs.append(argv[2])
        argv = [argv[0]] + argv[3:]
    if len(argv) < 2 or argv[0] not in ACTIONS or (coprs and argv[0] != "install"):
        print(__doc__, file=sys.stderr)
        return 2
    try:
        return run(argv[0], argv[1:], dry_run, coprs)
    except Exception as exc:  # any library error must still end the stream cleanly
        emit({"event": "error", "message": str(exc)})
        emit({"event": "done", "ok": False, "failed": argv[1:]})
        return 1


if __name__ == "__main__":
    sys.exit(main())
