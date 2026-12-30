#!/usr/bin/env python3
"""AppImage management for Dux Software Depot (Gearlever-style).

AppImages live in ~/AppImages or a folder of the user's choice; each install gets a desktop entry and an
icon extracted from the image, and a record in
~/.local/share/dankSoftwareDepot/appimages.json. Apps installed from a GitHub
repository track releases for updates.

Modes:
  --index                          search catalog (appimage.github.io, cached daily)
  --install <url-or-path> [name]   install from URL or local file  (NDJSON progress);
                                   ends with --move or --copy to say what
                                   becomes of a local file, as --replace does
  --install-github <owner/repo> [name]                             (NDJSON progress)
  --install-source <name> <json>   install from a list of apps: {repo, pattern,
                                   prerelease, file, options}       (NDJSON progress)
  --list                           registered AppImages (JSON)
  --check-updates                  pending updates for registered apps (JSON, cached 30 min)
  --update-ids <id...>             update registered apps            (NDJSON progress)
  --set-repo <id> [link] [pattern] [0|1]
                                   set/clear the update source: a project on
                                   GitHub, GitLab or Forgejo, or a fixed link;
                                   the file name to take; pre-releases (JSON)
  --set-options <id> [options]     NAME=value and arguments to start it with (JSON)
  --uninstall <id>                 move the file to the trash; remove entry, icon and record
  --inspect <path>                 name/version/icon of a file, and the app it
                                   would replace, without installing (JSON);
                                   a Flatpak bundle or .flatpakref is named as
                                   such, for flatpak_helper.py to take over
  --run <path>                     start a file where it is, installing nothing (JSON)
  --replace <id> <path>            put this file in place of a registered app
  --folder-status                  where AppImages go (JSON)
  --set-folder [path]              put new ones there; no path is the default (JSON)
  --handler-status                 are we the default for .appimage? (JSON)
  --handler-set / --handler-clear  become that default, or stop being it
  --handler-migrate                move an association from the pre-rename entry name
"""
import datetime
import fnmatch
import glob
import hashlib
import json
import os
import platform
import re
import shutil
import stat
import struct
import subprocess
import sys
import time
import urllib.parse
import urllib.request

import appimage_desktop
import appimage_folder
import appimage_source
import appimage_squashfs
import github_login
from appimage_source import SourceProblem, release_link  # noqa: F401


APP_DIR = appimage_folder.current()
SCAN_DIRS = appimage_folder.scanned(APP_DIR)
DATA_DIR = os.path.join(os.environ.get("XDG_DATA_HOME", os.path.expanduser("~/.local/share")), "dankSoftwareDepot")
DATA_FILE = os.path.join(DATA_DIR, "appimages.json")
CACHE_DIR = os.path.join(os.environ.get("XDG_CACHE_HOME", os.path.expanduser("~/.cache")), "dankSoftwareDepot")
FEED_CACHE = os.path.join(CACHE_DIR, "appimage-feed.json")
UPDATES_CACHE = os.path.join(CACHE_DIR, "appimage-updates.json")
# Why the last check could not offer an app its update, by id
PROBLEMS_CACHE = os.path.join(CACHE_DIR, "appimage-problems.json")
DESKTOP_DIR = os.path.expanduser("~/.local/share/applications")
ICON_DIR = os.path.expanduser("~/.local/share/icons")
FEED_URL = "https://appimage.github.io/feed.json"
DB_BASE = "https://appimage.github.io/database/"
UA = {"User-Agent": "dankSoftwareDepot/0.1"}


def emit(obj):
    print(json.dumps(obj), flush=True)


def load_records():
    try:
        with open(DATA_FILE) as f:
            records = json.load(f)
        return records if isinstance(records, list) else []
    except (OSError, ValueError):
        return []


def save_records(records):
    os.makedirs(DATA_DIR, exist_ok=True)
    tmp = DATA_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(records, f, indent=1)
    os.replace(tmp, DATA_FILE)


def slugify(name):
    slug = re.sub(r"[^a-z0-9]+", "-", (name or "appimage").lower()).strip("-")
    return slug or "appimage"


# What a file is, by its first bytes rather than its name (#41). Anything
# the file manager or the picker hands over used to be taken for an AppImage:
# a Flatpak bundle was copied into ~/Applications, marked executable and
# given a desktop entry that could never start it.
#
# An AppImage is an ELF runtime: type 2 marks itself "AI\x02" at offset 8 (type
# 1 "AI\x01"), and one built without the mark still has its squashfs right
# behind the runtime. A Flatpak bundle is a GVariant that opens with
# "flatpak\0"; a .flatpakref is a keyfile with a [Flatpak Ref] group.
FLATPAK_BUNDLE_MAGIC = b"flatpak\0"


def file_kind(path):
    """"appimage", "flatpak-bundle", "flatpakref", or "" for anything else."""
    try:
        with open(path, "rb") as f:
            head = f.read(4096)
    except OSError:
        return ""
    if head.startswith(b"\x7fELF"):
        if head[8:11] in (b"AI\x01", b"AI\x02"):
            return "appimage"
        try:
            appimage_squashfs.payload_offset(path)
            return "appimage"
        except (OSError, appimage_squashfs.SquashfsError, struct.error):
            return ""
    if head.startswith(FLATPAK_BUNDLE_MAGIC):
        return "flatpak-bundle"
    for line in head.decode("utf-8", "replace").splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            return "flatpakref" if line == "[Flatpak Ref]" else ""
    return ""


def not_an_appimage(path, kind):
    """The error for a file that is something else, naming what it is."""
    if kind == "flatpak-bundle":
        return "not an AppImage: %s is a Flatpak bundle" % os.path.basename(path)
    if kind == "flatpakref":
        return "not an AppImage: %s is a Flatpak reference" % os.path.basename(path)
    return "not an AppImage: " + os.path.basename(path)


def http_json(url, timeout=20):
    headers = {**UA, "Accept": "application/vnd.github+json", **github_login.headers_for(url)}
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.load(resp)


def fill_source(record):
    """Give a record without an update source the one in its image (#70).
    One that was cleared by hand stays cleared; an adopted record already had
    its chance when it was found. True when the record changed."""
    if record.get("repo") or record.get("repoCleared") or record.get("source") == "adopted":
        return False
    repo, _tag, asset = release_link(record.get("source"))
    found = found_source(record.get("file", ""))
    if repo:
        record["repo"] = repo
        record["asset"] = asset
        return True
    if not found.get("repo"):
        return False
    record.update(found)
    return True


def found_source(path):
    """The update source a file comes with: the one chosen in Gear Lever, or
    else the developer's. Its file pattern is looked up again at each check
    (see resolve_for), since a new build may bring a new one."""
    chosen = appimage_source.from_gearlever(path)
    if chosen:
        return chosen
    repo, _pattern, prerelease = appimage_source.embedded(path)
    return {"repo": repo, "pattern": "", "prerelease": prerelease, "forge": ""}


def find_desktop_for(file_path):
    """Existing desktop entry (e.g. written by Gearlever) pointing at this file."""
    for desktop in glob.glob(os.path.join(DESKTOP_DIR, "*.desktop")):
        try:
            with open(desktop, errors="replace") as f:
                content = f.read()
        except OSError:
            continue
        if file_path in content:
            name = ""
            icon = ""
            for line in content.splitlines():
                if line.startswith("Name=") and not name:
                    name = line[5:].strip()
                elif line.startswith("Icon=") and not icon:
                    icon = line[5:].strip()
            return {"path": desktop, "name": name, "icon": icon}
    return None


def resolve_icon_name(icon):
    """Desktop entries may reference a themed icon NAME — resolve it to a file."""
    if not icon:
        return ""
    if os.path.isabs(icon):
        return icon if os.path.isfile(icon) else ""
    bases = (
        os.path.expanduser("~/.local/share/icons"),
        os.path.expanduser("~/.local/share/pixmaps"),
        "/usr/share/icons/hicolor",
        "/usr/share/pixmaps",
    )
    for base in bases:
        for ext in ("png", "svg", "xpm"):
            direct = os.path.join(base, f"{icon}.{ext}")
            if os.path.isfile(direct):
                return direct
        matches = sorted(glob.glob(os.path.join(base, "**", f"{icon}.png"), recursive=True) +
                         glob.glob(os.path.join(base, "**", f"{icon}.svg"), recursive=True), reverse=True)
        if matches:
            return matches[0]
    return ""


