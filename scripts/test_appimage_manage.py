#!/usr/bin/env python3
"""Checks what happens to an AppImage around its installation and updates:
where its updates come from (#70), which file of a release is taken, that a
bad download never replaces a working app, and what its menu entry says.

Everything runs in a throwaway home, on files that only look like AppImages;
GitHub is stood in for by a dictionary and downloads by local copies.

Run from anywhere:  python3 scripts/test_appimage_manage.py
"""
import contextlib
import hashlib
import io
import json
import os
import shutil
import struct
import sys
import tempfile
import time

HOME = tempfile.mkdtemp(prefix="dsd-test-manage-")
os.environ.update(HOME=HOME, XDG_DATA_HOME=HOME + "/.local/share", XDG_CONFIG_HOME=HOME + "/.config",
                  XDG_CACHE_HOME=HOME + "/.cache")
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import appimage  # noqa: E402
import appimage_desktop  # noqa: E402

# Gearlever's folder is read through dconf, which may not follow $HOME
appimage.APP_DIR = HOME + "/AppImages"
appimage.SCAN_DIRS = [appimage.APP_DIR]
appimage.machine_arch = lambda: "x86_64"

failures = []


def check(label, got, want):
    ok = got == want
    print(("ok   " if ok else "FAIL ") + label + ("" if ok else f": {got!r} != {want!r}"))
    if not ok:
        failures.append(label)


ENTRY = """[Desktop Entry]
Type=Application
Name=Vito
Name[nl]=Vito NL
Comment=Voice in, text out
Exec=vito serve %U
TryExec=vito
Icon=vito
MimeType=x-scheme-handler/vito;
StartupWMClass=vito-main
NoDisplay=true
Actions=quit;

[Desktop Action quit]
Name=Quit
Exec=vito quit
Icon=vito
"""


class FakeImage:
    """In place of the squashfs reader: the entry is what follows ENTRY: in
    the file, the icon what follows ICON:"""

    def __init__(self, path):
        with open(path, "rb") as f:
            self.data = f.read()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        return False

    def _part(self, mark):
        return self.data.split(mark)[1].split(b"\0")[0] if mark in self.data else b""

    def listdir(self):
        return ["app.desktop"] if self._part(b"ENTRY:") else []

    def walk(self, _):
        return []

    def read(self, name):
        return self._part(b"ENTRY:") if name == "app.desktop" else self._part(b"ICON:") if name == ".DirIcon" else b""


appimage.appimage_squashfs.Image = FakeImage


def image(entry=ENTRY, info="", machine=62, icon="one", pad=0):
    head = b"\x7fELF\x02\x01\x01\0AI\x02" + b"\0" * 5 + b"\x02\0"
    head = head[:16] + b"\x02\0" + struct.pack("<H", machine)
    return (head + b"\0" * 64 + info.encode() + b"\0ENTRY:" + entry.encode()
            + b"\0ICON:\x89PNG" + icon.encode() + b"\0" + b"x" * pad)


def put(name, data):
    path = os.path.join(HOME, name)
    with open(path, "wb") as f:
        f.write(data)
    return path


def run(fn, *args):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        try:
            fn(*args)
        except SystemExit:
            pass
    return [json.loads(line) for line in out.getvalue().splitlines() if line.strip()]


def only(app_id="vito"):
    return next(r for r in appimage.load_records() if r["id"] == app_id)


def entry_of(app_id="vito"):
    with open(appimage.desktop_path({"id": app_id})) as f:
        return f.read()


# GitHub: repo → releases, newest first; asset url → bytes
releases, files = {}, {}


def publish(repo, tag, assets, stamp="2026-12-01T00:00:00Z", broken=None):
    listed = []
    for name, data in assets.items():
        url = f"https://github.com/{repo}/releases/download/{tag}/{name}"
        files[url] = (broken or {}).get(name, data)
        listed.append({"name": name, "browser_download_url": url, "size": len(data),
                       "digest": "sha256:" + hashlib.sha256(data).hexdigest()})
    releases.setdefault(repo, []).insert(0, {"tag_name": tag, "published_at": stamp, "assets": listed})


