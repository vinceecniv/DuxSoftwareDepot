#!/usr/bin/env python3
"""Lists of apps: gather, share, and work out what one means on this machine.

    app_list.py installed             the software someone chose to install here
    app_list.py open <path|link|->    read a list and compare it with this machine;
                                      - takes pasted text on stdin
    app_list.py save <path>           write the list on stdin to a file
    app_list.py text                  the list on stdin as text to paste somewhere

Everything answers with one JSON object on stdout.

A list says which apps, not what to do: there are no commands in it, and a
list from someone else is untrusted. Every name that ends up in a package
manager's hands is checked against what such a name may look like (`unpack`),
nothing adds a software source by itself, and texts are stripped of markup.

The file (`FORMAT`, version 1) is JSON:

    {"format": "dux-app-list", "version": 1, "name": …, "description": …,
     "apps": [{"name": …, "id": <AppStream id>, "note": …, "options": …,
               "from": {"type": "flatpak", "remote": …, "ref": …}
                     | {"type": "system", "family": "dnf|apt|pacman|zypper", "ref": …, "repo": …}
                     | {"type": "copr", "project": …, "ref": …}
                     | {"type": "appimage", "source": …, "pattern": …, "prerelease": …, "file": …}
                     | {"type": "brew"|"snap", "ref": …}}]}

The AppStream id is what makes a list work on another distribution: it is the
same everywhere, while package names are not.

Between this helper and the window an app is an entry: {name, id, icon,
summary, note, options, status, reason, source, choices}, where a source has
the shape the Install tab uses ({kind, source, ref, …}).
"""
import base64
import concurrent.futures
import glob
import json
import os
import re
import subprocess
import sys
import urllib.parse
import urllib.request
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import appimage_source
import pkg_backend

FORMAT = "dux-app-list"
VERSION = 1
MARK = "dsd1:"
MAX_BYTES = 1024 * 1024
MAX_APPS = 1000

# What a name may look like. Anchored and starting with a letter or digit, so
# none can be an option, a path, a link, a glob or a package group.
FLATPAK_REF = re.compile(r"[A-Za-z0-9_][\w\-]*(\.[\w\-]+)+", re.A)
REMOTE = re.compile(r"[A-Za-z0-9][\w.\-]*", re.A)
PACKAGE = re.compile(r"[A-Za-z0-9][\w.+\-]*", re.A)
COPR = re.compile(r"@?[A-Za-z0-9][\w.\-]*/[A-Za-z0-9][\w.\-]*", re.A)
BREW = re.compile(r"[a-z0-9][a-z0-9._+@\-]*", re.A)
SNAP = re.compile(r"[a-z0-9][a-z0-9\-]*", re.A)


class BadList(Exception):
    """Not a list; `code` is what the window has a sentence for."""

    def __init__(self, code):
        super().__init__(code)
        self.code = code


def clean(value, limit=120, lines=False):
    """Text from a list, safe to show: no markup, no control characters."""
    if not isinstance(value, str):
        return ""
    keep = "\n" if lines else ""
    value = "".join(c if c.isprintable() or c in keep else " " for c in value)
    value = value.replace("<", "‹").replace(">", "›")
    if not lines:
        value = " ".join(value.split())
    return value.strip()[:limit]


# ── The file ───────────────────────────────────────────────────────────────

