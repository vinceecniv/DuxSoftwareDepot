"""Where an AppImage's updates come from.

A source is one string, kept in a record's `repo`:

  owner/project                      GitHub
  https://host/group/project         GitLab, Codeberg or another Forgejo/Gitea
  https://host/path/App.AppImage     a fixed link that always has the newest
  https://host/path/App.zsync        the same, described by a zsync file

`forge` says which kind a project on a host of its own is, once it has been
asked ("gitlab", "forgejo", or "url" for a link that does not look like one).

Whatever the source, a release comes out in GitHub's shape, so the choice of
file and the judgement of what is newer are made in one place (appimage.py).
"""
import calendar
import configparser
import email.utils
import hashlib
import os
import re
import urllib.error
import urllib.parse
import urllib.request

PROJECT = r"[\w.\-]+/[\w.\-]+"


class SourceProblem(RuntimeError):
    """The source answered, but holds no update that can be used. `code` is
    what the window has a sentence for: several, pattern, arch or none."""

    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


def embedded(path):
    """(source, file pattern, prereleases) the developer put in the image."""
    try:
        with open(path, "rb") as f:
            data = f.read(4 * 1024 * 1024)
    except OSError:
        return "", "", False

    def line(mark):
        idx = data.find(mark)
        return data[idx:idx + 500].split(b"\0")[0].decode(errors="replace").strip() if idx >= 0 else ""

    parts = line(b"gh-releases-zsync|").split("|")
    if len(parts) >= 3 and re.fullmatch(PROJECT, parts[1] + "/" + parts[2]):
        pattern = re.sub(r"\.zsync$", "", parts[4], flags=re.I) if len(parts) >= 5 else ""
        # "latest" is the newest stable release. Anything else follows
        # pre-releases, or a rolling tag such as "continuous", which is one
        channel = parts[3] if len(parts) >= 4 else "latest"
        return parts[1] + "/" + parts[2], pattern, channel not in ("", "latest")
    link = line(b"zsync|https://").partition("|")[2]
    if re.fullmatch(r"https://[^\s|]+", link):
        return link, "", False
    return "", "", False


def release_link(url):
    """(source, tag, file name) of a release download on GitHub or Codeberg,
    or empty strings. A link to releases/latest/download names no tag."""
    m = re.match(r"https?://(github\.com|codeberg\.org)/(%s)/releases/(?:download/([^/]+)|latest/download)/([^/?#]+)"
                 % PROJECT, url or "")
    if not m:
        return "", "", ""
    source = m[2] if m[1] == "github.com" else f"https://{m[1]}/{m[2]}"
    return source, urllib.parse.unquote(m[3] or ""), urllib.parse.unquote(m[4])


def normalize(value):
    """The source a typed or pasted link means; "" clears, None is not one."""
    value = (value or "").strip()
    if not value:
        return ""
    m = re.search(r"github\.com[/:]([^/\s]+)/([^/\s#?]+)", value)
    if m:
        return m[1] + "/" + re.sub(r"\.git$", "", m[2])
    if re.fullmatch(PROJECT, value):
        return re.sub(r"\.git$", "", value)
    # An update is a program that gets run: not over a connection anyone on
    # the way can change
    if not re.match(r"https://[^/\s]+/\S+$", value):
        return None
    if release_link(value)[0]:
        return release_link(value)[0]
    if kind(value) == "url":
        return value
    value = re.sub(r"[#?].*$", "", value) if _host_forge(value) else value
    value = re.sub(r"/-(/.*)?$|/(releases|tags)(/.*)?$", "", value)
    return re.sub(r"(\.git)?/*$", "", value)


def _host_forge(source):
    host = urllib.parse.urlsplit(source).netloc.lower()
    if "gitlab" in host:
        return "gitlab"
    if host == "codeberg.org" or "forgejo" in host or "gitea" in host:
        return "forgejo"
    return ""


def kind(source, forge=""):
    """github, gitlab, forgejo, url, or "" for a host nobody asked yet."""
    if "://" not in source:
        return "github"
    if re.search(r"\.(appimage|zsync)$", urllib.parse.urlsplit(source).path, re.I):
        return "url"
    return forge or _host_forge(source)


def detect(source, fetch, look):
    """Ask an unknown host what it is; "" when it is nothing usable."""
    known = kind(source)
    if known:
        return known
    for forge in ("forgejo", "gitlab"):
        try:
            if isinstance(fetch(_api(source, forge)), list):
                return forge
        except (OSError, ValueError):
            continue
    try:
        found = look(source)
        if found["size"] > 100_000 and "html" not in found["type"]:
            return "url"
    except (OSError, ValueError):
        pass
    return ""


def _api(source, forge):
    url = urllib.parse.urlsplit(source)
    project = url.path.strip("/")
    if forge == "gitlab":
        return f"https://{url.netloc}/api/v4/projects/{urllib.parse.quote(project, safe='')}/releases?per_page=50"
    return f"https://{url.netloc}/api/v1/repos/{'/'.join(project.split('/')[:2])}/releases?limit=50"