def fake_json(url, timeout=20):
    repo = url.split("/repos/")[1].split("/releases")[0]
    return releases[repo][0] if url.endswith("/latest") else releases[repo]


def fake_download(url, dest, total_hint=0):
    with open(dest, "wb") as f:
        f.write(files[url])


real_http_json = appimage.http_json
appimage.http_json = fake_json
appimage.download = fake_download

print("The update source in the image (#70)")
INFO = "gh-releases-zsync|o|vito|latest|Vito-*-x86_64.AppImage.zsync"
one = image(info=INFO)
source = put("Vito-1.0-x86_64.AppImage", one)
check("repo and file pattern", appimage.appimage_source.embedded(source), ("o/vito", "Vito-*-x86_64.AppImage", False))
check("none", appimage.appimage_source.embedded(put("none", image())), ("", "", False))
check("nonsense is not a repo", appimage.appimage_source.embedded(put("odd", image(info="gh-releases-zsync|../..|a b|x"))), ("", "", False))
run(appimage.install_from, source, "Vito")
check("installing from a file fills it in", only()["repo"], "o/vito")
publish("o/vito", "v1", {"Vito-1.0-x86_64.AppImage": one})
run(appimage.run_set_repo, "vito", "")
run(appimage.run_check_updates)
check("cleared by hand stays cleared", only()["repo"], "")
run(appimage.run_set_repo, "vito", "https://github.com/o/vito")
check("and can be set again", only()["repo"], "o/vito")
check("a release link names it too", appimage.release_link("https://github.com/a/b/releases/download/v1%2B2/B.AppImage"),
      ("a/b", "v1+2", "B.AppImage"))
check("another link does not", appimage.release_link("https://example.org/B.AppImage"), ("", "", ""))

print("The menu entry")
text = entry_of()
target = os.path.join(appimage.APP_DIR, "Vito.AppImage")
for line in (f'Exec="{target}" serve %U', "MimeType=x-scheme-handler/vito;", "StartupWMClass=vito-main",
             "Comment=Voice in, text out", "Name[nl]=Vito NL", "[Desktop Action quit]", f'Exec="{target}" quit'):
    check("has " + line.replace(HOME, "~"), line in text.splitlines(), True)
for key in ("TryExec", "NoDisplay", "Icon=vito"):
    check("does not have " + key, key in text, False)
rec = {"id": "x", "name": "X", "file": '/a b/50% "x".AppImage'}


def exec_of(original):
    return next(line for line in appimage_desktop.build(rec, f"[Desktop Entry]\nExec={original}\n").splitlines()
                if line.startswith("Exec="))[5:]


PROGRAM = r'"/a b/50%% \\"x\\".AppImage"'
check("a path with odd characters", exec_of("x"), PROGRAM)
check("a quoted argument stays one", exec_of('x "a b" --c'), PROGRAM + ' "a b" --c')
check("variables stay in front", exec_of("env A=1 x --y"), "env A=1 " + PROGRAM + " --y")
check("another program is never started", exec_of("rm -rf /tmp/x").startswith(PROGRAM), True)
check("no entry in the image", appimage_desktop.build(rec, ""), appimage_desktop.plain(rec))

print("Entries from 2.6.3 and before")
records = appimage.load_records()
records[0].pop("entryHash")
records[0]["repo"] = ""
records[0]["repoCleared"] = False
appimage.save_records(records)
put(os.path.relpath(appimage.desktop_path(records[0]), HOME), appimage_desktop.plain(records[0]).encode())
appimage._invalidate_updates_cache()
run(appimage.run_check_updates)
check("are completed", "serve %U" in entry_of(), True)
check("and get their update source", only()["repo"], "o/vito")

print("Which file of a release")


def pick(names, **over):
    got, certain = appimage.choose_asset([{"name": n} for n in names], **over)
    return got["name"], certain