def adhoc_icon(path, app_id, desktop_icon):
    """Icon for an unmanaged AppImage: themed desktop icon, previously
    extracted icon, or a one-time extraction from the image itself."""
    resolved = resolve_icon_name(desktop_icon)
    if resolved:
        return resolved
    for ext in ("png", "svg"):
        cached = os.path.join(ICON_DIR, f"dsd-appimage-{app_id}.{ext}")
        if os.path.isfile(cached):
            return cached
    marker = os.path.join(ICON_DIR, f".dsd-appimage-{app_id}.noicon")
    if os.path.exists(marker):
        return ""
    meta = extract_metadata(path, app_id)
    if meta.get("icon"):
        return meta["icon"]
    try:
        os.makedirs(ICON_DIR, exist_ok=True)
        with open(marker, "w"):
            pass
    except OSError:
        pass
    return ""


def files_with_an_entry():
    """AppImages elsewhere that have a menu entry of the user's own: put in
    the menu by Gear Lever without moving them, or by the app itself."""
    found = []
    for desktop in sorted(glob.glob(os.path.join(DESKTOP_DIR, "*.desktop"))):
        try:
            with open(desktop, errors="replace") as f:
                text = f.read()
        except OSError:
            continue
        path = appimage_desktop.program(text)
        if os.path.isabs(path) and os.path.isfile(path) and file_kind(path) == "appimage":
            found.append(path)
    return found


def scan_adhoc(records):
    """AppImage files already present in the app folders but not managed by
    us (e.g. installed by Gearlever or dropped in manually)."""
    known_files = {r.get("file") for r in records}
    known_ids = {r.get("id") for r in records}
    found = []
    paths = [path for directory in SCAN_DIRS
             for path in sorted(glob.glob(os.path.join(directory, "*.[Aa]pp[Ii]mage")))]
    for path in list(dict.fromkeys(paths + files_with_an_entry())):
        if path in known_files:
            continue
        stem = re.sub(r"\.appimage$", "", os.path.basename(path), flags=re.I)
        desktop = find_desktop_for(path)
        display = (desktop or {}).get("name") or stem
        app_id = slugify(display)
        if app_id in known_ids:
            app_id = slugify(stem)
            if app_id in known_ids:
                continue
        try:
            st = os.stat(path)
        except OSError:
            continue
        found.append({
            "id": app_id,
            "name": display,
            "file": path,
            "icon": adhoc_icon(path, app_id, (desktop or {}).get("icon", "")),
            **found_source(path),
            "tag": "",
            "managed": False,
            "installedAt": int(st.st_mtime),
            "sizeBytes": st.st_size,
        })
        known_ids.add(app_id)
    return found


# ── Catalog ──────────────────────────────────────────────────────────────────

def run_index():
    try:
        st = os.stat(FEED_CACHE)
        if time.time() - st.st_mtime < 24 * 3600:
            with open(FEED_CACHE) as f:
                print(f.read())
                return
    except OSError:
        pass
    entries = []
    try:
        feed = http_json(FEED_URL, timeout=30)
        for item in feed.get("items", []):
            name = item.get("name") or ""
            if not name:
                continue
            repo = ""
            download = ""
            for link in item.get("links") or []:
                if link.get("type") == "GitHub" and not repo:
                    repo = link.get("url") or ""
                elif link.get("type") == "Download" and not download:
                    download = link.get("url") or ""
            icons = item.get("icons") or []
            import html as htmlmod
            raw = (item.get("description") or "").strip()
            # Rows/search use plain text (single elided line can't render HTML)
            summary = " ".join(htmlmod.unescape(re.sub(r"<[^>]+>", " ", raw)).split())
            # The popup keeps basic structure: escape everything, then allow
            # a safe subset of tags back in
            desc = htmlmod.escape(htmlmod.unescape(raw))
            for tag in ("p", "ul", "ol", "li", "br"):
                desc = desc.replace(f"&lt;{tag}&gt;", f"<{tag}>").replace(f"&lt;/{tag}&gt;", f"</{tag}>")
                desc = desc.replace(f"&lt;{tag}/&gt;", f"<{tag}/>").replace(f"&lt;{tag} /&gt;", f"<{tag}/>")
            entries.append({
                "id": slugify(name),
                "name": name,
                "summary": summary,
                "descriptionHtml": desc if desc != summary else "",
                "screenshots": [DB_BASE + s for s in (item.get("screenshots") or [])[:8]],
                "homepage": download or ("https://github.com/" + repo if repo else ""),
                "iconUrl": (DB_BASE + icons[0]) if icons else "",
                "repo": repo,
                "download": download,
                "categories": item.get("categories") or [],
                "nl": name.lower(),
                "sl": summary.lower(),
            })
    except Exception:
        entries = []
    if entries:
        try:
            os.makedirs(CACHE_DIR, exist_ok=True)
            with open(FEED_CACHE, "w") as f:
                json.dump(entries, f)
        except OSError:
            pass
    json.dump(entries, sys.stdout)


# ── Install / update mechanics ───────────────────────────────────────────────

def _published(release):
    """When a release came out, as a unix time; 0 when it does not say."""
    try:
        stamp = (release.get("published_at") or "").replace("Z", "+00:00")
        return int(datetime.datetime.fromisoformat(stamp).timestamp())
    except (ValueError, TypeError):
        return 0


# Architectures as release files spell them, and the ELF machine each one is
ARCH_NAMES = {
    "x86_64": r"x86[_-]?64|amd64|x64",
    "aarch64": r"aarch64|arm64",
    "armhf": r"armhf|armv[67]l?|arm32",
    "i686": r"i[3-6]86|ia32|x86",
}
ELF_MACHINES = {62: "x86_64", 183: "aarch64", 40: "armhf", 3: "i686"}
# What a machine runs, best first
RUNS = {"x86_64": ("x86_64", "i686"), "aarch64": ("aarch64",), "armhf": ("armhf",), "i686": ("i686",)}


def machine_arch():
    name = platform.machine().lower()
    for arch, pattern in ARCH_NAMES.items():
        if re.fullmatch(pattern, name):
            return arch
    return name


def _asset_arch(name):
    for arch, pattern in ARCH_NAMES.items():
        if re.search(rf"(?<![a-z0-9])(?:{pattern})(?![a-z0-9])", name, re.I):
            return arch
    return ""


def _skeleton(name):
    """A release file's name with its version numbers taken out: what stays
    the same from one release to the next."""
    return re.sub(r"\d+(?:\.\d+)*", "#", _without_arch(name))


def _without_arch(name):
    name = re.sub(r"\.appimage$", "", name.lower())
    for pattern in ARCH_NAMES.values():
        name = re.sub(rf"(?<![a-z0-9])(?:{pattern})(?![a-z0-9])", "", name)
    return name


def _words(text):
    return set(re.findall(r"[a-z]+", re.sub(r"\bv?\d[\w.]*", " ", text.lower())))


