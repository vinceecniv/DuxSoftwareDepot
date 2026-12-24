#!/usr/bin/env python3
"""Lists of apps (app_list.py): what goes in a file, what is let out of one,
and what a list from another system comes down to here."""
import base64
import json
import os
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import app_list as al  # noqa: E402

failures = []


def check(label, got, want):
    ok = got == want
    print(("ok   " if ok else "FAIL ") + label + ("" if ok else f": {got!r} != {want!r}"))
    if not ok:
        failures.append(label)


def code_of(fn, *args):
    try:
        fn(*args)
    except al.BadList as exc:
        return exc.code
    return ""


def app(name="", app_id="", **origin):
    return {"name": name, "id": app_id, "from": origin}


def wrap(*apps, **more):
    return json.dumps({"format": al.FORMAT, "version": 1, "name": "N", "description": "", "apps": list(apps), **more})


FLATPAK = {"name": "Vivaldi", "id": "com.vivaldi.Vivaldi", "note": "browser",
           "source": {"kind": "flatpak", "source": "flathub", "ref": "com.vivaldi.Vivaldi"}}
APPIMAGE = {"name": "Vito", "options": "SCALE=2 --quiet",
            "source": {"kind": "appimage", "ref": "o/vito", "repo": "o/vito", "pattern": "Vito-*", "prerelease": True, "file": "Vito-1.AppImage"}}
SYSTEM = {"name": "Mediaschrijver", "nameEn": "Media Writer", "source": {"kind": "dnf", "ref": "mediawriter", "repo": ""}}

print("There and back")
content = al.build({"name": "Mine <b>", "description": "two\nlines", "apps": [FLATPAK, APPIMAGE, SYSTEM, {"name": "?", "source": {}}]}, "dnf")
check("what cannot be shared is left out", len(content["apps"]), 3)
back = al.parse(json.dumps(content))
check("names carry no markup", back["name"], "Mine ‹b›")
check("the description keeps its lines", back["description"], "two\nlines")
check("an AppImage keeps what it needs", {k: back["apps"][1]["source"][k] for k in ("repo", "pattern", "prerelease", "file")},
      {k: APPIMAGE["source"][k] for k in ("repo", "pattern", "prerelease", "file")})
check("and its options", back["apps"][1]["options"], "SCALE=2 --quiet")
check("the English name travels", back["apps"][2]["name"], "Media Writer")
text = al.as_text(content)
check("text reads like a list", "- Vivaldi (Flatpak): browser" in text, True)
check("and still is one", al.parse("> look:\n" + text.replace("\n", "\n> ") + "\nthanks!"), back)
check("no trace of this machine", any(w in json.dumps(content) for w in (os.path.expanduser("~"), os.uname().nodename)), False)

print("What is refused")
check("text cut short", code_of(al.parse, text[:-20]), "damaged")
check("something else", code_of(al.parse, "hello"), "nolist")
check("other JSON", code_of(al.parse, '{"apps": []}'), "nolist")
check("a list from a later version", code_of(al.parse, wrap(version=2)), "newer")
bomb = al.MARK + base64.urlsafe_b64encode(zlib.compress(b" " * 50_000_000)).decode().rstrip("=")
check("one that unpacks into far more", code_of(al.parse, bomb), "damaged")
check("an unprotected link", code_of(al.read, "http://example.org/list.json"), "http")
bad = [
    app(type="system", family="dnf", ref="--installroot=/x"), app(type="system", family="dnf", ref="*"),
    app(type="system", family="dnf", ref="/etc/passwd"), app(type="system", family="dnf", ref="https://x.org/a.rpm"),
    app(type="system", family="dnf", ref="@core"), app(type="system", family="dnf", ref="a b"),
    app(type="system", family="dnf", ref="htop\n"), app(type="system", family="sh", ref="htop"),
    app(type="copr", project="--help/x", ref="htop"), app(type="copr", project="a", ref="htop"),
    app(type="flatpak", remote="--user", ref="org.x.Y"), app(type="flatpak", remote="flathub", ref="../x"),
    app(type="appimage", source="http://x.org/a.AppImage"), app(type="appimage", source="/tmp/a.AppImage"),
    app(type="brew", ref="someone/tap/tool"), app(type="snap", ref="-x"), app(type="run", ref="rm"),
    app(type="system", family="dnf", ref=["htop"]), "htop", {"from": "x"}, None]
found = al.parse(wrap(*bad, app("Ok", type="system", family="dnf", ref="htop")))
check("names that are more than a name", ([a["source"]["ref"] for a in found["apps"]], found["skipped"]), (["htop"], len(bad)))
found = al.parse(wrap(app("../../.x<img src=y>", type="appimage", source="o/x"), app("X", type="appimage", source="https://github.com/O/X")))
check("each app once", len(found["apps"]), 1)
check("its name is fit for a file", any(c in found["apps"][0]["name"] for c in "/<>") or found["apps"][0]["name"].startswith("."), False)