two = ["editor-2.0-x86_64.AppImage", "viewer-2.0-x86_64.AppImage"]
check("by the app's name", pick(two, name="Viewer"), (two[1], True))
check("by the file it came from", pick(two, previous="viewer-1.0-x86_64.AppImage", name="Suite"), (two[1], True))
check("by the developer's pattern", pick(two, pattern="viewer-*.AppImage", name="editor"), (two[1], True))
check("a guess is called one", pick(two, name="Suite")[1], False)
arches = ["app-aarch64.AppImage", "app-x86_64.AppImage"]
check("for x86_64", pick(arches, name="app"), (arches[1], True))
check("for ARM", pick(arches, name="app", arch="aarch64"), (arches[0], True))
check("no architecture in the name", pick(["App.AppImage", "App-arm64.AppImage"], name="app"), ("App.AppImage", True))
check("the plain build over a variant", pick(["App-debug.AppImage", "App.AppImage"], name="app"), ("App.AppImage", True))
try:
    pick(["app-aarch64.AppImage"], name="app")
    check("nothing for this machine is refused", False, True)
except RuntimeError:
    check("nothing for this machine is refused", True, True)

print("Updating")
two_ = image(ENTRY.replace("serve", "serve --new"), INFO, icon="two", pad=10)
publish("o/vito", "v2", {"Vito-2.0-x86_64.AppImage": two_, "Other-2.0-x86_64.AppImage": image(pad=99)},
        "2026-12-10T00:00:00Z", broken={"Vito-2.0-x86_64.AppImage": two_[:-3] + b"bad"})
appimage._invalidate_updates_cache()
found = run(appimage.run_check_updates)[0]
check("the update is found", [(u["id"], u["latest"]) for u in found], [("vito", "v2")])


def installed():
    with open(target, "rb") as f:
        return f.read()


done = run(appimage.run_update_ids, ["vito"])
check("a damaged download is refused", [e["ok"] for e in done if e["event"] == "ai-done"], [False])
check("and the app is still the old one", installed() == one, True)
check("with nothing left behind", os.listdir(appimage.APP_DIR), ["Vito.AppImage"])
files["https://github.com/o/vito/releases/download/v2/Vito-2.0-x86_64.AppImage"] = two_
done = run(appimage.run_update_ids, ["vito"])
check("a good one is installed", ([e["ok"] for e in done if e["event"] == "ai-done"], installed() == two_), ([True], True))
check("the menu entry follows", "serve --new %U" in entry_of(), True)
with open(only()["icon"], "rb") as f:
    check("and so does the icon", f.read(), b"\x89PNGtwo")

with open(appimage.desktop_path({"id": "vito"}), "a") as f:
    f.write("X-Mine=1\n")
three = image(info=INFO, pad=30)
publish("o/vito", "v3", {"Vito-3.0-x86_64.AppImage": three}, "2026-12-20T00:00:00Z")
run(appimage.run_update_ids, ["vito"])
check("an entry someone edited is kept", (installed() == three, "X-Mine=1" in entry_of()), (True, True))

wrong = image(info=INFO, machine=183, pad=40)
publish("o/vito", "v4", {"Vito-4.0.AppImage": wrong}, "2026-12-21T00:00:00Z")
run(appimage.run_update_ids, ["vito"])
check("a build for another machine is refused", installed() == three, True)

print("A project with several apps")
suite = {n: image(ENTRY.replace("Vito", n), pad=i) for i, n in enumerate(["Alpha", "Beta"], 1)}
publish("o/suite", "v1", {f"{n}-1.0.AppImage": d for n, d in suite.items()}, "2026-11-01T00:00:00Z")
run(appimage.install_from, put("b.AppImage", suite["Beta"]), "My thing")
run(appimage.run_set_repo, "my-thing", "o/suite")
new = {n: image(ENTRY.replace("Vito", n), pad=i) for i, n in enumerate(["Alpha", "Beta"], 50)}
publish("o/suite", "v2", {f"{n}-2.0.AppImage": d for n, d in new.items()}, "2030-01-01T00:00:00Z")
appimage._invalidate_updates_cache()
found = [u for u in run(appimage.run_check_updates)[0] if u["id"] == "my-thing"]
check("the installed build says which one it is", [u["url"].rsplit("/", 1)[1] for u in found], ["Beta-2.0.AppImage"])
records = appimage.load_records()
for r in records:
    if r["id"] == "my-thing":
        r["asset"] = ""
