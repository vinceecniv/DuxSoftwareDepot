#!/usr/bin/env python3
"""Exercise both Leap transaction paths without root, a network or installed tools."""
import io
import json
import os
import subprocess
import tempfile
import unittest
from contextlib import redirect_stdout
from unittest.mock import patch

import pkg_backend
import repo_backend
import transactional_update as snapshots
import zypper_helper as helper


LIVE = "--mode=live"
TX = "--mode=transactional"
SUMMARY = '''<stream><install-summary download-size="120" space-usage-diff="-9" packages-to-change="3">
<to-install><solvable type="package" name="libnew" edition="1-1"/></to-install>
<to-upgrade><solvable kind="package" name="foo" edition="2-1" edition-old="1-1"/></to-upgrade>
<to-remove><solvable name="old" edition="1-1"/></to-remove>
</install-summary></stream>'''


class Transaction(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.receipt = tmp.name + "/pending.json"
        self.mode = "transactional"
        self.active = self.default = "200"
        self.versions = {"200": {"base": "1-1", "foo": "1-1"}}
        self.next = None
        self.output = ""
        self.code = 0
        self.calls = []
        self.queries = []
        self.patch("transactional_update.RECEIPT", self.receipt)
        self.patch("os.geteuid", return_value=0)
        self.patch("pkg_backend.system_info", side_effect=lambda: {"mode": self.mode, "zyppWrites": True})
        self.patch("subprocess.Popen", side_effect=self.execute)
        self.patch("subprocess.run", side_effect=self.query)
        # Only the temporary fixture's real uid is different from the root-owned /run file.
        real_fstat = os.fstat
        def fstat(fd):
            info = list(real_fstat(fd))
            info[4] = 0
            return os.stat_result(info)
        self.patch("os.fstat", side_effect=fstat)

    def patch(self, name, *args, **kwargs):
        mock = patch(name, *args, **kwargs)
        self.addCleanup(mock.stop)
        return mock.start()

    def query(self, args, **kwargs):
        self.queries.append(args)
        if args[0] == "findmnt":
            text = f"/@/.snapshots/{self.active}/snapshot"
        elif args[0] == "btrfs":
            text = f"ID 1263 gen 10 top level 5 path @/.snapshots/{self.default}/snapshot"
        elif args[0] == "rpm":
            key = args[2].split("/")[2] if args[1] == "--root" else self.active
            text = "".join(f"{name}\t{version}\n" for name, version in self.versions[key].items())
        elif args[0] == "zypper":
            self.assertIn("--dry-run", args)
            self.assertIn("--no-refresh", args)
            text = self.output
        else:
            self.fail(args)
        return subprocess.CompletedProcess(args, 0, text, "")

    def execute(self, args, **kwargs):
        self.calls.append(args)
        self.assertIs(kwargs["stdin"], subprocess.DEVNULL)
        self.assertFalse(kwargs.get("shell"))
        if self.next:
            self.default = self.next
        proc = unittest.mock.MagicMock()
        proc.__enter__.return_value = proc
        proc.stdout = io.StringIO(self.output)
        proc.wait.return_value = self.code
        return proc

    def invoke(self, *args, ok=True):
        buf = io.StringIO()
        with redirect_stdout(buf):
            code = helper.main(list(args))
        self.events = [json.loads(line) for line in buf.getvalue().splitlines()]
        self.assertEqual(code, 0 if ok else 1, self.events)
        self.assertEqual([e["event"] for e in self.events].count("done"), 1)
        last = self.events[-1]
        self.assertEqual(last["event"], "done")
        self.assertEqual(last["ok"], ok)
        return last

    def stage(self, number, **packages):
        self.next = number
        self.output = f"transactional-update\nID: {number}\nCalling zypper\n"
        self.versions[number] = dict(self.versions[self.default], **packages)

    def test_selftest_and_mode_change_are_read_only(self):
        self.invoke("selftest")
        self.invoke(LIVE, "install", "foo", ok=False)
        self.mode = "live"
        self.invoke(TX, "remove", "foo", ok=False)
        self.patch("pkg_backend.system_info", return_value={"mode": "unknown"})
        self.invoke("selftest", ok=False)
        self.invoke(TX, "install", "foo", ok=False)
        self.assertEqual(self.calls + self.queries, [])

    def test_no_escalation_or_bad_inputs(self):
        self.patch("os.geteuid", return_value=1000)
        self.invoke(TX, "install", "foo", ok=False)
        self.invoke("upgrade", "foo", ok=False)
        self.invoke(TX, "upgrade", ok=False)
        self.invoke(TX, "sysupgrade", ok=False)
        self.invoke(TX, "downgrade", "foo", ok=False)
        for name in ("", "--root", "file.rpm", "../etc", "foo;bar", "abc\n", "foo*", "a b", "-f"):
            self.invoke("plan", TX, "install", name, ok=False)
        self.assertEqual(self.calls + self.queries, [])

    def test_command_mapping(self):
        for action, verb in (("install", "install"), ("remove", "remove"), ("upgrade", "update")):
            names = ["libfoo-1", "gcc-c++"]
            self.assertEqual(helper.command("live", action, names),
                             ["zypper", "--non-interactive", "--xmlout", verb, "--", *names])
            self.assertEqual(helper.command("transactional", action, names),
                             [helper.TU, "--non-interactive", "--drop-if-no-change", "--continue", "pkg", verb, "--", *names])
        self.assertEqual(helper.command("live", "sysupgrade", ["foo"])[-1], "update")
        self.assertEqual(helper.command("transactional", "sysupgrade", ["foo"]),
                         [helper.TU, "--non-interactive", "--drop-if-no-change", "--continue"])

    def test_preview_includes_dependencies_and_removals(self):
        self.output = SUMMARY
        self.patch("os.geteuid", return_value=1000)
        self.invoke("plan", TX, "upgrade", "foo")
        plan = self.events[0]
        self.assertEqual([x["action"] for x in plan["ops"]], ["Install", "Upgrade", "Remove"])
        self.assertEqual(plan["ops"][1]["fromEvr"], "1-1")
        self.assertEqual((plan["totalDownloadBytes"], plan["installDeltaBytes"]), (120, -9))
        self.assertFalse(self.calls)

    def test_unavailable_preview_is_not_a_zero_cost_plan(self):
        self.output = '<stream><message type="error">Root privileges are required</message></stream>'
        self.assertTrue(self.invoke("plan", TX, "remove", "foo")["previewUnavailable"])
        self.assertEqual(self.events[0]["event"], "warning")
        self.default = "220"
        self.assertTrue(self.invoke("plan", TX, "upgrade", "foo")["previewUnavailable"])
        self.assertTrue(self.invoke("plan", TX, "sysupgrade", "foo")["previewUnavailable"])
        self.assertEqual(len([q for q in self.queries if q[0] == "zypper"]), 1)
        self.assertFalse(self.calls)

    def test_live_update_and_reboot_do_not_mean_staged(self):
        self.mode = "live"
        self.output = SUMMARY
        for self.code in (0, 102, 103):
            last = self.invoke(LIVE, "upgrade", "foo")
            self.assertFalse(last.get("staged"))
            self.assertEqual(last["needsReboot"], self.code == 102)
            self.assertTrue(any(event["event"] == "plan" for event in self.events))
        self.assertFalse(self.queries)

    def test_live_progress_and_partial_failure(self):
        self.mode = "live"
        self.output = SUMMARY.replace('</stream>', '''
            <progress id="install-resolvable" done="true"/>
            <progress id="remove-resolvable" done="1"/>
            </stream>''')
        self.invoke(LIVE, "upgrade", "foo")
        self.assertEqual([e["percent"] for e in self.events if e["event"] == "transaction"], [0, 33, 66, 100])
        self.code = 106
        self.invoke(LIVE, "upgrade", "foo", ok=False)
        self.assertIn("repositories", self.events[-2]["message"])
        self.assertNotIn(100, [e.get("percent") for e in self.events])

    def test_live_install_remove_verify_against_running_rpm(self):
        self.mode = "live"
        self.output = '<stream><install-summary packages-to-change="0"/></stream>'
        self.assertTrue(self.invoke(LIVE, "install", "foo")["nothingToDo"])
        self.invoke(LIVE, "remove", "foo", ok=False)
        del self.versions["200"]["foo"]
        self.invoke(LIVE, "remove", "foo")
        self.assertTrue(all(q[0] == "rpm" and "--root" not in q for q in self.queries))

    def test_live_lock_failure_no_retry(self):
        self.mode = "live"
        self.output = '<stream><message type="error">System management is locked</message></stream>'
        self.code = 7
        self.invoke(LIVE, "install", "bar", ok=False)
        self.assertIn("locked", self.events[-2]["message"])
        self.assertEqual(len(self.calls), 1)

    def test_two_installs_before_reboot_and_activation(self):
        self.stage("201", a="1-1")
        first = self.invoke(TX, "install", "a")
        self.assertTrue(first["staged"])
        self.stage("202", b="1-1")
        result = self.invoke(TX, "install", "b")
        for args in self.calls:
            self.assertEqual(args[3:5], ["--continue", "pkg"])
        self.assertEqual(set(result["pending"]["changes"]), {"a", "b"})
        self.assertEqual(snapshots.pending(), result["pending"])
        self.active = "202"
        self.assertEqual(snapshots.pending(), {})

    def test_staged_upgrade_remove_and_rollback(self):
        self.stage("205", foo="2-1")
        result = self.invoke(TX, "sysupgrade", "foo")
        self.assertEqual(result["pending"]["changes"]["foo"], {"action": "upgrade", "versions": ["2-1"]})
        self.stage("206")
        del self.versions["206"]["foo"]
        result = self.invoke(TX, "remove", "foo")
        self.assertEqual(result["pending"]["changes"]["foo"]["action"], "remove")
        self.default = "200"
        self.assertEqual(snapshots.pending(), {})

    def test_continue_timer_snapshot_without_receipt(self):
        self.default = "201"
        self.versions["201"] = dict(self.versions["200"], foo="2-1")
        self.stage("202", b="1-1")
        result = self.invoke(TX, "install", "b")
        self.assertEqual(self.calls[0][3:], ["--continue", "pkg", "install", "--", "b"])
        self.assertTrue(result["staged"])
        self.assertEqual(result["pending"]["default"], "202")
        self.assertEqual(set(result["pending"]["changes"]), {"foo", "b"})
        self.assertEqual(snapshots.pending(), result["pending"])

    def test_continue_rollback_instead_of_stale_receipt(self):
        self.stage("201", a="1-1")
        self.invoke(TX, "install", "a")
        self.default = "198"
        self.versions["198"] = {"base": "1-1", "foo": "0-1"}
        self.assertFalse(snapshots.pending())
        self.stage("202", base="2-1")
        result = self.invoke(TX, "sysupgrade", "base")
        self.assertEqual(self.calls[-1][3:], ["--continue"])
        self.assertEqual(set(result["pending"]["changes"]), {"base", "foo"})
        self.assertEqual(result["pending"]["changes"]["foo"]["versions"], ["0-1"])

    def test_default_changed_during_verification(self):
        self.stage("201", foo="2-1")
        self.patch("transactional_update.default_snapshot", side_effect=["200", "201", "202"])
        self.invoke(TX, "upgrade", "foo", ok=False)
        self.assertIn("changed during verification", self.events[-2]["message"])
        self.assertFalse(os.path.exists(self.receipt))

    def test_wrong_snapshot_never_claimed(self):
        self.next = "230"
        self.output = "ID: 229\n"
        self.invoke(TX, "install", "a", ok=False)
        self.assertFalse(os.path.exists(self.receipt))

    def test_unverified_install_not_reported_as_staged(self):
        self.stage("201", other="1-1")
        result = self.invoke(TX, "install", "a", ok=False)
        self.assertIn("201", self.events[-2]["message"])
        self.assertFalse(result.get("staged"))
        self.assertFalse(snapshots.pending())

    def test_unsafe_receipt_cannot_supply_ui_state_or_block_writes(self):
        self.stage("201", a="1-1")
        self.invoke(TX, "install", "a")
        os.chmod(self.receipt, 0o666)
        with self.assertRaises(RuntimeError):
            snapshots.pending()
        os.chmod(self.receipt, 0o644)
        os.rename(self.receipt, self.receipt + ".other")
        os.symlink(self.receipt + ".other", self.receipt)
        with self.assertRaises(OSError):
            snapshots.pending()
        self.stage("202", b="1-1")
        result = self.invoke(TX, "install", "b")
        self.assertFalse(os.path.islink(self.receipt))
        self.assertEqual(snapshots.pending(), result["pending"])

    def test_noop_and_failure_keep_previous_snapshot(self):
        self.stage("201", a="1-1")
        self.invoke(TX, "install", "a")
        self.output = "ID: 202\nzypper: nothing to update\n"
        last = self.invoke(TX, "upgrade", "foo")
        self.assertTrue(last["nothingToDo"])
        self.assertFalse(last.get("staged"))
        self.code = 1
        self.output = "Repository unavailable"
        self.invoke(TX, "install", "b", ok=False)
        self.assertEqual(snapshots.pending()["default"], "201")
        self.assertEqual(len(self.calls), 3)
        self.assertTrue(all(args[0] == helper.TU for args in self.calls))

    def test_ambiguous_snapshot_fails_closed(self):
        self.patch("transactional_update._query", return_value="/some-other-mount")
        self.invoke(TX, "install", "a", ok=False)
        self.assertFalse(self.calls)

    def test_no_fedora_repo_writes(self):
        with patch.object(pkg_backend, "detect", return_value="zypper"), redirect_stdout(io.StringIO()):
            self.assertEqual(repo_backend.write_action(["enable", "repo-oss"]), 1)
        self.assertEqual(self.calls + self.queries, [])


if __name__ == "__main__":
    unittest.main()
