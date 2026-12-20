#!/usr/bin/env python3
"""Checks that an AppImage swapped out behind the depot's back is noticed.

A registered AppImage remembers the release tag it was installed from. When
the app's own updater, Gearlever or a manual copy replaces the file, that tag
describes a build that is gone, and comparing it with the latest release
offers an update for a file that already is the latest. These cases decide
what the check believes instead: the file, when it no longer matches what
was recorded.

Run from anywhere:  python3 scripts/test_appimage_updates.py
"""
import os
import sys
from types import SimpleNamespace

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import appimage  # noqa: E402  (reads Gearlever's folder from dconf on import)

failures = []


def check(label, got, want):
    ok = got == want
    print(("ok   " if ok else "FOUT ") + label + ("" if ok else f": {got!r} != {want!r}"))
    if not ok:
        failures.append(label)


T = 1_790_000_000
HOUR = 3600
OLD_SIZE, NEW_SIZE = 13_580_792, 13_658_616


def record(**over):
    r = {"id": "vito", "name": "Vito", "file": "/x", "repo": "o/vito",
         "tag": "v1", "installedAt": T, "sizeBytes": OLD_SIZE}
    r.update(over)
    return r


def release(tag="v2", size=NEW_SIZE, published=T + HOUR):
    return {"tag": tag, "size": size, "published": published, "url": ""}


def stat(size=OLD_SIZE, mtime=T - 5):
    return SimpleNamespace(st_size=size, st_mtime=mtime)


print("Bestand nog zoals geregistreerd")
r = record()
check("oudere tag biedt de nieuwe release aan", appimage.judge_update(r, release(), stat()), (True, False))
r = record(tag="v2")
check("zelfde tag biedt niets aan", appimage.judge_update(r, release(), stat()), (False, False))

print("Bestand van buitenaf vervangen door de nieuwste release")
r = record()
got = appimage.judge_update(r, release(), stat(size=NEW_SIZE, mtime=T + 2 * HOUR))
check("geen update meer aangeboden", got, (False, True))
check("tag volgt de release", r["tag"], "v2")
check("grootte bijgewerkt", r["sizeBytes"], NEW_SIZE)
check("tijdstip is dat van het bestand", r["installedAt"], T + 2 * HOUR)
check("daarna stabiel", appimage.judge_update(r, release(), stat(size=NEW_SIZE, mtime=T + 2 * HOUR)), (False, False))

print("Bestand vervangen door een onbekende build")
r = record()
got = appimage.judge_update(r, release(published=T + 3 * HOUR), stat(size=12_000_000, mtime=T + HOUR))
check("release nieuwer dan het bestand wordt aangeboden", got, (True, True))
check("tag vergeten: die build is weg", r["tag"], "")
r = record()
got = appimage.judge_update(r, release(published=T + HOUR), stat(size=12_000_000, mtime=T + 2 * HOUR))
check("bestand nieuwer dan de release biedt niets aan", got, (False, True))

print("Zelfde grootte, later herschreven")
r = record()
got = appimage.judge_update(r, release(size=99), stat(mtime=T + HOUR))
check("mtime ver na onze eigen schrijfactie telt als vervangen", got[1], True)

print("Niet beheerd")
r = record(managed=False, tag="")
check("datum tegen mtime, record onaangeroerd",
      appimage.judge_update(r, release(published=T + HOUR), stat(mtime=T)), (True, False))

print("Versie onbekend, herkend aan de releases (#69)")


def published(tag, day, size, digest=""):
    return {"tag_name": tag, "published_at": f"2026-12-{day:02d}T12:00:00Z",
            "assets": [{"name": f"App-{tag}.AppImage", "size": size, "digest": digest},
                       {"name": f"app-{tag}.deb", "size": 5, "digest": "sha256:deb"}]}


feed = [published("v3", 13, 30, "sha256:c"), published("v2", 7, 20, "sha256:b"), published("v1", 5, 20, "sha256:a")]
check("zelfde grootte, digest beslist", appimage.find_build(feed, 20, lambda: "sha256:a")["tag"], "v1")
check("onbekende digest is geen release", appimage.find_build(feed, 20, lambda: "sha256:z"), None)
check("andere bestanden tellen niet mee", appimage.find_build(feed, 5, lambda: "sha256:deb"), None)
old = [published("v2", 7, 20), published("v1", 5, 20), published("v0", 1, 10)]
check("zonder digest: unieke grootte volstaat", appimage.find_build(old, 10, lambda: "x")["tag"], "v0")
check("zonder digest: gedeelde grootte niet", appimage.find_build(old, 20, lambda: "x"), None)

late = stat(mtime=T + 9 * HOUR)
r = record(tag="")
got = appimage.judge_update(r, release(), late, identify=lambda: {"tag": "v1", "published": T})
check("oude build, later gedownload, krijgt de update", got, (True, True))
check("tag is die van de herkende build", r["tag"], "v1")
r = record(tag="")
got = appimage.judge_update(r, release(), late, identify=lambda: {"tag": "v3-rc", "published": T + 2 * HOUR})
check("pre-release na de laatste release: geen downgrade", (got, r["tag"]), ((False, False), ""))
r = record(tag="")
same = dict(release(size=OLD_SIZE), digest="sha256:new")
got = appimage.judge_update(r, same, late, digest=lambda: "sha256:old", identify=lambda: {"tag": "v1", "published": T})
check("grootte gelijk aan de release, inhoud niet", (got, r["tag"]), ((True, True), "v1"))
r = record(tag="")
got = appimage.judge_update(r, same, late, digest=lambda: "sha256:new")
check("de release zelf", (got, r["tag"]), ((False, True), "v2"))

if failures:
    print(f"\n{len(failures)} mislukt")
    sys.exit(1)
print("\nalles ok")