appimage.save_records(records)
releases["o/suite"] = releases["o/suite"][:1]
appimage._invalidate_updates_cache()
check("when nothing does, no update is offered",
      [u for u in run(appimage.run_check_updates)[0] if u["id"] == "my-thing"], [])

print("When GitHub does not answer (#76)")
gale = {v: image(ENTRY.replace("Vito", "Gale"), pad=v) for v in (1, 2)}
publish("o/gale", "v1", {"Gale-1.0.AppImage": gale[1]}, "2026-11-01T00:00:00Z")
run(appimage.install_from, put("Gale-1.0.AppImage", gale[1]), "Gale")
run(appimage.run_set_repo, "gale", "o/gale")
publish("o/gale", "v2", {"Gale-2.0.AppImage": gale[2]}, "2030-01-01T00:00:00Z")
appimage._invalidate_updates_cache()


def gale_updates():
    return [u["latest"] for u in run(appimage.run_check_updates)[0] if u["id"] == "gale"]


check("an update is found", gale_updates(), ["v2"])


def limit_used_up(url, timeout=20):
    raise OSError("HTTP Error 403: rate limit exceeded")


appimage.http_json = limit_used_up
os.utime(appimage.UPDATES_CACHE, (0, 0))
check("it is still offered when the next check fails", gale_updates(), ["v2"])
age = time.time() - os.stat(appimage.UPDATES_CACHE).st_mtime
check("and the check is asked again within minutes", 24 * 60 < age < 26 * 60, True)
appimage.http_json = fake_json

print("The GitHub login goes to api.github.com only (#76)")
sent = []


class Answer(io.BytesIO):
    def __enter__(self):
        return self

    def __exit__(self, *_):
        return False


real_urlopen = appimage.urllib.request.urlopen
appimage.urllib.request.urlopen = lambda req, timeout=0: sent.append(req.get_header("Authorization")) or Answer(b"{}")
appimage.github_login._token = "gho_" + "a" * 36
real_http_json("https://api.github.com/repos/o/vito/releases/latest")
real_http_json("https://codeberg.org/api/v1/repos/o/vito/releases")
appimage.urllib.request.urlopen = real_urlopen
appimage.github_login._token = None
check("sent with a question to GitHub's API, and nowhere else", sent, ["Bearer gho_" + "a" * 36, None])

source_mod = appimage.appimage_source

print("Links that name an update source")
for typed, want in [
        ("o/vito", "o/vito"), ("https://github.com/o/vito/releases", "o/vito"), ("", ""),
        ("https://gitlab.com/a/b/c/-/releases", "https://gitlab.com/a/b/c"),
        ("https://codeberg.org/a/b/releases/download/v1/B.AppImage", "https://codeberg.org/a/b"),
        ("https://codeberg.org/a/b.git", "https://codeberg.org/a/b"),
        ("https://example.org/dl/App.AppImage", "https://example.org/dl/App.AppImage"),
        ("http://example.org/dl/App.AppImage", None), ("not a link", None), ("file:///etc/passwd", None)]:
    check(repr(typed), source_mod.normalize(typed), want)

print("GitLab and Forgejo")
gitlab = [{"tag_name": "v9", "upcoming_release": True, "released_at": "2027-01-01T00:00:00Z", "assets": {"links": []}},
          {"tag_name": "v2", "released_at": "2026-12-10T00:00:00Z", "assets": {"links": [
              {"name": "Linux", "direct_asset_url": "https://gitlab.com/x/App.x86_64.AppImage"},
              {"name": "App.AppImage.sig", "direct_asset_url": "https://gitlab.com/x/App.AppImage.sig"}]}}]