def choose_asset(assets, arch="", pattern="", previous="", name="", only=""):
    """(asset, certain): the file in a release that is this app, for this
    machine. A release can hold several apps, or several builds of one.

    In order of weight: `pattern` is the developer's own (embedded in the
    image), `previous` the file the installed build came from, `name` what the
    app is called. `certain` is False when those leave more than one.
    `only` is a pattern someone typed, and nothing else will do.
    Raises when the release has nothing for this machine.
    """
    arch = arch or machine_arch()
    images = [a for a in assets if (a.get("name") or "").lower().endswith(".appimage")]
    if not images:
        raise SourceProblem("none", "no AppImage asset in latest release")
    if only:
        images = [a for a in images if fnmatch.fnmatchcase(a["name"].lower(), only.lower())]
        if not images:
            raise SourceProblem("pattern", "no file in the latest release matches " + only)
    pool = []
    # A file that names no architecture may be for any; it comes after one
    # that names ours, and check_download has the last word
    for wanted in RUNS.get(arch, (arch,))[:1] + ("",) + RUNS.get(arch, (arch,))[1:]:
        pool = [a for a in images if _asset_arch(a["name"]) == wanted]
        if pool:
            break
    if not pool:
        raise SourceProblem("arch", f"no AppImage for {arch} in latest release")
    if pattern:
        pool = [a for a in pool if fnmatch.fnmatchcase(a["name"].lower(), pattern.lower())] or pool
    if len(pool) > 1 and previous:
        pool = [a for a in pool if _skeleton(a["name"]) == _skeleton(previous)] or pool
    if len(pool) == 1:
        return pool[0], True
    wanted = _words(name)

    def score(asset):
        words = _words(_without_arch(asset["name"]))
        return len(words & wanted), -len(words - wanted)

    best = max(score(a) for a in pool)
    pool = [a for a in pool if score(a) == best]
    # The same file name twice over is one app in two versions, not two apps
    certain = best[0] > 0 and len({_skeleton(a["name"]) for a in pool}) == 1
    return pool[0], certain


def resolve_release(source, forge="", prereleases=False, **hints):
    """The latest release of a source, and which of its files to take;
    `hints` are choose_asset's."""
    if appimage_source.kind(source, forge) == "url":
        return resolve_link(source)
    release = appimage_source.newest(source, forge, prereleases, http_json)
    hints["name"] = hints.get("name") or source.split("/")[-1]
    asset, certain = choose_asset(release.get("assets") or [], **hints)
    url = asset.get("browser_download_url") or ""
    return {
        "tag": release.get("tag_name") or "",
        "url": url,
        # GitLab does not say how large a file is; its server does
        "size": asset.get("size") or _size_of(url),
        "assetName": asset.get("name") or "",
        "digest": asset.get("digest") or "",
        "published": _published(release),
        "certain": certain,
    }


def _size_of(url):
    try:
        return look_at(url)["size"]
    except (OSError, ValueError):
        return 0


def look_at(url):
    return appimage_source.look(url, UA)


def read_link(url):
    with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=20) as resp:
        return resp.read(64 * 1024)


def resolve_link(url):
    """A fixed link as a release. It has no tag; `state` stands for what is
    behind it now, and is what the next check compares."""
    if re.search(r"\.zsync$", url.split("?")[0], re.I):
        found = appimage_source.read_zsync(url, read_link(url))
        state, name = found["digest"], found["name"]
    else:
        found = look_at(url)
        # Not the ETag when there is anything else: servers of one download
        # network can each have their own
        state = f"{found['size']}/{found['published']}" if found["published"] else found["etag"] or str(found["size"])
        name = found["url"].split("?")[0].rsplit("/", 1)[-1]
    day = time.strftime("%Y-%m-%d", time.gmtime(found["published"])) if found["published"] else ""
    return {
        "tag": _version_from_filename(name) or day,
        "url": url if not found.get("digest") else found["url"],
        "size": found["size"],
        "assetName": name,
        "digest": found.get("digest", ""),
        "published": found["published"],
        "certain": True,
        "state": state,
    }


def resolve_for(record):
    """The latest release for an installed app. When its files leave doubt
    about which one the app is, the installed build says so: it is looked up
    among the project's releases by size and digest. Still in doubt, it
    raises — an update must never put a different app in place."""
    source, pattern, _pre = appimage_source.embedded(record.get("file", ""))
    if source.lower() != record["repo"].lower():
        pattern = ""

    def resolve(previous):
        return resolve_release(record["repo"], record.get("forge", ""), record.get("prerelease") is True,
                               pattern=pattern, previous=previous, name=record.get("name", ""),
                               only=record.get("pattern", ""))

    release = resolve(record.get("asset", ""))
    if release["certain"]:
        return release
    try:
        build = identify_build(record["repo"], record["file"], os.stat(record["file"]).st_size,
                               record.get("forge", ""))
    except OSError:
        build = None
    if build and build.get("asset"):
        release = resolve(build["asset"])
        if _skeleton(release["assetName"]) == _skeleton(build["asset"]):
            record["asset"] = release["assetName"]
            return release
    raise SourceProblem("several", "the release has several AppImages, and none is clearly this app")


def file_digest(path, algorithm="sha256"):
    """A file's checksum, written the way GitHub writes an asset's digest."""
    sha = hashlib.new(algorithm)
    with open(path, "rb") as f:
        while chunk := f.read(1024 * 1024):
            sha.update(chunk)
    return algorithm + ":" + sha.hexdigest()


def find_build(releases, size, digest):
    """The release a file of this size was downloaded from, or None.

    `digest` is called only when a size matches. Two builds can share a size,
    so an asset without a digest (GitHub has them since 2025) counts only
    when it is the single one of that size.
    """
    same_size = [(release, asset) for release in releases
                 for asset in release.get("assets") or []
                 if (asset.get("name") or "").lower().endswith(".appimage") and asset.get("size") == size]
    if not same_size:
        return None
    if any(asset.get("digest") for _release, asset in same_size):
        own = digest()
        for release, asset in same_size:
            if asset.get("digest") == own:
                return {"tag": release.get("tag_name") or "", "published": _published(release),
                        "asset": asset.get("name") or ""}
    undigested = [(release, asset) for release, asset in same_size if not asset.get("digest")]
    if len(same_size) == 1 and undigested:
        release, asset = undigested[0]
        return {"tag": release.get("tag_name") or "", "published": _published(release),
                "asset": asset.get("name") or ""}
    return None


def identify_build(repo, path, size, forge=""):
    """The release of `repo` this file is, or None when it is none of them
    or GitHub cannot be asked."""
    try:
        releases = appimage_source.releases(repo, forge, http_json)
        return find_build(releases, size, lambda: file_digest(path))
    except Exception:
        return None


def download(url, dest, total_hint=0):
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=60) as resp:
        total = int(resp.headers.get("Content-Length") or total_hint or 0)
        done = 0
        last_pct = -1
        with open(dest, "wb") as f:
            while True:
                chunk = resp.read(256 * 1024)
                if not chunk:
                    break
                f.write(chunk)
                done += len(chunk)
                pct = int(done * 100 / total) if total else 0
                if pct != last_pct:
                    last_pct = pct
                    emit({"event": "progress", "percent": pct, "bytes": done, "total": total})
    if total and done != total:
        raise RuntimeError("the download is incomplete")


def check_download(path, release):
    """Raise unless `path` is the file the release describes, and one this
    machine can run. Called before it takes the place of a working app."""
    if release.get("size") and os.path.getsize(path) != release["size"]:
        raise RuntimeError("the download is incomplete")
    algorithm = (release.get("digest") or "").partition(":")[0]
    if algorithm in ("sha256", "sha1") and file_digest(path, algorithm) != release["digest"]:
        raise RuntimeError("the download does not match the release's checksum")
    if file_kind(path) != "appimage":
        raise RuntimeError("the download is not an AppImage")
    built_for = foreign_arch(path)
    if built_for:
        raise RuntimeError(f"the download is for {built_for}, not for this machine")


def foreign_arch(path):
    """The architecture an AppImage is for when this machine cannot run it,
    or "" when it can or nobody knows."""
    try:
        with open(path, "rb") as f:
            built_for = ELF_MACHINES.get(struct.unpack_from("<H", f.read(20), 18)[0], "")
    except (OSError, struct.error):
        return ""
    runs = RUNS.get(machine_arch())
    return built_for if built_for and runs and built_for not in runs else ""


