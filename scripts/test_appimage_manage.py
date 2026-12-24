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


appimage.http_json = fake_json
appimage.download = fake_download

print("The update source in the image (#70)")
INFO = "gh-releases-zsync|o|vito|latest|Vito-*-x86_64.AppImage.zsync"
one = image(info=INFO)
source = put("Vito-1.0-x86_64.AppImage", one)
check("repo and file pattern", appimage.embedded_source(source), ("o/vito", "Vito-*-x86_64.AppImage"))
check("none", appimage.embedded_source(put("none", image())), ("", ""))
check("nonsense is not a repo", appimage.embedded_source(put("odd", image(info="gh-releases-zsync|../..|a b|x"))), ("", ""))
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

shutil.rmtree(HOME)
if failures:
    print(f"\n{len(failures)} failed")
    sys.exit(1)
print("\nall passed")