forgejo = [{"tag_name": tag, "prerelease": "rc" in tag, "published_at": "",
            "assets": [{"name": "App.AppImage", "browser_download_url": "https://f/" + tag, "size": 5}] if has else []}
           for tag, has in (("v3-rc", True), ("v2", False), ("v1", True))]
asked = []


def fake_forge(url, timeout=20):
    asked.append(url)
    return gitlab if "/api/v4/" in url else forgejo


appimage.http_json = fake_forge
appimage.look_at = lambda url: {"url": url, "size": 77, "published": 0, "etag": "", "type": ""}
got = appimage.resolve_release("https://gitlab.com/group/sub/app")
check("GitLab: file and size", (got["tag"], got["assetName"], got["size"]), ("v2", "App.x86_64.AppImage", 77))
check("GitLab: nested project", "projects/group%2Fsub%2Fapp/releases" in asked[-1], True)
check("Forgejo: stable, with an AppImage", appimage.resolve_release("https://codeberg.org/a/b")["tag"], "v1")
check("Forgejo: with pre-releases", appimage.resolve_release("https://codeberg.org/a/b", prereleases=True)["tag"], "v3-rc")
check("an unknown host is asked", source_mod.detect("https://git.example.org/a/b", fake_forge, None), "forgejo")
try:
    appimage.resolve_release("https://codeberg.org/a/b", only="Other-*.AppImage")
    code = ""
except source_mod.SourceProblem as exc:
    code = exc.code
check("a typed file name that matches nothing says so", code, "pattern")

print("A fixed link")
here = {"data": image(entry=ENTRY.replace("Vito", "Fixed"), pad=5), "stamp": 1_700_000_000}
LINK = "https://example.org/Fixed.AppImage"


def look_here(url):
    return {"url": url, "size": len(here["data"]), "published": here["stamp"], "etag": "", "type": ""}


def download_here(url, dest, total_hint=0):
    with open(dest, "wb") as f:
        f.write(here["data"])


def fixed_updates():
    appimage._invalidate_updates_cache()
    return [u["id"] for u in run(appimage.run_check_updates)[0] if u["id"] == "fixed"]


appimage.look_at, appimage.download = look_here, download_here
run(appimage.install_from, put("f.AppImage", here["data"]), "Fixed")
check("is accepted", run(appimage.run_set_repo, "fixed", LINK)[0]["ok"], True)
check("the same file is no update", fixed_updates(), [])
here.update(data=image(entry=ENTRY.replace("Vito", "Fixed"), pad=6), stamp=1_900_000_000)
check("a new one is", fixed_updates(), ["fixed"])
check("and installs", [e["ok"] for e in run(appimage.run_update_ids, ["fixed"]) if e["event"] == "ai-done"], [True])
check("once", fixed_updates(), [])
sha1 = hashlib.sha1(here["data"]).hexdigest()
zsync = f"zsync: 0.6.2\nFilename: Fixed-2.0.AppImage\nLength: 5\nURL: Fixed-2.0.AppImage\nSHA-1: {sha1}\n\nbinary"
appimage.read_link = lambda url: zsync.encode()
got = appimage.resolve_link("https://example.org/dl/Fixed.zsync")
check("a zsync file names the AppImage", (got["url"], got["tag"], got["digest"]),
      ("https://example.org/dl/Fixed-2.0.AppImage", "2.0", "sha1:" + sha1))
try:
    source_mod.read_zsync("https://example.org/a.zsync", zsync.replace("URL: ", "URL: http://other.org/").encode())
    refused = False
except ValueError:
    refused = True
check("but not on an unprotected address", refused, True)

print("Start options")
saved = run(appimage.run_set_options, "vito", 'SCALE=2 --flag "two words"')[0]
check("the command to open it with", saved["command"],
      ["env", "SCALE=2", target, "serve", "--new", "--flag", "two words"])
check("an entry someone edited keeps the rest", "X-Mine=1" in entry_of(), True)
run(appimage.run_set_options, "vito", "--other")
check("new options replace the old", ("--flag" in entry_of(), "SCALE" in entry_of(), "--other %U" in entry_of()),
      (False, False, True))
