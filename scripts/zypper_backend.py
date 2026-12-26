"""Read-only queries for both live and transactional openSUSE.

These describe the running system. In particular, do not use them to verify a
transaction in a snapshot that has not been activated yet.
"""
import glob
import gzip
import html
import os
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
from contextlib import contextmanager


PACKAGE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+\-]*")
RAW = "/var/cache/zypp/raw"


def _run(*args):
    return subprocess.run(["zypper", "--non-interactive", "--no-refresh", *args],
                          env={**os.environ, "LC_ALL": "C", "ZYPPER_USE_TRANSACTIONAL_WRAPPER": "0"},
                          stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", timeout=60)


def _xml(*args):
    try:
        result = _run("--xmlout", *args)
        root = ET.fromstring(result.stdout)
    except (OSError, subprocess.SubprocessError, ET.ParseError) as error:
        raise RuntimeError(str(error)) from error
    # `repos` with no repositories exits 6, and a search with no matches
    # exits 104. Neither is a failed query if the result list is present.
    code = result.returncode
    if code == 6 and args[0] == "repos" and root.find("repo-list") is not None:
        return root
    if code == 104 and args[0] == "search":
        return root
    if code and not (args[0] == "list-updates" and code in (100, 101, 102, 103)):
        detail = root.findtext("message[@type='error']") or result.stderr.strip()
        raise RuntimeError(detail or f"zypper {args[0]}: exit {code}")
    return root


def _query(*args):
    # Optional metadata must not prevent Flatpak results from appearing.
    try:
        return _xml(*args)
    except RuntimeError as error:
        print(f"zypper {args[0]}: {error}", file=sys.stderr)
        return ET.Element("stream")


def name_search(query):
    if not PACKAGE.fullmatch(query):
        return []
    root = _query("search", "--type", "package", "--", query)
    out = {}
    for item in root.iter("solvable"):
        name = item.get("name", "")
        if item.get("kind") == "package" and PACKAGE.fullmatch(name):
            out[name] = {"name": name, "summary": item.get("summary", ""), "homepage": ""}
            if len(out) == 400:
                break
    return list(out.values())


def package_info(name):
    if not PACKAGE.fullmatch(name):
        return {}
    root = _query("info", "--type", "package", "--", name)
    # Even with --xmlout Zypper 1.14 emits one C-locale key/value message
    # per package, not individual XML fields. Description is free-form.
    for message in root.findall("message[@type='info']"):
        header, *description = re.split(r"^Description *: *", message.text or "", maxsplit=1, flags=re.M)
        fields = dict(re.findall(r"^([A-Za-z ]+?) *: *(.*)$", header, re.M))
        if fields.get("Name") != name:
            continue
        keys = {"Version": "version", "Repository": "repo", "Upstream URL": "homepage",
                "Installed Size": "installed", "Download Size": "download", "License": "license"}
        info = {dest: fields[key] for key, dest in keys.items() if fields.get(key)}
        if description:
            info["descriptionHtml"] = "".join("<p>" + html.escape(p.strip()) + "</p>"
                                               for p in description[0].split("\n\n") if p.strip())
        return info
    return {}


def holds():
    root = _query("locks", "--solvables")
    # Use the solver's matches for patterns instead of interpreting them as
    # literal names. A named lock can exist even without cached repositories.
    names = {m.get("name", "") for m in root.iter("match") if m.get("kind") == "package"}
    for lock in root.iter("lock"):
        if lock.find("type") is None or any(t.text == "package" for t in lock.findall("type")):
            names.update(n.text or "" for n in lock.findall("name"))
    return {name: "zypper lock" for name in names if PACKAGE.fullmatch(name)}


def user_installed():
    # `packages` emits a plain table even inside --xmlout. Only accept the
    # explicit install marker, never the translated header or status text.
    try:
        result = _run("--quiet", "packages", "--userinstalled")
    except (OSError, subprocess.SubprocessError):
        return None
    if result.returncode:
        return None
    out = {}
    for line in result.stdout.splitlines():
        fields = [s.strip() for s in line.split("|")]
        if len(fields) == 5 and fields[0] == "i+" and PACKAGE.fullmatch(fields[2]):
            out[fields[2]] = "" if fields[1] == "@System" else fields[1]
    return out


def available(names):
    wanted = {n for n in names if PACKAGE.fullmatch(n)}
    if not wanted:
        return set()
    try:
        root = _xml("search", "--details", "--type", "package", "--match-exact", "--", *sorted(wanted))
    except RuntimeError:
        return None
    return {item.get("name") for item in root.iter("solvable")
            if item.get("kind") == "package" and item.get("name") in wanted
            and item.get("repository") not in (None, "", "@System", "(System Packages)")}


def distro_repo(name):
    return bool(re.fullmatch(r"(?:opensuse:)?repo-(?:oss|non-oss|update(?:-non-oss)?|debug|source)"
                             r"|opensuse[- ](?:leap[- ][0-9.]+|tumbleweed|slowroll)(?:[- ](?:oss|non-oss|update))*",
                             name, re.I))


def repositories():
    try:
        root = _xml("repos", "--details")
    except RuntimeError as error:
        return [], str(error)
    rows = []
    for repo in root.findall("repo-list/repo"):
        alias = repo.get("alias")
        if not alias:
            continue
        rows.append({"id": alias, "name": repo.get("name") or alias,
                     "enabled": repo.get("enabled") in ("1", "true"),
                     "kind": "distro" if distro_repo(alias) else "third-party",
                     "project": "", "file": "",
                     "noise": bool(re.search(r"(?:^|-)(?:debug(?:info|source)?|source)(?:-|$)", alias, re.I)),
                     "testing": bool(re.search(r"(?:^|-)testing(?:-|$)", alias, re.I))})
    return sorted(rows, key=lambda r: (r["kind"] != "distro", r["noise"], r["id"])), ""


@contextmanager
def _primary(path):
    if path.endswith(".zst"):
        # Leap ships zstd-compressed rpm-md. If the optional decoder is
        # unavailable, leave sizes unknown rather than inventing estimates.
        with open(path, "rb") as source, subprocess.Popen(
                ["zstd", "-dc"], stdin=source, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as proc:
            yield proc.stdout
    else:
        with (gzip.open if path.endswith(".gz") else open)(path, "rb") as source:
            yield source


def _package_sizes(path, wanted):
    with _primary(path) as stream:
        for _, pkg in ET.iterparse(stream):
            if pkg.tag.rsplit("}", 1)[-1] != "package":
                continue
            name = pkg.findtext("{*}name")
            if name in wanted:
                version = pkg.find("{*}version")
                size = pkg.find("{*}size")
                if version is not None and size is not None:
                    evr = version.get("ver", "") + "-" + version.get("rel", "")
                    if version.get("epoch", "0") != "0":
                        evr = version.get("epoch") + ":" + evr
                    key = (evr, pkg.findtext("{*}arch"))
                    if key in wanted[name] and size.get("package", "").isdigit():
                        yield name, int(size.get("package"))
                        wanted[name].remove(key)
                        if not wanted[name]:
                            del wanted[name]
                        if not wanted:
                            return
            pkg.clear()


def _candidates():
    # Leap wraps <update-list> in <update-status>. Other versions put it
    # directly in <stream>. Patches are not individually upgradable RPMs.
    for item in _query("list-updates").findall(".//update-list/update"):
        if item.get("kind", "package") == "package" and PACKAGE.fullmatch(item.get("name", "")):
            yield item


def updates():
    return [{"repo": "system", "backend": "zypper", "name": item.get("name"),
             "fromVersion": item.get("edition-old", ""), "toVersion": item.get("edition", "")}
            for item in _candidates()]


def update_sizes(names):
    # An unprivileged `update --dry-run` is refused on Leap. Match the
    # exact solver candidates to cached RPM metadata, not installed sizes.
    names = set(names)
    candidates = {}
    for item in _candidates():
        name = item.get("name")
        source = item.find("source")
        if name not in names or source is None:
            continue
        repo = candidates.setdefault(source.get("alias"), {})
        repo.setdefault(name, set()).add((item.get("edition", "").removeprefix("0:"), item.get("arch")))
    sizes = {}
    # Only open paths found in the local cache, never a URL or path supplied
    # by a repository. Read each repository once for the whole update list.
    for path in glob.glob(RAW + "/*/repodata/*primary.xml*"):
        alias = os.path.basename(os.path.dirname(os.path.dirname(path)))
        wanted = candidates.get(alias)
        if not wanted or not path.endswith((".xml", ".xml.gz", ".xml.zst")):
            continue
        try:
            for name, size in _package_sizes(path, wanted):
                sizes[name] = sizes.get(name, 0) + size
        except (OSError, EOFError, ET.ParseError):
            continue
    return sum(sizes.values()), sizes