def pack(entry, family):
    """An entry as it goes into a file, or None for one that cannot."""
    source = entry.get("source") or {}
    kind, ref = source.get("kind"), source.get("ref") or ""
    if kind == "flatpak":
        origin = {"type": "flatpak", "remote": source.get("source") or "flathub", "ref": ref}
    elif kind == "dnf":
        # A package of another family, passed on from a list, stays that
        origin = {"type": "system", "family": source.get("family") or family, "ref": ref}
        if source.get("repo"):
            origin["repo"] = source["repo"]
    elif kind == "copr":
        origin = {"type": "copr", "project": source.get("project") or "", "ref": ref}
    elif kind == "appimage":
        origin = {"type": "appimage", "source": source.get("repo") or ""}
        for key in ("pattern", "prerelease", "file"):
            if source.get(key):
                origin[key] = source[key]
    elif kind in ("brew", "snap"):
        origin = {"type": kind, "ref": ref}
    else:
        return None
    # The English name, for a reader who may not share this one's language
    app = {"name": clean(entry.get("nameEn") or entry.get("name")), "from": origin}
    for key in ("id", "note", "options"):
        if entry.get(key):
            app[key] = entry[key]
    return app if unpack(app) else None


def unpack(app):
    """The entry an app in a file stands for, or None when it is not one.
    This is the gate: nothing past it has seen an unchecked name."""
    if not isinstance(app, dict) or not isinstance(app.get("from"), dict):
        return None
    origin = app["from"]
    text = {k: v for k, v in origin.items() if isinstance(v, str)}
    ref = text.get("ref", "")

    def fits(pattern, value):
        return bool(pattern.fullmatch(value)) and len(value) <= 200

    kind = origin.get("type")
    source = None
    if kind == "flatpak" and fits(FLATPAK_REF, ref) and fits(REMOTE, text.get("remote", "")):
        source = {"kind": "flatpak", "source": text["remote"], "ref": ref}
    elif kind == "system" and fits(PACKAGE, ref) and text.get("family") in ("dnf", "apt", "pacman", "zypper"):
        source = {"kind": "dnf", "source": pkg_backend.system_source(text["family"]), "ref": ref, "family": text["family"],
                  "repo": clean(text.get("repo", ""), 80)}
    elif kind == "copr" and fits(PACKAGE, ref) and fits(COPR, text.get("project", "")):
        source = {"kind": "copr", "source": "copr", "ref": ref, "project": text["project"]}
    elif kind == "appimage":
        repo = appimage_source.normalize(text.get("source", ""))
        if repo and len(repo) <= 500:
            source = {"kind": "appimage", "source": "appimage", "ref": repo, "repo": repo,
                      "pattern": clean(text.get("pattern", ""), 200),
                      "prerelease": origin.get("prerelease") is True,
                      "file": clean(text.get("file", ""), 200)}
    elif kind == "brew" and fits(BREW, ref):
        source = {"kind": "brew", "source": "brew", "ref": ref}
    elif kind == "snap" and fits(SNAP, ref):
        source = {"kind": "snap", "source": "snap", "ref": ref}
    if not source:
        return None
    app_id = app.get("id") if isinstance(app.get("id"), str) and fits(PACKAGE, app["id"]) else ""
    # The name becomes a file name for an AppImage
    name = clean(app.get("name"), 80).replace("/", "-").lstrip(".- ")
    return {"name": name or ref.rsplit("/", 1)[-1], "id": app_id, "icon": "", "summary": "",
            "note": clean(app.get("note"), 300), "options": clean(app.get("options"), 300),
            "source": source}


def build(data, family):
    """The file's content for {name, description, apps: [entry]}."""
    apps = [a for a in (pack(e, family) for e in data.get("apps") or []) if a]
    return {"format": FORMAT, "version": VERSION, "name": clean(data.get("name")),
            "description": clean(data.get("description"), 1000, lines=True), "apps": apps}


LABELS = {"flatpak": "Flatpak", "system": "package", "copr": "Copr", "appimage": "AppImage",
          "brew": "Homebrew", "snap": "Snap"}


def as_text(content):
    """For a chat or a forum: readable, with the list itself in one word at
    the end, which survives quoting and changed quotation marks."""
    raw = json.dumps(content, ensure_ascii=False, separators=(",", ":")).encode()
    code = MARK + base64.urlsafe_b64encode(zlib.compress(raw, 9)).decode().rstrip("=")
    lines = [content["name"] or "Apps"]
    if content["description"]:
        lines.append(content["description"])
    lines += [f"- {a['name']} ({LABELS[a['from']['type']]})" + (f": {a['note']}" if a.get("note") else "")
              for a in content["apps"]]
    return "\n".join(lines + ["", "Open in Dux Software Depot:", code])