def releases(source, forge, fetch):
    """A project's releases, newest first, in GitHub's shape."""
    which = kind(source, forge)
    if which == "github":
        return fetch(f"https://api.github.com/repos/{source}/releases?per_page=100")
    found = fetch(_api(source, which))
    if which != "gitlab":
        return [r for r in found if not r.get("draft")]
    out = []
    for release in found:
        if release.get("upcoming_release"):
            continue
        assets = []
        for link in (release.get("assets") or {}).get("links") or []:
            url = link.get("direct_asset_url") or link.get("url") or ""
            # The name is free text, "Linux (AppImage)"; the address is not
            name = link.get("name") or ""
            if not name.lower().endswith(".appimage"):
                last = urllib.parse.unquote(urllib.parse.urlsplit(url).path.rsplit("/", 1)[-1])
                name = last if last.lower().endswith(".appimage") else name
            if url.startswith("https://"):
                assets.append({"name": name, "browser_download_url": url})
        out.append({"tag_name": release.get("tag_name"), "published_at": release.get("released_at"),
                    "assets": assets})
    return out


def newest(source, forge, prereleases, fetch):
    """The release to update to."""
    if kind(source, forge) == "github" and not prereleases:
        return fetch(f"https://api.github.com/repos/{source}/releases/latest")
    for release in releases(source, forge, fetch):
        if release.get("draft") or (release.get("prerelease") and not prereleases):
            continue
        # A project may publish something else in between
        if any((a.get("name") or "").lower().endswith(".appimage") for a in release.get("assets") or []):
            return release
    raise SourceProblem("none", "no release with an AppImage")


# ── Fixed links ────────────────────────────────────────────────────────────

def look(url, headers):
    """What a server says about a file, without fetching it."""
    def ask(method):
        request = urllib.request.Request(url, headers=headers, method=method)
        with urllib.request.urlopen(request, timeout=20) as resp:
            if not resp.geturl().startswith("https://"):
                raise ValueError("the link leads to an unprotected address")
            stamp = email.utils.parsedate(resp.headers.get("Last-Modified") or "")
            return {
                "url": resp.geturl(),
                "size": int(resp.headers.get("Content-Length") or 0),
                "published": calendar.timegm(stamp) if stamp else 0,
                "etag": resp.headers.get("ETag") or "",
                "type": (resp.headers.get("Content-Type") or "").lower(),
            }
    try:
        return ask("HEAD")
    except urllib.error.HTTPError as exc:
        if exc.code not in (400, 403, 405, 501):
            raise
        return ask("GET")   # closed again before the body is read


def read_zsync(url, data):
    """The header of a zsync file: where the AppImage is, and its SHA-1."""
    fields = {}
    for line in data.split(b"\n\n", 1)[0].decode("utf-8", "replace").splitlines():
        key, sep, value = line.partition(":")
        if sep:
            fields[key.strip().lower()] = value.strip()
    target = urllib.parse.urljoin(url, fields.get("url") or re.sub(r"\.zsync$", "", url, flags=re.I))
    sha1 = fields.get("sha-1", "").lower()
    if not target.startswith("https://") or not re.fullmatch(r"[0-9a-f]{40}", sha1):
        raise ValueError("not a usable zsync file")
    stamp = email.utils.parsedate(fields.get("mtime", ""))
    return {
        "url": target,
        "size": int(fields["length"]) if fields.get("length", "").isdigit() else 0,
        "published": calendar.timegm(stamp) if stamp else 0,
        "digest": "sha1:" + sha1,
        "name": fields.get("filename", ""),
    }


# ── Gear Lever ─────────────────────────────────────────────────────────────

def from_gearlever(path):
    """The update source set for this file in Gear Lever, so someone who
    comes from there need not enter it again: {repo, pattern, prerelease,
    forge}, or {}. Only read, never changed."""
    config_home = os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config")
    section = "app." + hashlib.md5(path.encode()).hexdigest() + ".update_manager"
    for conf in (os.path.expanduser("~/.var/app/it.mijorus.gearlever/config/gearlever.conf"),
                 os.path.join(config_home, "gearlever.conf")):
        parser = configparser.ConfigParser(interpolation=None)
        try:
            if not parser.read(conf, encoding="utf-8") or not parser.has_section(section):
                continue
            found = parser[section]
            manager = found.get("manager", "")
            link = found.get("url") or found.get("repo_url") or found.get("repo") or ""
            if manager == "CodebergUpdater" and "://" not in link:
                link = "https://codeberg.org/" + link
            repo = normalize(link)
            if not repo or manager == "FTPUpdater":
                continue
            forge = {"GitlabUpdater": "gitlab", "ForgejoUpdater": "forgejo", "StaticFileUpdater": "url"}
            return {
                "repo": repo,
                "pattern": found.get("repo_filename", "").strip(),
                "prerelease": found.getboolean("allow_prereleases", False),
                "forge": forge.get(manager, "") if kind(repo) == "" else "",
            }
        except (OSError, ValueError, configparser.Error):
            continue
    return {}