run(appimage.run_set_options, "vito", "")
check("none leaves what the app says", f'Exec="{target}" serve --new %U' in entry_of().splitlines(), True)
check("an open quote is refused", run(appimage.run_set_options, "vito", 'a "b')[0]["ok"], False)
run(appimage.run_set_options, "fixed", "--keep")
records = appimage.load_records()
appimage.refresh_metadata(next(r for r in records if r["id"] == "fixed"))
check("they survive an update", "--keep" in entry_of("fixed"), True)

print("From a list of apps")
data = image(entry=ENTRY.replace("Vito", "Listed"))
RELEASE = [{"name": n, "size": len(data), "browser_download_url": "https://dl/" + n}
           for n in ("Listed-2.AppImage", "Other-2.AppImage")]
appimage.http_json = lambda url, timeout=20: {"tag_name": "v2", "published_at": "2026-12-01T00:00:00Z", "assets": RELEASE}
appimage.download = lambda url, dest, total_hint=0: open(dest, "wb").write(data)
events = run(appimage.run_install_source, "Something", {"repo": "o/things"})
check("which file is not guessed", events[-1]["event"], "error")
events = run(appimage.run_install_source, "Something", {"repo": "o/things", "file": "Listed-1.AppImage", "options": "--quiet"})
check("the file it was says enough", events[-1]["event"], "done")
check("options come along", ("--quiet" in entry_of("something"), only("something")["options"]), (True, "--quiet"))
run(appimage.run_uninstall, "something")
shutil.rmtree(HOME + "/.local/share/Trash")

print("Coming from Gear Lever")
theirs = put("Elsewhere.AppImage", image(entry=ENTRY.replace("Vito", "Else"), info=INFO))
lever = put(".local/share/applications/else.desktop",
            (f"[Desktop Entry]\nType=Application\nName=Else\nTryExec={theirs}\n"
             f"Exec=env A=1 {theirs} --theirs %U\nIcon=x\n").encode())
os.makedirs(HOME + "/.var/app/it.mijorus.gearlever/config")
put(".var/app/it.mijorus.gearlever/config/gearlever.conf",
    ("[app.%s.update_manager]\nmanager = CodebergUpdater\nrepo = a/b\nrepo_filename = App-*.AppImage\n"
     "allow_prereleases = yes\n" % hashlib.md5(theirs.encode()).hexdigest()).encode())
found = next((r for r in run(appimage.run_list)[0] if r["file"] == theirs), {})
check("an app outside the folder is found", found.get("name"), "Else")
check("with the source set there", [found.get(k) for k in ("repo", "pattern", "prerelease")],
      ["https://codeberg.org/a/b", "App-*.AppImage", True])
check("and opens the way its entry does", found.get("command"), ["env", "A=1", theirs, "--theirs"])
run(appimage.run_set_options, found["id"], "--mine")
with open(lever) as f:
    text = f.read()
check("options go into its own entry", ("--theirs --mine %U" in text, os.path.exists(appimage.desktop_path(found))),
      (True, False))

print("The folder, and moving a file into it")
folder = appimage.appimage_folder
check("the default", folder.current(), HOME + "/AppImages")
status = run(appimage.run_set_folder, "~/Apps/Images")[0]
check("another one is made and used", (status["ok"], status["folder"], status["isDefault"], os.path.isdir(status["folder"])),
      (True, HOME + "/Apps/Images", False, True))
blocked = put("a-file", b"x")
check("a file is no folder", run(appimage.run_set_folder, blocked)[0]["ok"], False)
check("nor is half a path", run(appimage.run_set_folder, "Apps")[0]["ok"], False)
check("and the choice stands", folder.current(), HOME + "/Apps/Images")
run(appimage.run_set_folder, "~/Second")
check("the one before is still looked through", HOME + "/Apps/Images" in folder.scanned(folder.current()), True)
appimage.APP_DIR = folder.current()