def parse(text):
    """The list in a file or in pasted text: {name, description, apps, skipped}."""
    found = re.search(re.escape(MARK) + r"([A-Za-z0-9_\-]+)", text)
    if found:
        code = found[1]
        try:
            packed = base64.urlsafe_b64decode(code + "=" * (-len(code) % 4))
            unzip = zlib.decompressobj()
            raw = unzip.decompress(packed, MAX_BYTES)
            if not unzip.eof:
                raise BadList("damaged")    # cut off, or larger than any list
            text = raw.decode()
        except (ValueError, zlib.error) as exc:
            raise BadList("damaged") from exc
    try:
        content = json.loads(text)
    except (ValueError, RecursionError) as exc:
        raise BadList("nolist") from exc
    if not isinstance(content, dict) or content.get("format") != FORMAT or not isinstance(content.get("apps"), list):
        raise BadList("nolist")
    if not isinstance(content.get("version"), int) or content["version"] > VERSION:
        raise BadList("newer")
    entries, seen, twice = [], set(), 0
    for app in content["apps"][:MAX_APPS]:
        entry = unpack(app)
        key = entry and key_of(entry["source"])
        if entry and key not in seen:
            seen.add(key)
            entries.append(entry)
        elif entry:
            twice += 1    # nothing wrong with it, it is in the list already
    return {"name": clean(content.get("name")), "description": clean(content.get("description"), 1000, lines=True),
            "apps": entries, "skipped": len(content["apps"]) - len(entries) - twice}


def key_of(source):
    return "|".join((source["kind"], source.get("project", ""), source["ref"].lower()))


def read(where):
    if where == "-":
        return sys.stdin.read(MAX_BYTES)
    if re.match(r"https?://", where):
        if not where.startswith("https://"):
            raise BadList("http")
        # The page people copy is not the file; both sites have it nearby
        where = re.sub(r"^https://github\.com/([^/]+/[^/]+)/blob/", r"https://raw.githubusercontent.com/\1/", where)
        where = re.sub(r"^(https://gist\.github\.com/[^/]+/[0-9a-f]+)/?(#.*)?$", r"\1/raw", where)
        request = urllib.request.Request(where, headers={"User-Agent": "DuxSoftwareDepot"})
        with urllib.request.urlopen(request, timeout=20) as resp:
            if not resp.geturl().startswith("https://"):
                raise BadList("http")
            data = resp.read(MAX_BYTES + 1)
    else:
        with open(os.path.expanduser(where), "rb") as f:
            data = f.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise BadList("nolist")
    return data.decode("utf-8", "replace")


# ── This machine ───────────────────────────────────────────────────────────

def lines_of(command, timeout=60):
    """A command's output lines, or None when it could not answer."""
    try:
        res = subprocess.run(command, capture_output=True, text=True, timeout=timeout,
                             env={**os.environ, "LC_ALL": "C"})
    except (OSError, subprocess.SubprocessError):
        return None
    return res.stdout.splitlines() if res.returncode == 0 else None


def json_of(script, *args):
    here = os.path.dirname(os.path.abspath(__file__))
    out = lines_of([sys.executable or "python3", os.path.join(here, script), *args])
    try:
        return json.loads("\n".join(out or []))
    except ValueError:
        return None


