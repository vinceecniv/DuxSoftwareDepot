#!/usr/bin/env python3
"""Read-only openSUSE backend: no live package manager, privilege or network."""
import gzip
import os
import subprocess
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import mock_open, patch

import app_list
import enrich
import pkg_backend as packages
import repo_backend
import zypper_backend as zypp


LEAP = 'ID="opensuse-leap"\nID_LIKE="suse opensuse opensuse-microos"\nVERSION_ID="16.1"\n'
MICRO = LEAP + 'VARIANT="Micro"\nVARIANT_ID="transactional"\n'


def result(text, rc=0):
    return subprocess.CompletedProcess([], rc, text, "")


class Detection(unittest.TestCase):
    def probe(self, release, ro=True, fs="btrfs", executable=True, ostree=False):
        with patch("builtins.open", mock_open(read_data=release)), \
                patch.object(packages, "_backend", None), \
                patch("os.statvfs", return_value=SimpleNamespace(f_flag=os.ST_RDONLY if ro else 0)), \
                patch("os.path.isfile", return_value=True), patch("os.access", return_value=executable), \
                patch("os.path.exists", side_effect=lambda path: ostree or path == "/run/ostree"), \
                patch("subprocess.run", return_value=result(fs + "\n")):
            info = packages.system_info()
            self.assertEqual(packages.detect(), info["backend"])
            return info

    def test_leap_modes(self):
        live = self.probe(LEAP, ro=False)
        self.assertEqual((live["backend"], live["mode"]), ("zypper", "live"))
        micro = self.probe(MICRO)
        self.assertEqual((micro["backend"], micro["mode"]), ("zypper", "transactional"))
        self.assertFalse(micro["fedora"])
        self.assertTrue(live["zyppWrites"] and micro["zyppWrites"])
        self.assertEqual(self.probe('ID=opensuse-microos\n')["mode"], "transactional")
        self.assertEqual(self.probe('ID=opensuse-tumbleweed\n', ro=False)["backend"], "zypper")

    def test_fail_closed(self):
        for info in (self.probe(MICRO, ro=False), self.probe(MICRO, fs="ext4"),
                     self.probe(LEAP, executable=False), self.probe(MICRO, fs=""), self.probe("")):
            self.assertEqual(info["mode"], "unknown")

    def test_write_scope(self):
        for info in (self.probe(LEAP, ro=False, executable=False), self.probe(MICRO, ro=False),
                     self.probe(LEAP.replace("16.1", "16.0"), ro=False),
                     self.probe('ID=opensuse-tumbleweed\n', ro=False), self.probe('ID=opensuse-microos\n')):
            self.assertFalse(info["zyppWrites"])

    def test_existing_backends(self):
        self.assertEqual(self.probe("ID=ubuntu")["backend"], "apt")
        self.assertEqual(self.probe('ID=foo\nID_LIKE="arch"')["backend"], "pacman")
        self.assertEqual(self.probe("ID=fedora")["mode"], "live")
        self.assertEqual(self.probe("ID=fedora", ostree=True)["mode"], "ostree")
        rhel = self.probe('ID=rocky\nID_LIKE="rhel fedora"')
        self.assertTrue(rhel["rhel"])
        self.assertFalse(rhel["fedora"])