def extract_metadata(appimage_path, app_id):
    """Best-effort icon + desktop info, read straight out of the image's
    squashfs. Nothing in the file is run: --appimage-extract would execute
    its embedded runtime, which is the file's own code, and this is called
    for files that were only opened, or found lying in ~/AppImages."""
    info = {"icon": "", "desktopName": "", "categories": "", "version": "", "entry": ""}
    try:
        with appimage_squashfs.Image(appimage_path) as image:
            desktops = [n for n in image.listdir() if n.endswith(".desktop")]
            icon_name = ""
            if desktops:
                text = (image.read(desktops[0]) or b"").decode("utf-8", "replace")
                info["entry"] = text
                for line in text.splitlines():
                    if line.startswith("Name=") and not info["desktopName"]:
                        info["desktopName"] = line.strip()[5:]
                    elif line.startswith("Icon=") and not icon_name:
                        icon_name = line.strip()[5:]
                    elif line.startswith("Categories=") and not info["categories"]:
                        info["categories"] = line.strip()[11:]
                    elif line.startswith("X-AppImage-Version=") and not info["version"]:
                        info["version"] = line.strip()[19:]
            candidates = [".DirIcon"]
            if icon_name and "/" not in icon_name:
                candidates += [f"{icon_name}.png", f"{icon_name}.svg"]
                candidates += [p for p in image.walk("usr/share/icons")
                               if os.path.basename(p) in (f"{icon_name}.png", f"{icon_name}.svg")]
            for cand in candidates:
                data = image.read(cand)
                if not data:
                    continue
                # .DirIcon carries no extension; the bytes say which it is
                is_svg = cand.endswith(".svg") or b"<svg" in data[:1024]
                if not is_svg and not data.startswith(b"\x89PNG"):
                    continue
                os.makedirs(ICON_DIR, exist_ok=True)
                dest = os.path.join(ICON_DIR, f"dsd-appimage-{app_id}{'.svg' if is_svg else '.png'}")
                with open(dest, "wb") as f:
                    f.write(data)
                info["icon"] = dest
                break
    except Exception:
        pass
    return info


def desktop_path(record):
    return os.path.join(DESKTOP_DIR, f"dsd-appimage-{record['id']}.desktop")


def _entry_hash(text):
    return hashlib.sha256(text.encode()).hexdigest()


def write_desktop(record, entry=""):
    """Write the app's menu entry, from the one in its image. The record
    remembers what was written, so an entry someone edits is recognised."""
    os.makedirs(DESKTOP_DIR, exist_ok=True)
    path = desktop_path(record)
    text = appimage_desktop.build(record, entry)
    tmp = path + ".dsd-tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(tmp, path)
    record["entryHash"] = _entry_hash(text)
    try:
        # What makes the file types and links in the entry count
        subprocess.run(["update-desktop-database", "-q", DESKTOP_DIR],
                       capture_output=True, timeout=20)
    except (OSError, subprocess.SubprocessError):
        pass
    return path


def entry_untouched(record):
    """Whether the menu entry is there and still as the depot wrote it."""
    try:
        with open(desktop_path(record), encoding="utf-8", errors="replace") as f:
            text = f.read()
    except OSError:
        return False
    if record.get("entryHash"):
        return _entry_hash(text) == record["entryHash"]
    return text == appimage_desktop.plain(record)


def refresh_metadata(record, create=False):
    """Bring icon, version and menu entry in line with the file as it is now.
    An entry someone edited is left alone, and so is an app that has another
    program's entry; `create` writes one for an app that has none at all."""
    untouched = entry_untouched(record)
    if not untouched and create:
        untouched = not os.path.exists(desktop_path(record)) and find_desktop_for(record["file"]) is None
    old_icon = record.get("icon", "")
    meta = extract_metadata(record["file"], record["id"])
    record["version"] = meta["version"]
    if meta["icon"]:
        record["icon"] = meta["icon"]
    if meta["categories"]:
        record["categories"] = meta["categories"]
    if not untouched:
        return
    write_desktop(record, meta["entry"])
    # The icon went from .png to .svg or back: the other one is ours and unused
    if old_icon != record.get("icon") and old_icon.startswith(os.path.join(ICON_DIR, "dsd-appimage-")):
        try:
            os.unlink(old_icon)
        except OSError:
            pass


def bring_up_to_date(record):
    """What records from 2.6.3 and before lack: the update source in the image, and
    a menu entry made from the app's own. True when the record changed."""
    if not os.path.isfile(record.get("file", "")):
        return False
    changed = fill_source(record)
    if not record.get("entryHash") and entry_untouched(record):
        refresh_metadata(record)
        changed = True
    return changed


def can_move(src, records):
    """Whether installing this file may take it from where it is: a plain
    file, in a folder that lets it go, that no listed app runs from."""
    return (os.path.isfile(src) and not os.path.islink(src)
            and os.access(os.path.dirname(os.path.abspath(src)), os.W_OK)
            and not any(_same_file(src, r.get("file", "")) for r in records))


def _same_file(a, b):
    try:
        return os.path.samefile(a, b)
    except OSError:
        return False