class Machine:
    """What is installed here, and what could be. Asked once, on demand."""

    def __init__(self):
        self._known = {}
        self.family = pkg_backend.detect()
        self.atomic = os.path.exists("/run/ostree-booted")

    def _once(self, name, ask):
        if name not in self._known:
            self._known[name] = ask()
        return self._known[name]

    @property
    def catalog(self):
        """[{id, name, summary, icon, pkgname, source}], from AppStream."""
        def ask():
            import enrich
            paths = enrich.catalog_paths()
            return enrich.build_search_index(paths, enrich.fingerprint(paths))
        return self._once("catalog", ask)

    @property
    def by_id(self):
        def ask():
            out = {}
            for entry in self.catalog:
                out.setdefault(entry["id"].lower(), []).append(entry)
            return out
        return self._once("by_id", ask)

    @property
    def by_package(self):
        return self._once("by_package", lambda: {
            e["pkgname"]: e for e in self.catalog if pkg_backend.system_entry(e) and e.get("pkgname")})

    @property
    def flatpaks(self):
        """{app id: (remote, name)}"""
        def ask():
            rows = lines_of(["flatpak", "list", "--app", "--columns=application,origin,name"]) or []
            split = [r.split("\t") for r in rows]
            return {r[0]: (r[1], r[2]) for r in split if len(r) >= 3}
        return self._once("flatpaks", ask)

    @property
    def remotes(self):
        return self._once("remotes", lambda: {
            r.split("\t")[0] for r in lines_of(["flatpak", "remotes", "--columns=name"]) or []})

    @property
    def packages(self):
        """Names of every installed system package."""
        def ask():
            command = {"apt": ["dpkg-query", "-W", "-f", "${Package}\n"], "pacman": ["pacman", "-Qq"]}.get(
                self.family, ["rpm", "-qa", "--qf", "%{NAME}\n"])
            return set(lines_of(command) or [])
        return self._once("packages", ask)

    @property
    def chosen(self):
        """{package: repository} for what someone installed, as opposed to
        what came with the system or with something else."""
        return self._once("chosen", self._chosen)

    def _chosen(self):
        if self.family == "zypper":
            import zypper_backend
            return zypper_backend.user_installed() or {}
        if self.family == "pacman":
            foreign = set(lines_of(["pacman", "-Qqm"]) or [])
            return {n: "aur" if n in foreign else "" for n in lines_of(["pacman", "-Qqe"]) or []}
        if self.family == "apt":
            import gzip
            preset = set()
            try:
                with gzip.open("/var/log/installer/initial-status.gz", "rt", errors="replace") as f:
                    preset = {line[9:].strip() for line in f if line.startswith("Package: ")}
            except (OSError, EOFError):
                pass
            # A cloud or minimal image has no such file and marks its base
            # system as chosen; nobody chose dash or init
            for row in lines_of(["dpkg-query", "-W", "-f", "${Package}\t${Essential}\t${Priority}\n"]) or []:
                name, essential, priority = (row.split("\t") + ["", ""])[:3]
                if essential == "yes" or priority in ("required", "important"):
                    preset.add(name)
            names = {n.split(":")[0] for n in lines_of(["apt-mark", "showmanual"]) or []}
            return {n: "" for n in names - preset}
        if self.atomic:
            try:
                state = json.loads("\n".join(lines_of(["rpm-ostree", "status", "--json"]) or []))
                booted = next(d for d in state["deployments"] if d.get("booted"))
                return {n: "" for n in booted.get("requested-packages") or []}
            except (ValueError, KeyError, StopIteration):
                return {}
        rows = lines_of(["dnf", "-Cq", "repoquery", "--installed", "--qf", "%{name}\t%{reason}\t%{from_repo}\n"]) or []
        out = {}
        for row in rows:
            fields = row.split("\t")
            # "Group" is what the installer put there; "User" was asked for
            if len(fields) == 3 and fields[1].lower() in ("user", "external user"):
                out[fields[0]] = fields[2]
        return out

    def available(self, names):
        """Which of these the system's repositories have; None if unknown."""
        names = sorted(set(names))
        if not names:
            return set()
        if self.family == "zypper":
            import zypper_backend
            return zypper_backend.available(names)
        try:
            if self.family == "pacman":
                handle = pkg_backend._alpm()
                return {n for n in names if pkg_backend._alpm_sync_pkg(handle, n)}
            if self.family == "apt":
                cache = pkg_backend._cache()
                return {n for n in names if n in cache and cache[n].candidate}
        except Exception:
            return None
        found = lines_of(["dnf", "-Cq", "repoquery", "--qf", "%{name}\n"] + names)
        return None if found is None else set(found) & set(names)

    @property
    def coprs(self):
        """Enabled Copr projects, or None where there is no Copr."""
        def ask():
            if self.family != "dnf":
                return None
            out = set()
            for path in glob.glob("/etc/yum.repos.d/_copr*.repo"):
                try:
                    with open(path, errors="replace") as f:
                        text = f.read()
                except OSError:
                    continue
                project = re.search(r"^\[copr:[^:\]]+:([^:\]]+):([^:\]]+)\]", text, re.M)
                if project and re.search(r"^enabled\s*=\s*1", text, re.M):
                    out.add(project_name(project[1], project[2]))
            return out
        return self._once("coprs", ask)

    @property
    def appimages(self):
        return self._once("appimages", lambda: json_of("appimage.py", "--list") or [])

    @property
    def brew(self):
        """Installed formulae, or None without Homebrew."""
        def ask():
            state = json_of("brew_helper.py", "--state") or {}
            return {f["name"] for f in state.get("installed", [])} if state.get("supported") else None
        return self._once("brew", ask)

    @property
    def snaps(self):
        """{name: row} of installed snaps, or None without snapd."""
        def ask():
            state = json_of("snap_helper.py", "--state") or {}
            return {s["name"]: s for s in state.get("installed", [])} if state.get("supported") else None
        return self._once("snaps", ask)

    def snap_info(self, name):
        return json_of("snap_helper.py", "--info", name) or {}

    def remote_has(self, remote, ref):
        return lines_of(["flatpak", "remote-info", remote, ref], timeout=25) is not None