class Here:
    """A Fedora machine, with a small catalogue."""
    family = "dnf"
    flatpaks = {"org.here.App": ("flathub", "Here")}
    remotes = {"flathub"}
    packages = {"firefox", "htop"}
    coprs = {"me/tools"}
    appimages = [{"id": "vito", "name": "Vito", "repo": "O/Vito"}]
    brew = None
    snaps = {"spotify": {}}
    repos = {"firefox", "htop", "gimp", "ripgrep"}
    by_id = {
        "org.gimp.gimp": [{"id": "org.gimp.GIMP", "name": "GIMP", "source": "fedora", "pkgname": "gimp"},
                          {"id": "org.gimp.GIMP", "name": "GIMP", "source": "flathub", "pkgname": ""}],
        "org.mozilla.firefox": [{"id": "org.mozilla.firefox", "name": "Firefox", "source": "fedora", "pkgname": "firefox"}],
        "org.only.flat": [{"id": "org.only.Flat", "name": "Flat", "source": "flathub", "pkgname": ""}]}

    def available(self, names):
        return set(names) & self.repos

    def remote_has(self, remote, ref):
        return ref == "org.hidden.App"

    def snap_info(self, name):
        return {"found": name != "gone", "confinement": "classic" if name == "code" else "strict"}


def on(machine, **origin):
    app_id = origin.pop("id", "")
    entry = al.compare(al.parse(wrap(app("A", app_id, **origin)))["apps"], machine)[0]
    return entry["status"], entry["reason"], entry["source"]["kind"], entry["source"]["ref"]


twice = al.parse(wrap(app("htop", type="system", family="dnf", ref="htop"), app("Htop", type="system", family="dnf", ref="htop")))
check("the same app twice is not an unreadable one", (len(twice["apps"]), twice["skipped"]), (1, 0))

print("What someone chose, on a Debian machine")
real_lines = al.lines_of
def answers(command, timeout=60):
    return {"apt-mark": ["dash", "gimp:amd64", "init", "login"],
            "dpkg-query": ["dash\tyes\trequired", "gimp\tno\toptional", "init\tno\timportant", "login\tyes\trequired"]}.get(command[0], [])
al.lines_of = answers
debian = al.Machine()
debian.family = "apt"
check("the base system is not among it", set(debian._chosen()), {"gimp"})
al.lines_of = real_lines

print("On this machine")
here = Here()
check("installed already", on(here, type="flatpak", remote="flathub", ref="org.here.App")[0], "installed")
check("installed from another source", on(here, type="flatpak", remote="flathub", ref="org.mozilla.firefox"),
      ("installed", "", "dnf", "firefox"))
check("the same source", on(here, type="system", family="dnf", ref="gimp", id="org.gimp.GIMP"), ("ready", "", "dnf", "gimp"))
check("an Arch package, known by its id", on(here, type="system", family="pacman", ref="gimp-git", id="org.gimp.GIMP"),
      ("other", "", "dnf", "gimp"))
check("one only Flathub has here", on(here, type="system", family="pacman", ref="flat", id="org.only.Flat"),
      ("other", "", "flatpak", "org.only.Flat"))
check("a tool with nothing but a name", on(here, type="system", family="apt", ref="ripgrep"), ("other", "samename", "dnf", "ripgrep"))
check("nowhere to be had", on(here, type="system", family="apt", ref="nope")[:2], ("missing", "family"))
check("gone from the same family", on(here, type="system", family="dnf", ref="nope")[:2], ("missing", "notfound"))
check("a remote that is not set up", on(here, type="flatpak", remote="other", ref="org.x.Y")[:2], ("missing", "remote"))
check("not in the catalogue, but there", on(here, type="flatpak", remote="flathub", ref="org.hidden.App")[0], "ready")
check("not there at all", on(here, type="flatpak", remote="flathub", ref="org.x.Y")[:2], ("missing", "notfound"))
check("a Copr that is on", on(here, type="copr", project="me/tools", ref="x")[0], "ready")
check("a Copr that is not is a decision", on(here, type="copr", project="you/tools", ref="x")[:2], ("extra", "copr"))
check("an AppImage by its source", on(here, type="appimage", source="o/vito")[0], "installed")
check("no Homebrew", on(here, type="brew", ref="jq")[:2], ("missing", "nobrew"))
check("a snap without a sandbox is a decision", on(here, type="snap", ref="code")[:2], ("extra", "classic"))
check("a snap that is gone", on(here, type="snap", ref="gone")[:2], ("missing", "notfound"))
here.family, here.coprs = "pacman", None
check("a Copr elsewhere", on(here, type="copr", project="me/tools", ref="x")[:2], ("missing", "nocopr"))

print("\nall passed" if not failures else f"\n{len(failures)} failed")
sys.exit(1 if failures else 0)