class Metadata(unittest.TestCase):
    def setUp(self):
        for mock in (patch.object(packages, "_backend", "zypper"), patch.object(enrich, "BACKEND", "zypper"),
                     patch.object(enrich, "SYSTEM_SOURCE", "opensuse")):
            mock.start()
            self.addCleanup(mock.stop)
        self.answers = {}
        run = patch("subprocess.run", side_effect=self.command)
        self.run_query = run.start()
        self.addCleanup(run.stop)

    def command(self, cmd, **kwargs):
        if cmd[0] == "rpm":
            self.assertIn(cmd[1], ("-q", "-qa"))
            return self.answers["rpm"]
        self.assertEqual(cmd[:3], ["zypper", "--non-interactive", "--no-refresh"])
        self.assertEqual(kwargs["env"]["ZYPPER_USE_TRANSACTIONAL_WRAPPER"], "0")
        self.assertEqual(kwargs["env"]["LC_ALL"], "C")
        self.assertIn(cmd[3], ("--xmlout", "--quiet"))
        return self.answers[cmd[4]]

    def test_search_and_details(self):
        self.answers["search"] = result('''<stream><search-result><solvable-list>
          <solvable kind="package" name="foo" summary="A &amp; B"/>
          <solvable kind="package" name="foo" summary="A &amp; B"/>
          <solvable kind="patch" name="other"/></solvable-list></search-result></stream>''')
        self.assertEqual(enrich.dnf_name_search('foo'), [{"name": "foo", "summary": "A & B", "homepage": ""}])
        self.answers["info"] = result('''<stream><message type="info">Loading...</message>
          <message type="info">Repository     : repo-oss
Name           : foo
Version        : 1.2-3
Installed Size : 4.5 MiB
Upstream URL   : https://example.org/
Description    :
    &lt;b&gt;Example&lt;/b&gt;

    More &amp; more
</message></stream>''')
        info = enrich.rpm_repoquery_info("foo")
        self.assertEqual(info["descriptionHtml"], "<p>&lt;b&gt;Example&lt;/b&gt;</p><p>More &amp; more</p>")
        self.assertEqual(info["version"], "1.2-3")
        self.assertEqual(info["installed"], "4.5 MiB")
        self.assertNotIn("download", info)
        self.assertEqual(enrich.repo_origin(info["repo"]), {"origin": "distro"})
        self.assertEqual(enrich.repo_origin("home:alice")["origin"], "third-party")

    def test_reject_options_and_paths(self):
        for bad in ("--root", "../foo", "a b", "a;echo", "*", "a\n"):
            self.assertEqual(packages.name_search(bad), [])
            self.assertEqual(packages.package_info(bad), {})
            self.assertEqual(packages.changelog(bad), "")
        self.run_query.assert_not_called()

    def test_inventory_and_changelog(self):
        self.answers["rpm"] = result("bar\t1-2\t456\t100\nfoo\t2-3\t123\t200\n")
        self.assertEqual(packages.dashboard()["recent"][0], {"name": "foo", "ts": 200})
        self.answers["rpm"] = result("foo\thttps://example.org\tFoo package\n")
        self.assertEqual(enrich.rpm_fallback({"foo"})["foo"]["summary"], "Foo package")
        self.answers["rpm"] = result("* Today\n- Some change\n")
        self.assertIn("Some change", packages.changelog("foo"))
        self.assertEqual(packages.available_versions("foo"), [])
        self.assertEqual(packages.cleanup_scan()["unneeded"]["count"], 0)

    def test_locks(self):
        self.answers["locks"] = result('''<stream><locks><lock><name>foo</name><type>package</type></lock>
          <lock><name>lib*</name><matches><match kind="package" name="libbar"/></matches></lock>
          <lock><name>patch</name><type>patch</type></lock></locks></stream>''')
        self.assertEqual(set(enrich.compute_holds({"foo", "libbar", "patch"})), {"foo", "libbar"})

    def test_repos(self):
        self.answers["repos"] = result('''<stream><repo-list>
          <repo alias="home:alice" name="Alice" enabled="0"/>
          <repo alias="repo-oss" name="Main" enabled="1"/>
          <repo alias="repo-debug" enabled="0"/></repo-list></stream>''')
        with patch.object(repo_backend, "list_flatpak_remotes", return_value=[]):
            listing = repo_backend.read_all("zypper")
        self.assertFalse(listing["writable"])
        self.assertFalse(listing["suggestions"])
        self.assertEqual(listing["repos"][0]["id"], "repo-oss")
        self.assertTrue(listing["repos"][0]["enabled"])
        self.assertTrue(listing["repos"][1]["noise"])
        self.assertFalse(listing["repos"][2]["enabled"])
        self.answers["repos"] = result("<stream><repo-list/></stream>", 6)
        self.assertEqual(zypp.repositories(), ([], ""))
        self.answers["repos"] = result('<stream><message type="error">Locked</message></stream>', 7)
        self.assertEqual(zypp.repositories(), ([], "Locked"))
        self.answers["repos"] = result("not XML")
        self.assertTrue(zypp.repositories()[1])

    def test_app_list(self):
        self.answers["packages"] = result("i+ | @System | foo | 2-1 | x86_64\ni  | @System | dep | 1 | noarch\n")
        self.answers["search"] = result('''<stream><search-result><solvable-list>
          <solvable kind="package" name="foo" repository="Main"/>
          <solvable kind="package" name="local" repository="(System Packages)"/>
        </solvable-list></search-result></stream>''')
        machine = app_list.Machine()
        self.assertEqual(machine.chosen, {"foo": ""})
        self.assertEqual(machine.available(["foo", "local"]), {"foo"})
        entry = {"name": "Foo", "source": {"kind": "dnf", "ref": "foo"}}
        packed = app_list.pack(entry, machine.family)
        self.assertEqual(packed["from"]["family"], "zypper")
        self.assertEqual(app_list.unpack(packed)["source"]["source"], "opensuse")
        self.assertIsNone(app_list.unpack({"from": dict(packed["from"], ref="--root")}))

    def test_appstream_and_flatpak(self):
        with tempfile.TemporaryDirectory() as tmp:
            xml = os.path.join(tmp, "repo-appdata.xml.gz")
            with gzip.open(xml, "wb") as f:
                f.write(b'<components><component type="desktop-application"><id>org.example.Foo</id>'
                        b'<name>Foo</name><pkgname>foo</pkgname></component></components>')
            with patch.object(enrich, "SEARCH_INDEX_FILE", os.path.join(tmp, "index.json")):
                entry, = enrich.build_search_index([xml], "test")
            self.assertEqual(entry["source"], "opensuse")
            self.assertTrue(packages.system_entry(entry))
            self.assertEqual(enrich.catalog_source("/var/lib/flatpak/appstream/flathub/active/appstream.xml"), "flathub")
            self.assertFalse(packages.system_entry({"source": "opensuse", "system": False}))

    def test_update_list_envelopes(self):
        rows = '''<update-list>
            <update kind="package" name="foo" edition-old="1-1" edition="1-2"/>
            <update kind="patch" name="unrelated"/>
        </update-list>'''
        for body in (rows, f'<update-status version="0.6">{rows}</update-status>'):
            self.answers["list-updates"] = result(f"<stream>{body}</stream>")
            self.assertEqual(zypp.updates(), [{"repo": "system", "backend": "zypper", "name": "foo",
                                              "fromVersion": "1-1", "toVersion": "1-2"}])

    def test_cached_download_sizes(self):
        self.answers["list-updates"] = result('''<stream><update-status><update-list>
          <update kind="package" name="foo" edition="1:2-3" arch="x86_64"><source alias="repo-oss"/></update>
          <update kind="package" name="bar" edition="2-3" arch="noarch"><source alias="missing"/></update>
        </update-list></update-status></stream>''')
        with tempfile.TemporaryDirectory() as tmp, patch.object(zypp, "RAW", tmp):
            directory = os.path.join(tmp, "repo-oss", "repodata")
            os.makedirs(directory)
            with gzip.open(os.path.join(directory, "hash-primary.xml.gz"), "wb") as f:
                f.write(b'''<metadata xmlns="http://linux.duke.edu/metadata/common">
                  <package><name>foo</name><arch>i586</arch><version epoch="1" ver="2" rel="3"/><size package="500"/></package>
                  <package><name>foo</name><arch>x86_64</arch><version epoch="1" ver="1" rel="3"/><size package="400"/></package>
                  <package><name>foo</name><arch>x86_64</arch><version epoch="1" ver="2" rel="3"/><size package="300" installed="700"/></package>
                </metadata>''')
            self.assertEqual(packages.update_sizes(["foo", "bar"]), (300, {"foo": 300}))


if __name__ == "__main__":
    unittest.main()