def project_name(owner, project):
    """A group's Copr is @group/project; its repository says group_group."""
    return re.sub(r"^group_", "@", owner) + "/" + project


# ── What is installed, as a list ───────────────────────────────────────────

def run_installed(machine):
    """Every app someone installed, ready to be put in a list. `group` keeps
    apps apart from the command-line tools and libraries among them."""
    entries = []

    def add(name, source, group="app", app_id="", icon="", summary="", options="", reason="", english=""):
        entries.append({"name": clean(name) or source["ref"], "nameEn": clean(english), "id": app_id, "icon": icon, "summary": summary,
                        "note": "", "options": options, "source": source, "choices": [source],
                        "group": group, "status": "noshare" if reason else "installed", "reason": reason})

    for ref, (remote, name) in machine.flatpaks.items():
        known = machine.by_id.get(ref.lower(), [{}])[0]
        add(name or known.get("name"), {"kind": "flatpak", "source": remote, "ref": ref}, app_id=ref,
            icon=known.get("icon", ""), summary=known.get("summary", ""), english=known.get("name_en", ""))

    for record in machine.appimages:
        repo = appimage_source.normalize(record.get("repo") or "") or ""
        add(record["name"], {"kind": "appimage", "source": "appimage", "ref": repo or record["id"], "repo": repo,
                             "pattern": record.get("pattern", ""), "prerelease": record.get("prerelease") is True,
                             "file": record.get("asset", "")},
            icon=record.get("icon", ""), options=record.get("options", ""), reason="" if repo else "nosource")

    try:
        owners = pkg_backend.desktop_owners()
    except Exception:
        owners = {}
    in_repos = machine.available([n for n, repo in machine.chosen.items() if repo != "aur"])
    for package, repo in machine.chosen.items():
        known, owner = machine.by_package.get(package, {}), owners.get(package)
        source = {"kind": "dnf", "source": pkg_backend.system_source(machine.family), "ref": package, "family": machine.family, "repo": ""}
        reason = ""
        copr = re.fullmatch(r"copr(?:dep)?:[^:]+:([^:]+):([^:]+)", repo)
        if copr:
            source = {"kind": "copr", "source": "copr", "ref": package, "project": project_name(copr[1], copr[2])}
        elif repo == "aur":
            reason = "aur"
        elif in_repos is not None and package not in in_repos:
            reason = "norepo"
        elif repo not in ("", "fedora", "updates", "anaconda"):
            source["repo"] = clean(repo, 80)
        add(known.get("name") or (owner or {}).get("name") or package, source, "app" if owner else "package",
            known.get("id", ""), known.get("icon") or (owner or {}).get("icon", ""), known.get("summary", ""),
            reason=reason, english=known.get("name_en", ""))

    for name in sorted(machine.brew or ()):
        add(name, {"kind": "brew", "source": "brew", "ref": name}, "package")
    for snap in (machine.snaps or {}).values():
        # Themes, graphics drivers and platforms are of the type "app" too;
        # what has no menu entry is listed with the loose packages
        if snap["type"] == "app":
            add(snap["title"], {"kind": "snap", "source": "snap", "ref": snap["name"]}, "app" if snap.get("hasDesktopEntry") else "package",
                icon=snap.get("icon", ""), summary=clean(snap["summary"]))
    entries.sort(key=lambda e: (e["group"] != "app", e["name"].lower()))
    return {"ok": True, "apps": entries}