os.makedirs(HOME + "/Downloads")
moved = put("Downloads/Mover-1.0.AppImage", image(entry=ENTRY.replace("Vito", "Mover")))
data = open(moved, "rb").read()
other = put("Second/Mover.AppImage", b"someone else's file")
run(appimage.install_from, moved, "Mover", "", None, True)
rec = only("mover")
check("the download is gone and the app is there", (os.path.exists(moved), open(rec["file"], "rb").read() == data), (False, True))
check("executable, beside a file with its name", (os.access(rec["file"], os.X_OK), rec["file"], open(other, "rb").read()),
      (True, HOME + "/Second/Mover 2.AppImage", b"someone else's file"))
again = put("Downloads/Mover-1.1.AppImage", image(entry=ENTRY.replace("Vito", "Mover"), pad=9))
run(appimage.run_replace, "mover", again)
check("without moving the download stays", os.path.exists(again), True)
run(appimage.run_replace, "mover", again, True)
check("replacing can move too", (os.path.exists(again), os.path.getsize(rec["file"])), (False, only("mover")["sizeBytes"]))
run(appimage.run_replace, "mover", rec["file"], True)
check("an app is never moved onto itself", os.path.exists(rec["file"]), True)
link = HOME + "/Downloads/link.AppImage"
os.symlink(rec["file"], link)
check("a link or a listed app is not moved", (appimage.can_move(link, []), appimage.can_move(rec["file"], appimage.load_records())),
      (False, False))
kept = put("Downloads/Kept.AppImage", b"data")
real_replace = os.replace


def failing(src, dst):
    raise OSError("disk full")


os.replace = failing
try:
    appimage.place(kept, HOME + "/Second/Kept.AppImage", True)
except OSError:
    pass
os.replace = real_replace
check("a failed move gives the file back", (os.path.exists(kept), os.listdir(HOME + "/Second").count("Kept.AppImage.dsd-new")), (True, 0))
real_rename = os.rename
os.rename = failing     # as between two disks
appimage.place(kept, HOME + "/Second/Kept.AppImage", True)
os.rename = real_rename
check("a move to another disk", (os.path.exists(kept), os.path.exists(HOME + "/Second/Kept.AppImage")), (False, True))

print("An app that wrote its own menu entry when it was run (#74)")
ran = put("Downloads/Solo-1.0.AppImage", image(entry=ENTRY.replace("Vito", "Solo")))
own = os.path.join(appimage.DESKTOP_DIR, "org.solo.desktop")
with open(own, "w") as f:
    f.write('[Desktop Entry]\nType=Application\nName=Solo\nExec="%s" %%U\n' % ran)
check("it is listed", ran in [r["file"] for r in appimage.scan_adhoc(appimage.load_records())], True)
seen = run(appimage.run_inspect, ran)[0]
check("but is offered to install, not to replace itself", (seen["name"], seen["installed"]), ("Solo", None))
run(appimage.install_from, ran, "Solo")
check("installing puts it in the folder", os.path.dirname(only("solo")["file"]), appimage.APP_DIR)
check("the app's own entry and file are left alone", (os.path.exists(own), os.path.exists(ran)), (True, True))
check("after that the same file replaces it", run(appimage.run_inspect, ran)[0]["installed"]["id"], "solo")
loose = put(os.path.relpath(appimage.SCAN_DIRS[0], HOME) + "/Loose.AppImage", image(entry=ENTRY.replace("Vito", "Loose")))
check("a file already in the folder still counts as there", run(appimage.run_inspect, loose)[0]["installed"]["id"], "loose")

print("Removing")
run(appimage.run_uninstall, "vito")
trash = HOME + "/.local/share/Trash"
check("the file goes to the trash", (os.path.exists(target), os.listdir(trash + "/files")), (False, ["Vito.AppImage"]))
with open(trash + "/info/Vito.AppImage.trashinfo") as f:
    check("which knows where it was", f.read().splitlines()[1], "Path=" + target)
check("the entry is gone", os.path.exists(appimage.desktop_path({"id": "vito"})), False)

shutil.rmtree(HOME)
if failures:
    print(f"\n{len(failures)} failed")
    sys.exit(1)
print("\nall passed")
