#!/usr/bin/env python3
"""Run the dashboard's actual QML rules without a shell or a display."""
import os
import unittest

from PyQt6.QtCore import QCoreApplication, QUrl
from PyQt6.QtGui import QColor
from PyQt6.QtQml import QQmlComponent, QQmlEngine


def system(name, role="", services=()):
    return {"id": "system/" + name, "name": name, "packages": [name],
            "facts": {"kind": "system", "role": role, "services": list(services)}}


DESKTOP = [system("dms-git", "desktop"), system("quickshell-git", "desktop")]
SERVICE = system("openssh", services=["sshd.service"])
FLATPAK = {"id": "flatpak/org.example.App", "facts": {"kind": "flatpak"}}


class Activation(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = QCoreApplication.instance() or QCoreApplication([])
        cls.engine = QQmlEngine()
        cls.context = cls.engine.rootContext()
        cls.component = QQmlComponent(cls.engine)
        cls.component.setData(b"import QtQuick\nQtObject { function t(s) { return s; } }", QUrl())
        cls.tr = cls.component.create()
        cls.context.setContextProperty("Tr", cls.tr)
        cls.context.setContextProperty("Theme", {"error": QColor("red"), "isLightMode": False})
        # Only the shell imports are absent. Qt evaluates the original bindings
        # and functions, including changes to the backend after the page opens.
        with open(os.path.join(os.path.dirname(os.path.dirname(__file__)), "StoryFacts.qml"), "rb") as fh:
            qml = b"".join(line for line in fh if not line.startswith((b"import Quickshell", b"import qs.")))
        cls.component.setData(qml, QUrl())
        if cls.component.isError():
            raise RuntimeError([e.toString() for e in cls.component.errors()])

    def backend(self, snapshot="", transactional=True, live_reboot=False, ostree=False):
        self.context.setContextProperty("Backend", {
            "stagedActivation": transactional or ostree, "ostree": ostree,
            "transactional": transactional, "replaying": False, "liveRebootNeeded": live_reboot,
            "hasPendingSnapshot": bool(snapshot), "pendingSnapshot": {"default": snapshot},
            "pendingName": snapshot if ostree else "#" + snapshot})

    def setUp(self):
        self.backend()
        self.facts = self.component.create()
        self.facts.setProperty("pending", True)

    def predict(self, stories):
        return self.facts.predictions(stories).toVariant()

    def kinds(self, stories):
        return [p["kind"] for p in self.predict(stories)]

    def checks(self):
        checks = self.facts.property("afterChecks")
        return checks if isinstance(checks, list) else checks.toVariant()

    def test_planned(self):
        self.assertEqual(self.kinds(DESKTOP), ["reboot"])
        self.assertEqual(self.kinds([system("foot-tabs")]), ["reboot"])
        self.assertEqual(self.kinds(DESKTOP + [SERVICE, system("kernel", "kernel"), FLATPAK]), ["reboot"])
        plugin = {"id": "plugin/dankSoftwareDepot", "name": "Software Depot"}
        self.assertEqual(self.kinds(DESKTOP + [plugin]), ["reboot", "shell"])
        self.assertEqual(self.kinds([FLATPAK]), ["calm"])
        self.assertEqual(self.kinds([]), ["calm"])

    def test_system_pass_before_flatpak(self):
        self.facts.setProperty("pending", False)
        self.facts.setProperty("live", True)
        for item, expected in [({"status": "active"}, "reboot"), ({"status": "error"}, "calm"),
                               ({"status": "done", "nothingToDo": True}, "calm")]:
            self.facts.setProperty("engine", {"itemStates": {"system/dms-git": item}})
            self.assertEqual(self.kinds(DESKTOP + [FLATPAK]), [expected])
        self.backend("205")
        self.facts.setProperty("engine", {"itemStates": {"system/dms-git": {"status": "done", "staged": True}}})
        self.assertEqual(self.kinds(DESKTOP + [FLATPAK]), ["reboot"])
        self.facts.setProperty("live", False)
        self.facts.setProperty("settling", True)
        self.assertEqual(self.kinds(DESKTOP), ["reboot"])
        # A previous snapshot remains pending through a later Flatpak-only run.
        self.assertIn("System packages (#205)", self.predict([FLATPAK])[0]["text"])

    def test_saved_checks_and_snapshot_change(self):
        self.facts.setProperty("pending", False)
        other = {"kind": "stale", "story": FLATPAK["id"]}
        old = [{"kind": "stale", "story": "system/dms-git"},
               {"kind": "service", "story": "system/openssh"}, other]
        self.facts.setProperty("edition", {"snapshot": "205", "after": {"checks": old}})
        self.backend("205")
        self.assertEqual(self.checks(), [{"kind": "reboot", "needed": True, "snapshot": "205"}, other])
        self.backend("206")
        self.assertEqual(self.checks()[0]["snapshot"], "206")
        self.facts.setProperty("reviewing", True)
        self.assertEqual(self.checks(), [other])
        self.facts.setProperty("reviewing", False)
        self.backend()  # reboot or rollback
        self.assertEqual(self.checks(), [other])

    def test_only_the_version_in_the_next_boot_is_staged(self):
        self.context.setContextProperty("Backend", {
            "hasPendingSnapshot": True, "pendingSnapshot": {"default": "206"},
            "pendingChange": self.engine.evaluate("(name => name === 'dms-git' ? '2' : null)"),
            "stagedVersion": self.engine.evaluate("((change, version) => change === version)")})
        self.facts.setProperty("edition", {"snapshot": "205"})
        self.facts.setProperty("pending", False)
        story = dict(DESKTOP[0], to="2", status="done")
        self.assertTrue(self.facts.awaitingBoot(story))
        self.assertFalse(self.facts.awaitingBoot(dict(story, to="3")))
        self.assertFalse(self.facts.awaitingBoot(dict(story, status="error")))
        self.assertFalse(self.facts.awaitingBoot(FLATPAK))
        self.backend()  # reboot or rollback
        self.assertFalse(self.facts.awaitingBoot(story))

    def test_replay_does_not_inherit_the_host_snapshot(self):
        self.backend("205")
        self.facts.setProperty("edition", {"replay": True, "after": {"checks": []}})
        self.assertEqual(self.checks(), [])
        self.assertEqual(self.kinds([FLATPAK]), ["calm"])

    def test_ostree_deployment(self):
        self.backend(transactional=False, ostree=True)
        self.assertEqual(self.kinds([FLATPAK]), ["calm"])
        self.assertEqual(self.kinds(DESKTOP + [SERVICE]), ["reboot"])
        self.facts.setProperty("pending", False)
        self.facts.setProperty("live", True)
        self.facts.setProperty("engine", {"itemStates": {"system/dms-git": {"status": "active"}}})
        self.assertEqual(self.kinds(DESKTOP + [FLATPAK]), ["reboot"])
        self.backend("45.20261226.0", transactional=False, ostree=True)
        self.facts.setProperty("engine", {"itemStates": {"system/dms-git": {"status": "done"}}})
        self.assertIn("(45.20261226.0)", self.predict(DESKTOP + [FLATPAK])[0]["text"])
        self.facts.setProperty("live", False)
        self.facts.setProperty("edition", {"after": {"checks": []}})
        self.assertTrue(self.checks()[0]["needed"])
        self.backend(transactional=False, ostree=True)  # rpm-ostree cleanup -p
        self.assertEqual(self.checks(), [])

    def test_live(self):
        self.backend(transactional=False)
        self.assertEqual(self.kinds(DESKTOP), ["relogin", "relogin", "calm"])
        self.assertEqual(self.kinds([SERVICE]), ["service", "calm"])
        self.assertEqual(self.kinds([system("kernel", "kernel")]), ["reboot"])
        self.assertEqual(self.kinds([FLATPAK]), ["calm"])
        self.facts.setProperty("pending", False)
        self.facts.setProperty("edition", {"after": {"checks": []}})
        self.assertEqual(self.checks(), [])
        self.backend(transactional=False, live_reboot=True)
        self.assertTrue(self.checks()[0]["needed"])
        self.assertEqual(self.kinds([system("kernel", "kernel")]), ["reboot"])
        self.assertNotIn("calm", self.kinds(DESKTOP))


if __name__ == "__main__":
    unittest.main()
