#!/usr/bin/env python3
"""Exercise what rpm_helper.py says about an upgrade the resolver left alone.

The case it is for: on 31 December dux-music stayed at 0.1.1 run after run,
because dnf5 does not replace a package by one from another vendor and says
nothing about it. The app blamed a mirror. libdnf5 is stubbed, so this runs
anywhere.
"""
import contextlib
import io
import json
import os
import sys
import types

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))


class Pkg:
    def __init__(self, name, vendor):
        self.name, self.vendor = name, vendor

    def get_name(self):
        return self.name

    def get_vendor(self):
        return self.vendor


class Item:
    def __init__(self, pkg, action):
        self.pkg, self.action = pkg, action

    def get_package(self):
        return self.pkg

    def get_action(self):
        return self.action


class Option:
    def __init__(self, value):
        self.value = value

    def get_value(self):
        return self.value

    def set(self, value):
        self.value = value


INSTALLED = [Pkg("dux-music", "Duxova"), Pkg("bash", "Fedora Project"), Pkg("mesa", "Fedora Project")]
# What the solver would do once a vendor change is allowed
OFFERED = [Item(Pkg("dux-music", "Fedora Copr - user duxlabs"), "Upgrade"),
           Item(Pkg("dux-music", "Duxova"), "Replaced"),
           Item(Pkg("mesa", "Fedora Project"), "Upgrade")]
allowed = False
has_option = True


class Config:
    def __init__(self):
        self.vendor = Option(allowed)
        self.cache = Option("none")
        if has_option:
            self.get_allow_vendor_change_option = lambda: self.vendor

    def get_cacheonly_option(self):
        return self.cache


class Base:
    def __init__(self):
        self.config = Config()

    def load_config(self):
        pass

    def setup(self):
        pass

    def get_config(self):
        return self.config

    def get_repo_sack(self):
        return types.SimpleNamespace(create_repos_from_system_configuration=lambda: None,
                                     load_repos=lambda: None)


class Goal:
    def __init__(self, base):
        self.base, self.names = base, []

    def add_upgrade(self, name):
        self.names.append(name)

    def resolve(self):
        assert self.base.config.vendor.value and self.base.config.cache.value == "all"
        items = [i for i in OFFERED if i.pkg.name in self.names]
        return types.SimpleNamespace(get_problems=lambda: 0, get_transaction_packages=lambda: items)


class PackageQuery(list):
    def __init__(self, base):
        super().__init__(INSTALLED)

    def filter_name(self, names):
        self[:] = [p for p in self if p.name in names]

    def filter_installed(self):
        pass


# In place before the import, so that a machine without libdnf5 (CI) has one
stub = types.ModuleType("libdnf5")
for part, names in {
    "base": {"Base": Base, "Goal": Goal, "GoalProblem_NO_PROBLEM": 0},
    "rpm": {"PackageQuery": PackageQuery, "TransactionCallbacks": object},
    "repo": {"DownloadCallbacks": object},
    "transaction": {"transaction_item_action_to_string": lambda action: action},
    "advisory": {}, "conf": {}, "common": {},
}.items():
    module = types.ModuleType("libdnf5." + part)
    module.__dict__.update(names)
    setattr(stub, part, module)
    sys.modules["libdnf5." + part] = module
sys.modules["libdnf5"] = stub
import interp

interp.ensure = lambda *a, **k: None
import rpm_helper

failures = 0


def check(what, got, want):
    global failures
    ok = got == want
    failures += not ok
    print("  %s %s%s" % ("ok  " if ok else "FAIL", what, "" if ok else "\n       got  %r\n       want %r" % (got, want)))


def explain(names, logs=()):
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        rpm_helper.explain_skipped(names, list(logs))
    return {e["name"]: e for e in map(json.loads, out.getvalue().splitlines())}, err.getvalue()


events, detail = explain(["dux-music", "bash", "mesa"], ["cannot install mesa-26 because of a pin"])
check("another vendor is named, both sides", events["dux-music"],
      {"event": "op-skipped", "name": "dux-music", "reason": "vendor",
       "from": "Duxova", "to": "Fedora Copr - user duxlabs"})
check("no build on offer", events["bash"]["reason"], "no-newer")
check("same vendor, named in the solver's log", events["mesa"]["reason"], "conflict")
check("the details carry a command that is safe to paste",
      "--allow-vendor-change-to='Fedora Copr - user duxlabs' dux-music" in detail, True)
allowed = True
check("vendor changes already allowed: not the reason", explain(["dux-music"])[0]["dux-music"]["reason"], "no-newer")
allowed, has_option = False, False
check("a libdnf5 without the option", explain(["dux-music"])[0]["dux-music"]["reason"], "no-newer")

print("all passed" if not failures else "%d failed" % failures)
sys.exit(1 if failures else 0)