# ── A list on this machine ─────────────────────────────────────────────────

def compare(entries, machine):
    """Fill in, for each entry, what it comes down to here:

    installed  it is here already, from this source or another
    ready      the same source can be used
    other      only another source has it; `choices` has them all
    extra      it needs something to be decided first: `reason` copr (adds
               someone's repository) or classic (a snap without a sandbox)
    missing    not to be had here, `reason` says why
    """
    here = machine.family
    wanted = [e["source"]["ref"] for e in entries if e["source"]["kind"] == "dnf"]
    alternatives = {}
    for entry in entries:
        found = machine.by_id.get(entry["id"].lower(), []) if entry["id"] else []
        if entry["source"]["kind"] == "flatpak" and not found:
            found = machine.by_id.get(entry["source"]["ref"].lower(), [])
        alternatives[id(entry)] = found
        wanted += [f["pkgname"] for f in found if pkg_backend.system_entry(f) and f.get("pkgname")]
    in_repos = machine.available(wanted)

    # Only what the catalogue does not list has to be asked after, together
    ask = {}
    for entry in entries:
        source = entry["source"]
        if source["kind"] == "flatpak" and source["source"] in machine.remotes and source["ref"] not in machine.flatpaks \
                and not any(f["source"] == source["source"] for f in alternatives[id(entry)]):
            ask[key_of(source)] = (machine.remote_has, source["source"], source["ref"])
        elif source["kind"] == "snap" and machine.snaps is not None and source["ref"] not in machine.snaps:
            ask[key_of(source)] = (machine.snap_info, source["ref"])
    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        answers = {key: pool.submit(*call) for key, call in ask.items()}
    answers = {key: future.result() for key, future in answers.items()}

    records = {(r.get("repo") or "").lower(): r for r in machine.appimages}
    records.pop("", None)

    def look(source):
        """(state, reason) of one source here."""
        kind, ref = source["kind"], source["ref"]
        if kind == "flatpak":
            if ref in machine.flatpaks:
                return "installed", ""
            if source["source"] not in machine.remotes:
                return "missing", "remote"
            return ("ready", "") if answers.get(key_of(source), True) else ("missing", "notfound")
        if kind == "dnf":
            if source["family"] != here:
                return "missing", "family"
            if ref in machine.packages:
                return "installed", ""
            return ("ready", "") if in_repos is None or ref in in_repos else ("missing", "notfound")
        if kind == "copr":
            if machine.coprs is None:
                return "missing", "nocopr"
            if ref in machine.packages:
                return "installed", ""
            source["enabled"] = source["project"] in machine.coprs
            return ("ready", "") if source["enabled"] else ("extra", "copr")
        if kind == "appimage":
            return ("installed" if source["repo"].lower() in records else "ready"), ""
        if kind == "brew":
            if machine.brew is None:
                return "missing", "nobrew"
            return ("installed" if ref in machine.brew else "ready"), ""
        if machine.snaps is None:
            return "missing", "nosnap"
        if ref in machine.snaps:
            return "installed", ""
        info = answers.get(key_of(source)) or {}
        if not info.get("found"):
            return "missing", "notfound"
        source["classic"] = info.get("confinement") == "classic"
        return ("extra", "classic") if source["classic"] else ("ready", "")

    for entry in entries:
        own = entry["source"]
        state, reason = look(own)
        others = []
        for found in alternatives[id(entry)]:
            system = pkg_backend.system_entry(found)
            ref = found.get("pkgname") if system else found["id"]
            if not ref:
                continue
            source = {"kind": "dnf" if system else "flatpak", "source": found["source"], "ref": ref}
            if system:
                source.update(family=here, repo="")
            if key_of(source) != key_of(own) or (system and own.get("family") != here):
                others.append(source)
            entry["icon"] = entry["icon"] or found.get("icon", "")
            entry["summary"] = entry["summary"] or found.get("summary", "")
            if not entry.get("nameEn"):
                entry["nameEn"], entry["name"] = entry["name"], found["name"]
        same_name = False
        if own["kind"] == "dnf" and own["family"] != here and not others and in_repos and own["ref"] in in_repos:
            # No id to go by, as for command-line tools: the name is all there is
            others.append(dict(own, family=here, source=pkg_backend.system_source(here), repo=""))
            same_name = True
        usable = [(s, look(s)[0]) for s in others]
        usable = [(s, found) for s, found in usable if found in ("installed", "ready")]
        choices = ([own] if state != "missing" else []) + [s for s, _ in usable]
        present = next((s for s, found in usable if found == "installed"), None)
        if state != "installed" and present:
            state, reason, entry["source"] = "installed", "", present
        elif state == "missing" and usable:
            state, reason, entry["source"] = "other", "samename" if same_name else "", usable[0][0]
        entry.update(status=state, reason=reason, choices=choices)
    return entries