def place(src, dest, move):
    """Put a file at `dest`, all of it or nothing, and make it executable.
    A copy is made beside it first, so a failure halfway leaves what was
    there; the original goes only once its copy is in place."""
    if not _same_file(src, dest):
        staging = dest + ".dsd-new"
        try:
            try:
                if not move:
                    raise OSError
                os.rename(src, staging)
            except OSError:     # to be copied, or on another disk
                shutil.copyfile(src, staging)
                if move:
                    with open(staging, "rb") as f:
                        os.fsync(f.fileno())
            os.replace(staging, dest)
        except OSError:
            if os.path.exists(src):
                _discard(staging)
            elif os.path.exists(staging):
                os.rename(staging, src)
            raise
        if move:
            _discard(src)
    os.chmod(dest, os.stat(dest).st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


def _free_path(folder, name, src):
    """A path for a new app that no other file has: a chosen folder may be
    one that holds more than AppImages."""
    base = name.replace("/", "-")
    for i in range(1, 1000):
        path = os.path.join(folder, base + (f" {i}" if i > 1 else "") + ".AppImage")
        if not os.path.lexists(path) or _same_file(path, src):
            return path
    raise OSError("no free name for " + base)


def install_from(source, name, repo="", release=None, move=False, extra=None):
    display = name or os.path.basename(source).replace(".AppImage", "").replace(".appimage", "")
    app_id = slugify(display)
    records = load_records()
    if any(r["id"] == app_id for r in records):
        emit({"event": "error", "message": "already installed", "id": app_id})
        return
    try:
        os.makedirs(APP_DIR, exist_ok=True)
        dest = _free_path(APP_DIR, display, os.path.expanduser(source))
    except OSError as exc:
        emit({"event": "error", "message": str(exc)})
        sys.exit(1)
    emit({"event": "start", "id": app_id, "name": display})
    if re.match(r"^https?://", source):
        # Beside the target until it is known to be good
        staging = dest + ".dsd-new"
        try:
            download(source, staging, (release or {}).get("size", 0))
            kind = file_kind(staging)
            if kind != "appimage":
                # A link is only known for what it is once it is here
                raise RuntimeError(not_an_appimage(source.split("?")[0], kind))
            if release:
                check_download(staging, release)
            os.chmod(staging, os.stat(staging).st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
            os.replace(staging, dest)
        except Exception as exc:
            _discard(staging)
            emit({"event": "error", "message": str(exc)})
            sys.exit(1)
    else:
        src = os.path.expanduser(source)
        if not os.path.isfile(src):
            emit({"event": "error", "message": "file not found: " + src})
            return
        kind = file_kind(src)
        if kind != "appimage":
            emit({"event": "error", "message": not_an_appimage(src, kind)})
            sys.exit(1)
        try:
            place(src, dest, move and can_move(src, records))
        except OSError as exc:
            emit({"event": "error", "message": str(exc)})
            sys.exit(1)
    meta = extract_metadata(dest, app_id)
    record = {
        "id": app_id,
        "name": display,
        "file": dest,
        "icon": meta.get("icon", ""),
        "categories": meta.get("categories", ""),
        "version": meta.get("version", ""),
        "repo": repo,
        "tag": (release or {}).get("tag", ""),
        "asset": (release or {}).get("assetName", ""),
        "digest": (release or {}).get("digest", ""),
        "source": source if re.match(r"^https?://", source) else "file",
        "installedAt": int(time.time()),
        "sizeBytes": os.path.getsize(dest),
        **(extra or {}),
    }
    if not repo and fill_source(record):
        record["tag"] = release_link(source)[1]
    write_desktop(record, meta["entry"])
    # Read again: a download takes long enough for the list to have changed
    records = [r for r in load_records() if r["id"] != app_id]
    records.append(record)
    save_records(records)
    _invalidate_updates_cache()
    emit({"event": "done", "ok": True, "record": record})


def _discard(path):
    try:
        os.unlink(path)
    except OSError:
        pass


def run_install_github(repo, name):
    try:
        release = resolve_release(repo, name=name)
    except Exception as exc:
        emit({"event": "error", "message": f"release lookup failed: {exc}"})
        return
    install_from(release["url"], name or repo.split("/")[-1], repo=repo, release=release)


def run_install_source(name, wanted):
    """Install what an entry in a list of apps names (app_list.py). Unlike a
    press on one app, nobody looks at which file is taken, so a release that
    leaves doubt about it is not guessed at."""
    repo, forge = appimage_source.normalize(wanted.get("repo")), ""
    options = wanted.get("options") or ""
    try:
        appimage_desktop.parse_options(options)
        if not repo:
            raise RuntimeError("no update source")
        if not appimage_source.kind(repo):
            forge = appimage_source.detect(repo, http_json, look_at)
            if not forge:
                raise RuntimeError("no releases or download found there")
        prerelease = wanted.get("prerelease") is True
        pattern = wanted.get("pattern") or ""
        release = resolve_release(repo, forge, prerelease, name=name, only=pattern,
                                  previous=wanted.get("file") or "")
        if not release["certain"]:
            raise SourceProblem("several", "the release has several AppImages, and none is clearly this app")
    except Exception as exc:
        emit({"event": "error", "message": str(exc)})
        sys.exit(1)
    install_from(release["url"], name, repo=repo, release=release,
                 extra={"forge": forge, "pattern": pattern, "prerelease": prerelease, "options": options,
                        "remoteState": release.get("state", "")})


def _invalidate_updates_cache():
    try:
        os.unlink(UPDATES_CACHE)
    except OSError:
        pass


def run_list():
    records = load_records()
    for record in records:
        if not os.path.isfile(record.get("file", "")):
            record["missing"] = True
        else:
            record["sizeBytes"] = os.path.getsize(record["file"])
            record["managed"] = True
    records = [r for r in records if not r.get("missing")]
    records += scan_adhoc(records)
    try:
        with open(PROBLEMS_CACHE) as f:
            problems = json.load(f)
    except (OSError, ValueError):
        problems = {}
    for record in records:
        record["problem"] = problems.get(record["id"], "") if record.get("repo") else ""
        record["command"] = launch_command(record)
    json.dump(records, sys.stdout)


def launch_command(record):
    """What starts this app the way its menu entry does, options and all."""
    for desktop in [desktop_path(record)] + entries_for(record["file"]):
        try:
            with open(desktop, errors="replace") as f:
                return appimage_desktop.command(f.read(), record["file"])
        except OSError:
            continue
    return [record["file"]]


def entries_for(file_path):
    """The user's menu entries that start this file."""
    return [d for d in sorted(glob.glob(os.path.join(DESKTOP_DIR, "*.desktop")))
            if _runs_file(_desktop_fields(d), file_path)]


def _replaced_outside(record, st):
    """Whether the file is no longer the build this record was written for.

    The app's own updater, Gearlever or a manual copy can swap the file
    without telling us, and then the stored tag describes a build that is
    gone. Size is the strong signal; a mtime well past our own write catches
    a same-size rebuild.
    """
    size = record.get("sizeBytes")
    if size and st.st_size != size:
        return True
    installed = record.get("installedAt") or 0
    return bool(installed) and int(st.st_mtime) > installed + 60


def judge_update(record, release, st, digest=lambda: "", identify=lambda: None):
    """Whether `release` is newer than the file behind `record`.

    `digest` gives the file's digest and `identify` the release it came from;
    both cost something, so they are called only when the record cannot say.

    Returns (newer, changed): changed is True when the record was brought in
    line with the file, and wants saving.
    """
    managed = record.get("managed", True) and record.get("tag")
    if managed and not _replaced_outside(record, st):
        # A rolling release keeps its tag, "continuous", and changes its file
        rebuilt = bool(record.get("digest") and release.get("digest")) and record["digest"] != release["digest"]
        return bool(release["tag"]) and (release["tag"] != record.get("tag") or rebuilt), False
    changed = False
    if managed:
        record["sizeBytes"] = st.st_size
        record["installedAt"] = int(st.st_mtime)
        changed = True
        record["tag"] = ""
        record["digest"] = ""
    if release["size"] and st.st_size == release["size"] \
            and (not release.get("digest") or digest() == release["digest"]):
        # The release asset itself: that build is here
        record["tag"] = release["tag"]
        record["digest"] = release.get("digest", "")
        return False, True
    build = identify()
    if build and build["tag"] != release["tag"]:
        newer = release["published"] > build["published"]
        if newer:
            record["tag"] = build["tag"]
        # A build from after the latest release is a pre-release. Its tag is
        # not kept: it differs from the latest, which reads as an update
        return newer, changed or newer
    # Not a published build, so its date has to do. That is when the file was
    # downloaded, which can be long after the build came out (#69)
    newer = release["published"] > 0 and release["published"] > int(st.st_mtime) + 60
    return newer, changed


def judge_link(record, release, st):
    """judge_update for a fixed link, where there is no tag to go by."""
    if record.get("remoteState") and not _replaced_outside(record, st):
        return release["state"] != record["remoteState"], False
    if release["digest"]:
        same = file_digest(record["file"], release["digest"].partition(":")[0]) == release["digest"]
    else:
        same = bool(release["size"]) and st.st_size == release["size"]
    if same:
        record.update(remoteState=release["state"], tag=release["tag"],
                      sizeBytes=st.st_size, installedAt=int(st.st_mtime))
        return False, True
    return not release["published"] or release["published"] > int(st.st_mtime) + 60, False


def run_check_updates():
    try:
        st = os.stat(UPDATES_CACHE)
        if time.time() - st.st_mtime < 30 * 60:
            with open(UPDATES_CACHE) as f:
                print(f.read())
                return
    except OSError:
        pass
    # What the last check found, kept for an app this one cannot reach (#76)
    try:
        with open(UPDATES_CACHE) as f:
            before = {u["id"]: u for u in json.load(f)}
    except (OSError, ValueError, TypeError, KeyError):
        before = {}
    failed = False
    updates = []
    problems = {}
    records = load_records()
    dirty = False
    for record in records:
        dirty = bring_up_to_date(record) or dirty
    for record in records + scan_adhoc(records):
        repo = record.get("repo")
        if not repo:
            continue
        known_asset = record.get("asset")
        try:
            release = resolve_for(record)
        except SourceProblem as exc:
            problems[record["id"]] = exc.code
            continue
        except Exception:
            # Offline, or GitHub's limit is used up: not the same as no update
            failed = True
            if record["id"] in before:
                updates.append(before[record["id"]])
            continue
        dirty = dirty or record.get("asset") != known_asset
        try:
            st = os.stat(record["file"])
        except OSError:
            continue
        if "state" in release:
            newer, changed = judge_link(record, release, st)
        else:
            newer, changed = judge_update(
                record, release, st,
                digest=lambda: file_digest(record["file"]),
                identify=lambda: identify_build(repo, record["file"], st.st_size, record.get("forge", "")))
        if changed and any(r is record for r in records):
            # Replaced behind our back: the version and menu entry are old too
            refresh_metadata(record)
        dirty = dirty or changed
        if newer:
            updates.append({
                "id": record["id"],
                "name": record["name"],
                "current": record.get("tag") or record.get("version") or "?",
                "latest": release["tag"] or "?",
                "url": release["url"],
                "size": release["size"],
            })
    if dirty:
        save_records(records)
    try:
        os.makedirs(CACHE_DIR, exist_ok=True)
        with open(UPDATES_CACHE, "w") as f:
            json.dump(updates, f)
        if failed:
            # Asked again in 5 minutes rather than 30
            stamp = time.time() - 25 * 60
            os.utime(UPDATES_CACHE, (stamp, stamp))
        with open(PROBLEMS_CACHE, "w") as f:
            json.dump(problems, f)
    except OSError:
        pass
    json.dump(updates, sys.stdout)


def run_update_ids(ids):
    records = load_records()
    adopted = False
    by_id = {r["id"]: r for r in records}
    for adhoc in scan_adhoc(records):
        if adhoc["id"] in ids and adhoc["id"] not in by_id:
            adhoc.pop("managed", None)
            adhoc["source"] = "adopted"
            records.append(adhoc)
            by_id[adhoc["id"]] = adhoc
            adopted = True
    if adopted:
        save_records(records)
    for app_id in ids:
        record = by_id.get(app_id)
        if not record or not record.get("repo"):
            emit({"event": "ai-done", "id": app_id, "ok": False, "message": "not updatable"})
            continue
        emit({"event": "ai-start", "id": app_id, "name": record["name"]})
        tmp = record["file"] + ".dsd-new"
        try:
            release = resolve_for(record)
            download(release["url"], tmp, release["size"])
            check_download(tmp, release)
            os.chmod(tmp, os.stat(tmp).st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
            running = is_running(record["file"])
            os.replace(tmp, record["file"])
            record["digest"] = release["digest"]
            record["remoteState"] = release.get("state", "")
            record["tag"] = release["tag"]
            record["asset"] = release["assetName"]
            record["installedAt"] = int(time.time())
            record["sizeBytes"] = os.path.getsize(record["file"])
            save_records(records)
            try:
                refresh_metadata(record)
                save_records(records)
            except OSError:
                pass    # the update itself is in place
            emit({"event": "ai-done", "id": app_id, "ok": True, "tag": release["tag"], "running": running})
        except Exception as exc:
            _discard(tmp)
            emit({"event": "ai-done", "id": app_id, "ok": False, "message": str(exc)})
    _invalidate_updates_cache()
    emit({"event": "done", "ok": True})


def is_running(path):
    """Whether the app is open. Replacing its file is safe — it keeps the one
    it started from — but it stays the old version until it is restarted."""
    for link in glob.glob("/proc/[0-9]*/exe"):
        try:
            if os.readlink(link) == path:
                return True
        except OSError:
            continue
    return False


def find_or_adopt(app_id, records):
    """The record for an id. An app that is only found, not registered, is
    registered now, so that what is set for it sticks."""
    record = next((r for r in records if r["id"] == app_id), None)
    if record:
        return record
    for adhoc in scan_adhoc(records):
        if adhoc["id"] == app_id:
            adhoc.pop("managed", None)
            adhoc["source"] = "adopted"
            records.append(adhoc)
            return adhoc
    return None


def run_set_repo(app_id, link, pattern="", prerelease=False):
    repo = appimage_source.normalize(link)
    if repo is None:
        json.dump({"ok": False, "error": "not a project or an https download link"}, sys.stdout)
        return
    records = load_records()
    record = find_or_adopt(app_id, records)
    if not record:
        json.dump({"ok": False, "error": "app not found"}, sys.stdout)
        return
    changed = dict(record)
    if repo.lower() != (record.get("repo") or "").lower():
        changed.update(asset=release_link(link)[2], forge="", remoteState="")
    # Cleared by hand is a choice; the source in the image must not undo it
    changed.update(repo=repo, repoCleared=not repo, pattern=pattern.strip(), prerelease=bool(prerelease))
    latest = problem = ""
    if repo:
        try:
            if not appimage_source.kind(repo, changed.get("forge", "")):
                changed["forge"] = appimage_source.detect(repo, http_json, look_at)
                if not changed["forge"]:
                    raise RuntimeError("no releases or download found there")
            latest = resolve_for(changed)["tag"]
        except SourceProblem as exc:
            # The project is right, only the file is not settled: kept, and
            # the window asks for its name
            problem = exc.code
            if problem != "several":
                json.dump({"ok": False, "error": str(exc), "problem": problem}, sys.stdout)
                return
        except Exception as exc:
            json.dump({"ok": False, "error": str(exc)}, sys.stdout)
            return
    else:
        changed.update(tag="", pattern="", prerelease=False, forge="")
    record.update(changed)
    save_records(records)
    _invalidate_updates_cache()
    json.dump({"ok": True, "repo": repo, "latestTag": latest, "problem": problem,
               "pattern": record["pattern"], "prerelease": record["prerelease"]}, sys.stdout)


def run_set_options(app_id, options):
    """Start options for an app: NAME=value settings, then arguments. They go
    into its menu entry, whoever wrote that, and are kept through updates."""
    options = " ".join(options.split("\n")).strip()
    try:
        appimage_desktop.parse_options(options)
    except ValueError as exc:
        json.dump({"ok": False, "error": str(exc)}, sys.stdout)
        return
    records = load_records()
    record = find_or_adopt(app_id, records)
    if not record:
        json.dump({"ok": False, "error": "app not found"}, sys.stdout)
        return
    before = record.get("options", "")
    ours = entry_untouched(record)
    others = [d for d in entries_for(record["file"]) if not (ours and d == desktop_path(record))]
    try:
        for desktop in others:
            with open(desktop, encoding="utf-8", errors="surrogateescape") as f:
                text = appimage_desktop.change_options(f.read(), before, options)
            tmp = desktop + ".dsd-tmp"
            with open(tmp, "w", encoding="utf-8", errors="surrogateescape") as f:
                f.write(text)
            shutil.copymode(desktop, tmp)
            os.replace(tmp, desktop)
        record["options"] = options
        if ours or not others:
            write_desktop(record, extract_metadata(record["file"], record["id"])["entry"])
    except OSError as exc:
        json.dump({"ok": False, "error": str(exc)}, sys.stdout)
        return
    save_records(records)
    json.dump({"ok": True, "options": options, "command": launch_command(record)}, sys.stdout)


def trash(path):
    """Move a file to the trash; deleted only where there is no trash to be
    had. The user's own trash directly when it is on the same disk, `gio`
    for another one."""
    base = os.path.join(os.environ.get("XDG_DATA_HOME", os.path.expanduser("~/.local/share")), "Trash")
    info = ""
    try:
        for part in ("files", "info"):
            os.makedirs(os.path.join(base, part), mode=0o700, exist_ok=True)
        stem, ext = os.path.splitext(os.path.basename(path))
        for i in range(1, 1000):
            name = stem + (f".{i}" if i > 1 else "") + ext
            try:
                fd = os.open(os.path.join(base, "info", name + ".trashinfo"), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
            except FileExistsError:
                continue
            info = os.path.join(base, "info", name + ".trashinfo")
            with os.fdopen(fd, "w") as f:
                f.write(f"[Trash Info]\nPath={urllib.parse.quote(path)}\n"
                        f"DeletionDate={time.strftime('%Y-%m-%dT%H:%M:%S')}\n")
            if os.path.lexists(os.path.join(base, "files", name)):
                _discard(info)
                continue
            os.rename(path, os.path.join(base, "files", name))
            return True
    except OSError:
        if info:
            _discard(info)
    try:
        subprocess.run(["gio", "trash", "--", path], capture_output=True, timeout=60)
        if not os.path.lexists(path):
            return True
    except (OSError, subprocess.SubprocessError):
        pass
    _discard(path)
    return False


AUTOSTART_DIR = os.path.join(os.environ.get("XDG_CONFIG_HOME", os.path.expanduser("~/.config")), "autostart")


def _desktop_fields(path):
    fields = {}
    try:
        with open(path, errors="replace") as f:
            for line in f:
                key, sep, value = line.partition("=")
                if sep and key.strip() not in fields:
                    fields[key.strip()] = value.strip()
    except OSError:
        pass
    return fields


def _runs_file(fields, file_path):
    """Exec/TryExec starts this very file — quoted or not, but not a longer
    path that merely begins with it."""
    pattern = re.compile(r"(?:^|[\s\"'])" + re.escape(file_path) + r"(?:$|[\s\"'])")
    return any(pattern.search(fields.get(key, "")) for key in ("Exec", "TryExec"))


def _remove_entries_for(file_path):
    """Every launcher and autostart entry that starts this AppImage. Many
    AppImages write their own (Vito puts vito.desktop next to ours), and each
    one left behind is a launcher item that no longer starts anything. A
    themed icon such an entry brought along goes too, once no remaining entry
    in the user's own folders asks for that name."""
    icons = set()
    for directory in (DESKTOP_DIR, AUTOSTART_DIR):
        for desktop in glob.glob(os.path.join(directory, "*.desktop")):
            fields = _desktop_fields(desktop)
            if not _runs_file(fields, file_path):
                continue
            try:
                os.unlink(desktop)
            except OSError:
                continue
            icon = fields.get("Icon", "")
            if icon and "/" not in icon:
                icons.add(icon)
    if not icons:
        return
    data_dirs = [os.environ.get("XDG_DATA_HOME", os.path.expanduser("~/.local/share"))]
    data_dirs += os.environ.get("XDG_DATA_DIRS", "/usr/local/share:/usr/share").split(":")
    for directory in [os.path.join(d, "applications") for d in data_dirs if d] + [AUTOSTART_DIR]:
        for desktop in glob.glob(os.path.join(directory, "**", "*.desktop"), recursive=True):
            icons.discard(_desktop_fields(desktop).get("Icon", ""))
            if not icons:
                return
    for icon in icons:
        for ext in ("png", "svg", "xpm"):
            candidates = glob.glob(os.path.join(ICON_DIR, "hicolor", "*", "apps", f"{icon}.{ext}"))
            candidates.append(os.path.join(ICON_DIR, f"{icon}.{ext}"))
            for path in candidates:
                try:
                    os.unlink(path)
                except OSError:
                    pass


def run_uninstall(app_id):
    records = load_records()
    keep = []
    removed = None
    for record in records:
        if record["id"] == app_id:
            removed = record
        else:
            keep.append(record)
    if not removed:
        for adhoc in scan_adhoc(records):
            if adhoc["id"] == app_id:
                removed = adhoc
                break
    if not removed:
        json.dump({"ok": False, "error": "not found"}, sys.stdout)
        return
    if removed.get("file"):
        _remove_entries_for(removed["file"])
    if removed.get("file") and os.path.isfile(removed["file"]):
        trash(removed["file"])
    for path in (removed.get("icon"),
                 os.path.join(DESKTOP_DIR, f"dsd-appimage-{app_id}.desktop")):
        try:
            if path:
                os.unlink(path)
        except OSError:
            pass
    save_records(keep)
    _invalidate_updates_cache()
    json.dump({"ok": True}, sys.stdout)


# ── Double-clicked AppImages ───────────────────────────────────────────────
# A file arriving from the file manager is a file and nothing else: no name,
# no version, and no telling whether it is a new app or a newer build of one
# that is already here. --inspect answers all three without installing
# anything, so the window can ask the right question instead of the generic
# one. --replace is the answer to the second question; --install is the first.

def _version_from_filename(path):
    """A version out of "Foo-1.2.3-x86_64.AppImage", when the image itself
    does not say. Architecture and build tags are not versions."""
    stem = re.sub(r"\.appimage$", "", os.path.basename(path), flags=re.I)
    for token in re.split(r"[-_]", stem):
        if re.fullmatch(r"v?\d+(\.\d+)+[a-z0-9.]*", token, flags=re.I):
            return token.lstrip("vV")
    return ""


def _match_installed(display, path, records):
    """The registered app this file is a build of, or None.

    Matched on the name inside the image rather than the file name: a
    download is called Foo-1.2.3-x86_64.AppImage and the app is called Foo,
    and the version in between is exactly what changes between builds.
    """
    wanted = {slugify(display)} if display else set()
    stem = re.sub(r"\.appimage$", "", os.path.basename(path), flags=re.I)
    wanted.add(slugify(stem))
    # Same file name minus the version tail: kdrive-3.6.5 → kdrive
    trimmed = re.split(r"[-_]v?\d", stem)[0]
    if trimmed:
        wanted.add(slugify(trimmed))
    wanted.discard("")
    for record in records:
        if record.get("id") in wanted or slugify(record.get("name", "")) in wanted:
            return record
    return None


def _only_ran_here(record, src):
    """Whether this listed app is the very file being looked at, known only by
    a menu entry and outside the app folders. Many AppImages write that entry
    themselves on their first start; replacing such a file with itself would
    never bring it into the folder (#74)."""
    return (record.get("managed") is False and _same_file(record.get("file", ""), src)
            and not any(_same_file(os.path.dirname(record["file"]), d) for d in SCAN_DIRS))


def run_inspect(path):
    src = os.path.expanduser(path)
    if not os.path.isfile(src):
        json.dump({"ok": False, "error": "file not found: " + src}, sys.stdout)
        return
    kind = file_kind(src)
    if kind != "appimage":
        # Not ours to describe. A Flatpak file is named as one, so the window
        # can hand it to flatpak_helper.py instead of refusing it
        json.dump({"ok": False, "kind": kind, "error": not_an_appimage(src, kind)}, sys.stdout)
        return

    # Read, not run: the file stays exactly as it was found, executable bit
    # and all, and none of its code executes before someone presses Install or Run
    stem = re.sub(r"\.appimage$", "", os.path.basename(src), flags=re.I)
    meta = extract_metadata(src, slugify(stem) or "unknown")

    display = meta.get("desktopName") or stem
    records = load_records()
    known = records + scan_adhoc(records)
    match = _match_installed(meta.get("desktopName", ""), src,
                             [r for r in known if not _only_ran_here(r, src)])
    json.dump({
        "ok": True,
        "path": src,
        "name": display,
        "version": meta.get("version") or _version_from_filename(src),
        "icon": meta.get("icon", ""),
        "sizeBytes": os.path.getsize(src),
        "executable": os.access(src, os.X_OK),
        "foreignArch": foreign_arch(src),
        "installed": match,
        "folder": APP_DIR,
        "canMove": can_move(src, known),
        "move": appimage_folder.load().get("move") is True,
    }, sys.stdout)


# How long a started AppImage is watched for an immediate failure, such as a
# missing FUSE library or a build for another architecture
RUN_GRACE = 1.5


def run_file(path):
    """Start an AppImage from where it is: no copy, no desktop entry, no
    record. Only the owner's executable bit is added, when it is missing."""
    src = os.path.abspath(os.path.expanduser(path))
    if not os.path.isfile(src):
        json.dump({"ok": False, "error": "file not found: " + src}, sys.stdout)
        return
    kind = file_kind(src)
    if kind != "appimage":
        json.dump({"ok": False, "error": not_an_appimage(src, kind)}, sys.stdout)
        return
    try:
        if not os.access(src, os.X_OK):
            os.chmod(src, os.stat(src).st_mode | stat.S_IXUSR)
        # A session of its own, and none of our pipes: the app outlives this
        # helper and the window that asked for it
        proc = subprocess.Popen([src], cwd=os.path.expanduser("~"), start_new_session=True,
                                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL)
    except OSError as exc:
        json.dump({"ok": False, "error": str(exc)}, sys.stdout)
        return
    try:
        code = proc.wait(timeout=RUN_GRACE)
    except subprocess.TimeoutExpired:
        code = 0
    if code != 0:
        json.dump({"ok": False, "error": "exited with status %d" % code}, sys.stdout)
        return
    json.dump({"ok": True}, sys.stdout)


def run_replace(app_id, path, move=False):
    """Put a newer build in place of a registered AppImage, keeping its id,
    its update source and the desktop entry that already points at it."""
    src = os.path.expanduser(path)
    if not os.path.isfile(src):
        emit({"event": "error", "message": "file not found: " + src})
        return
    kind = file_kind(src)
    if kind != "appimage":
        emit({"event": "error", "message": not_an_appimage(src, kind)})
        sys.exit(1)
    records = load_records()
    move = move and can_move(src, records + scan_adhoc(records))
    record = next((r for r in records if r["id"] == app_id), None)
    adopted = False
    if record is None:
        record = next((r for r in scan_adhoc(records) if r["id"] == app_id), None)
        adopted = record is not None
    if record is None:
        emit({"event": "error", "message": "not registered: " + app_id})
        return

    dest = record.get("file") or os.path.join(APP_DIR, f"{record['name']}.AppImage")
    emit({"event": "start", "id": app_id, "name": record.get("name", app_id)})
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    try:
        place(src, dest, move)
    except OSError as exc:
        emit({"event": "error", "message": str(exc)})
        return

    record["file"] = dest
    record["sizeBytes"] = os.path.getsize(dest)
    record["installedAt"] = int(time.time())
    record["source"] = "file"
    # A build installed by hand is no longer the one the release feed knows
    record.update(tag="", digest="", remoteState="")
    fill_source(record)
    refresh_metadata(record, create=True)
    if adopted:
        records.append(record)
    save_records(records)
    _invalidate_updates_cache()
    emit({"event": "done", "ok": True, "record": record})


# ── Default handler for .appimage files ────────────────────────────────────
# xdg-mime writes the same file, but it is not everywhere, it cannot unset a
# default, and it would drop the other handlers on a shared line. This edits
# only our own name in and out of mimeapps.list.

APPIMAGE_MIME_TYPES = ("application/vnd.appimage", "application/x-iso9660-appimage")
DEPOT_DESKTOP = "io.github.vinceecniv.DuxSoftwareDepot.desktop"
# The entry's name as Dank Software Depot; --handler-migrate carries an
# association that still names it over to the new one
LEGACY_DESKTOP = "com.danklinux.dankSoftwareDepot.desktop"
MIMEAPPS = os.path.expanduser("~/.config/mimeapps.list")


def _read_mimeapps():
    import configparser
    parser = configparser.RawConfigParser()
    parser.optionxform = str  # MIME types are case-sensitive keys, not options
    try:
        parser.read(MIMEAPPS, encoding="utf-8")
    except (OSError, configparser.Error):
        pass
    return parser


def _entries(value):
    return [e for e in (value or "").split(";") if e]


def run_handler_status():
    parser = _read_mimeapps()
    defaults = {}
    for mime in APPIMAGE_MIME_TYPES:
        current = _entries(parser.get("Default Applications", mime, fallback=""))
        defaults[mime] = current[0] if current else ""
    json.dump({
        "isDefault": all(defaults[m] == DEPOT_DESKTOP for m in APPIMAGE_MIME_TYPES),
        "defaults": defaults,
        "entryPresent": os.path.isfile(os.path.expanduser(
            "~/.local/share/applications/" + DEPOT_DESKTOP)),
    }, sys.stdout)


def _write_mimeapps(parser):
    os.makedirs(os.path.dirname(MIMEAPPS), exist_ok=True)
    tmp = MIMEAPPS + ".dsd-tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        parser.write(f, space_around_delimiters=False)
    os.replace(tmp, MIMEAPPS)


def run_handler_set():
    parser = _read_mimeapps()
    for section in ("Default Applications", "Added Associations"):
        if not parser.has_section(section):
            parser.add_section(section)
        for mime in APPIMAGE_MIME_TYPES:
            current = _entries(parser.get(section, mime, fallback=""))
            if DEPOT_DESKTOP in current:
                current.remove(DEPOT_DESKTOP)
            parser.set(section, mime, ";".join([DEPOT_DESKTOP] + current) + ";")
    _write_mimeapps(parser)
    json.dump({"ok": True}, sys.stdout)


def run_handler_clear():
    parser = _read_mimeapps()
    for section in ("Default Applications", "Added Associations"):
        if not parser.has_section(section):
            continue
        for mime in APPIMAGE_MIME_TYPES:
            current = _entries(parser.get(section, mime, fallback=""))
            ours = [e for e in current if e in (DEPOT_DESKTOP, LEGACY_DESKTOP)]
            if not ours:
                continue
            # Only our own name goes: another handler on the same line was
            # someone else's choice and stays theirs
            current = [e for e in current if e not in ours]
            if current:
                parser.set(section, mime, ";".join(current) + ";")
            else:
                parser.remove_option(section, mime)
    _write_mimeapps(parser)
    json.dump({"ok": True}, sys.stdout)


def run_handler_migrate():
    """Rename the legacy entry to the current one wherever mimeapps.list
    names it, in place, so a default stays the default and its position
    among other handlers is kept. Nothing named it: nothing is written."""
    parser = _read_mimeapps()
    changed = False
    for section in ("Default Applications", "Added Associations"):
        if not parser.has_section(section):
            continue
        for mime in APPIMAGE_MIME_TYPES:
            current = _entries(parser.get(section, mime, fallback=""))
            if LEGACY_DESKTOP not in current:
                continue
            renamed = []
            for e in current:
                e = DEPOT_DESKTOP if e == LEGACY_DESKTOP else e
                if e not in renamed:
                    renamed.append(e)
            parser.set(section, mime, ";".join(renamed) + ";")
            changed = True
    if changed:
        _write_mimeapps(parser)
    json.dump({"ok": True, "changed": changed}, sys.stdout)


def run_folder_status(error=""):
    folder = appimage_folder.current()
    json.dump({"ok": not error, "error": error, "folder": folder,
               "isDefault": folder == appimage_folder.default()}, sys.stdout)


def run_set_folder(path):
    try:
        appimage_folder.choose(path)
    except (OSError, ValueError) as exc:
        run_folder_status(getattr(exc, "strerror", None) or str(exc))
        return
    run_folder_status()


def main():
    args = sys.argv[1:]
    move = False
    if len(args) >= 3 and args[0] in ("--install", "--replace") and args[-1] in ("--move", "--copy"):
        move = args.pop() == "--move"
        appimage_folder.remember_move(move)
    if not args:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    mode = args[0]
    if mode == "--index":
        run_index()
    elif mode == "--install" and len(args) >= 2:
        install_from(args[1], args[2] if len(args) >= 3 else "", move=move)
    elif mode == "--install-github" and len(args) >= 2:
        run_install_github(args[1], args[2] if len(args) >= 3 else "")
    elif mode == "--install-source" and len(args) >= 3:
        run_install_source(args[1], json.loads(args[2]))
    elif mode == "--list":
        run_list()
    elif mode == "--check-updates":
        run_check_updates()
    elif mode == "--update-ids" and len(args) >= 2:
        run_update_ids(args[1:])
    elif mode == "--set-repo" and len(args) >= 2:
        run_set_repo(args[1], args[2] if len(args) >= 3 else "",
                     args[3] if len(args) >= 4 else "", len(args) >= 5 and args[4] == "1")
    elif mode == "--set-options" and len(args) >= 2:
        run_set_options(args[1], args[2] if len(args) >= 3 else "")
    elif mode == "--inspect" and len(args) >= 2:
        run_inspect(args[1])
    elif mode == "--run" and len(args) >= 2:
        run_file(args[1])
    elif mode == "--replace" and len(args) >= 3:
        run_replace(args[1], args[2], move)
    elif mode == "--folder-status":
        run_folder_status()
    elif mode == "--set-folder":
        run_set_folder(args[1] if len(args) >= 2 else "")
    elif mode == "--handler-status":
        run_handler_status()
    elif mode == "--handler-set":
        run_handler_set()
    elif mode == "--handler-migrate":
        run_handler_migrate()
    elif mode == "--handler-clear":
        run_handler_clear()
    elif mode == "--uninstall" and len(args) >= 2:
        run_uninstall(args[1])
    else:
        print(__doc__, file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main()