def run_open(where, machine):
    found = parse(read(where))
    compare(found["apps"], machine)
    return {"ok": True, **found}


def main():
    args = sys.argv[1:]
    try:
        if args == ["installed"]:
            out = run_installed(Machine())
        elif len(args) == 2 and args[0] == "open":
            out = run_open(args[1], Machine())
        elif args == ["text"] or (len(args) == 2 and args[0] == "save"):
            content = build(json.load(sys.stdin), pkg_backend.detect())
            out = {"ok": True, "count": len(content["apps"])}
            if args[0] == "text":
                out["text"] = as_text(content)
            else:
                path = os.path.expanduser(args[1])
                tmp = path + ".dsd-tmp"
                with open(tmp, "w", encoding="utf-8") as f:
                    json.dump(content, f, ensure_ascii=False, indent=2)
                    f.write("\n")
                os.replace(tmp, path)
                out["path"] = path
        else:
            print(__doc__, file=sys.stderr)
            return 2
    except BadList as exc:
        out = {"ok": False, "code": exc.code, "error": ""}
    except (OSError, ValueError) as exc:
        out = {"ok": False, "code": "unreadable", "error": getattr(exc, "strerror", None) or str(exc)}
    json.dump(out, sys.stdout)
    return 0


if __name__ == "__main__":
    sys.exit(main())
