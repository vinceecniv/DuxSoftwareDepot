import QtQuick
import Quickshell
import qs.Common

// What a story is, in words and symbols: its headline and kicker, the marks
// on its tile, how far a run has got with it, and how urgent a set of them
// is. One copy for the run dashboard (RunDashboard.qml) and the dashboard in
// the bar popout (PopoutDashboard.qml), so the two always say the same.
//
// Not used by the widget file itself: an update in place that adds it then
// leaves the widget loading (docs/DEVELOPMENT.md, scripts/test_hot_update.py).
QtObject {
    id: facts

    property var engine: null
    property var widgetRoot: null
    // The state of the run the stories belong to
    property bool pending: false
    property bool preparing: false
    property bool live: false
    property bool settling: false
    property var edition: null
    property bool reviewing: false

    // A saved run outlives its snapshot. Only the current receipt can say
    // that activation is still pending, even if the banner was dismissed.
    readonly property bool simulated: Backend.replaying || !!(edition && edition.replay) || !!(widgetRoot && widgetRoot.staged)
    readonly property string snapshot: {
        if (simulated || !Backend.hasPendingSnapshot)
            return "";
        const id = Backend.pendingSnapshot.default;
        return !reviewing || (edition && edition.snapshot === id) ? id : "";
    }
    readonly property bool systemRestartPending: !!snapshot || (!reviewing && !simulated
        && (Backend.liveRebootNeeded || (Backend.ostree && !!(widgetRoot && widgetRoot.rebootRecommended))))
    readonly property string systemLabel: Tr.t("System packages") + (snapshot ? " (#" + snapshot + ")" : "")
    readonly property string restartAdvice: systemLabel + " · " + Tr.t("A restart is needed")

    // A later snapshot can carry an earlier update, and need not carry
    // every package in the story. Look for the version due at boot.
    function awaitingBoot(st) {
        return !!snapshot && !pending && st.id.startsWith("system/") && storyState(st) === "done"
            && (st.packages || []).some(name => Backend.stagedVersion(Backend.pendingChange(name), st.to));
    }

    // Old editions can contain process and service checks against the
    // running root. Restarting those processes cannot switch the root.
    function applicableChecks(ed) {
        const checks = ed && ed.after ? ed.after.checks || [] : [];
        if (!Backend.stagedActivation || !ed || ed.replay)
            return checks;
        return checks.filter(c => !((c.kind === "stale" || c.kind === "service") && (c.story || "").startsWith("system/")));
    }

    readonly property var afterChecks: {
        if (live || !edition || !edition.after)
            return [];
        const checks = applicableChecks(edition);
        if (!systemRestartPending)
            return checks;
        return [{ kind: "reboot", needed: true, snapshot: snapshot }].concat(checks.filter(c => c.kind !== "reboot"));
    }

    // A story list with the user's favourites marked and lifted: a
    // favourite counts as much as an app opened every day
    function sortStories(list, favorites) {
        const favs = favorites || [];
        if (!favs.length && !list.length)
            return list;
        const out = list.map(st => {
            if (favs.indexOf(st.id) === -1)
                return st;
            return Object.assign({}, st, {
                fav: true
            });
        });
        // One order for every state of the same run: security first (by
        // severity, then by CVEs), then what touches this system (a running
        // service, the kernel, the desktop), then what you use; a favourite
        // goes first within its group; the edition's rank settles the rest
        const tier = st => {
            const f = st.facts || ({});
            if (cvesOf(st) >= 0)
                return 3;
            if ((f.services || []).length > 0 || f.role === "kernel" || f.role === "desktop")
                return 2;
            return (f.uses || 0) > 0 ? 1 : 0;
        };
        const sev = st => ({ critical: 4, important: 3, high: 3, moderate: 2, medium: 2, low: 1 })[(((st.facts || {}).advisory) || {}).severity] || 0;
        return out.sort((a, b) => tier(b) - tier(a) || (b.fav ? 1 : 0) - (a.fav ? 1 : 0) || sev(b) - sev(a) || Math.max(0, cvesOf(b)) - Math.max(0, cvesOf(a)) || (b.rank || 0) - (a.rank || 0));
    }

    function cap(t) {
        return t ? t.charAt(0).toUpperCase() + t.slice(1) : t;
    }

    function shortVer(v) {
        return (v || "").replace(/^\d+:/, "").replace(/\.(fc|el)\d+.*$/, "");
    }

    // A version as it reads: without epoch, distribution tag or release,
    // and a git snapshot as its commit count ("git 5861"). The full string
    // is in the tooltip.
    function displayVersion(v) {
        let t = shortVer(v).replace(/-\d+(\.\d+)*$/, "");
        let m = /^(.*?)[.^~+_-]?git[._]?(\d+)(?![0-9a-f])/i.exec(t) || /^(.*?)[.^~+](\d+)\.git[0-9a-f]{6,}/i.exec(t);
        if (m) {
            const base = m[1].replace(/[.^~+_-]+$/, "");
            return (base && !/^0(\.0)*$/.test(base) ? base + " " : "") + "git " + m[2];
        }
        return t;
    }

    // How much an app is used, in words rather than a count: the launcher's
    // count is a sample, not a measurement
    function usage(f) {
        const uses = f.uses || 0;
        if (uses <= 0)
            return "";
        const ago = f.lastUsed > 0 ? Date.now() / 1000 - f.lastUsed : 1e9;
        const often = uses >= 10;
        if (often && ago < 36 * 3600)
            return "daily";
        if (often && ago < 7 * 86400)
            return "often";
        if (ago < 7 * 86400)
            return "week";
        if (often)
            return "before";
        return "sometimes";
    }

    function usageWord(f) {
        switch (usage(f)) {
        case "daily":
            return Tr.t("in daily use");
        case "often":
            return Tr.t("in regular use");
        case "week":
            return Tr.t("used this week");
        case "before":
            return Tr.t("used regularly before");
        case "sometimes":
            return Tr.t("in use");
        }
        return "";
    }

    // A story's CVEs, -1 when it is not about security. The advisory's, or
    // the ones its notes name: the same count the figure at the top adds
    // up, so the card and the figure never disagree.
    function cvesOf(st) {
        const f = st.facts || ({});
        const adv = f.advisory;
        if (adv && adv.type === "security")
            return f.cves !== undefined ? f.cves : (adv.ids || []).filter(i => i.toUpperCase().indexOf("CVE-") === 0).length;
        if ((f.cves || 0) > 0)
            return f.cves;
        if ((st.noteCves || []).length > 0)
            return st.noteCves.length;
        return -1;
    }

    function severityLabel(sev) {
        switch (sev) {
        case "critical":
            return Tr.t("critical");
        case "important":
        case "high":
            return Tr.t("important");
        case "moderate":
        case "medium":
            return Tr.t("moderate");
        case "low":
            return Tr.t("low");
        }
        return sev;
    }

    // Four steps, each its own colour and sign: red for critical, between
    // red and amber for important, amber for moderate, quiet for low
    function severityRank(sev) {
        return ({ critical: 4, important: 3, high: 3, moderate: 2, medium: 2, low: 1 })[sev] || 0;
    }

    function mixColor(a, b, t) {
        return Qt.rgba(a.r * (1 - t) + b.r * t, a.g * (1 - t) + b.g * t, a.b * (1 - t) + b.b * t, 1);
    }

    // The theme's own red, made full and clear: the one colour on the page
    // that has to stand out, whatever the theme makes of its error tone
    readonly property color criticalRed: Qt.hsla(Theme.error.hslHue >= 0 ? Theme.error.hslHue : 0, Math.max(0.78, Theme.error.hslSaturation), Theme.isLightMode ? 0.48 : 0.58, 1)

    function severityColor(sev) {
        switch (severityRank(sev)) {
        case 4:
            return criticalRed;
        case 3:
            return mixColor(criticalRed, Theme.warning, 0.55);
        case 2:
            return Theme.warning;
        case 1:
            return Theme.surfaceVariantText;
        }
        return Theme.warning;
    }

    // The same, as text: deeper on a light theme, where the fill colours
    // are too pale to read
    function severityInk(sev) {
        const c = severityColor(sev);
        return Theme.isLightMode ? Qt.darker(c, 1.45) : c;
    }

    function severityIcon(sev) {
        switch (severityRank(sev)) {
        case 4:
            return "release_alert";
        case 3:
            return "warning";
        case 2:
            return "priority_high";
        case 1:
            return "info";
        }
        return "priority_high";
    }

    function headline(st) {
        const f = st.facts || ({});
        const to = displayVersion(st.to);
        if (f.failedAll && !pending && !live)
            return Tr.t("%1 was not updated").arg(st.name);
        const n = cvesOf(st);
        if (n > 0)
            return n === 1 ? Tr.t("%1 %2 closes a vulnerability").arg(st.name).arg(to) : Tr.t("%1 %2 closes %3 vulnerabilities").arg(st.name).arg(to).arg(n);
        if (n === 0)
            return Tr.t("Security update for %1").arg(st.name);
        if (f.role === "kernel")
            return Tr.t("New kernel: %1").arg(to);
        if (f.role === "desktop" && f.commits > 0)
            return f.commits === 1 ? Tr.t("New build of %1, your desktop: 1 commit").arg(st.name) : Tr.t("New build of %1, your desktop: %2 commits").arg(st.name).arg(f.commits);
        if (f.jump === "major")
            return Tr.t("%1 goes to version %2").arg(st.name).arg(to);
        // The kicker says how it is used; the headline says what it is
        if (f.uses > 0)
            return f.jump === "git" ? Tr.t("New build of %1").arg(st.name) : Tr.t("New version of %1: %2").arg(st.name).arg(to);
        return st.name + " " + displayVersion(st.to);
    }

    function kicker(st) {
        const k = _kicker(st);
        return st.fav ? "★ " + Tr.t("Favorite") + (k ? " · " + k : "") : k;
    }

    function _kicker(st) {
        if (awaitingBoot(st))
            return cap(Tr.t("takes effect after reboot"));
        const f = st.facts || ({});
        const adv = f.advisory;
        if (adv && adv.type === "security")
            return cap(Tr.t("security update")) + (adv.severity ? " · " + severityLabel(adv.severity) : "");
        if (f.role === "kernel")
            return cap(Tr.t("kernel"));
        if (f.role === "desktop")
            return cap(Tr.t("your desktop"));
        if ((f.services || []).length)
            return cap(Tr.t("%1 is running").arg(f.services[0].replace(/\.service$/, "")));
        if (f.uses > 0)
            return cap(usageWord(f));
        if (f.jump === "major")
            return cap(Tr.t("major version"));
        return "";
    }

    // What a story is about, as symbols: each {key, icon, color, label}.
    // The same facts as its labels (chipsOf), in the same order.
    function marks(st) {
        if (!st)
            return [];
        const f = st.facts || ({});
        const out = [];
        if (cvesOf(st) >= 0) {
            const sev = f.advisory ? f.advisory.severity || "" : "";
            const n = cvesOf(st);
            out.push({ key: "security", icon: "shield", color: sev ? severityColor(sev) : Ui.failColor, label: Tr.t("security") + (sev ? " · " + severityLabel(sev) : "") + (n > 0 ? " · " + (n === 1 ? Tr.t("1 CVE") : Tr.t("%1 CVEs").arg(n)) : "") });
        }
        if (f.role === "kernel")
            out.push({ key: "kernel", icon: "memory", color: Theme.tertiary, label: Tr.t("kernel") });
        else if (f.role === "desktop")
            out.push({ key: "desktop", icon: "space_dashboard", color: Theme.tertiary, label: Tr.t("your desktop") });
        if ((f.services || []).length)
            out.push({ key: "service", icon: "settings_suggest", color: Theme.tertiary, label: f.services.map(u => Tr.t("%1 is running").arg(u.replace(/\.service$/, ""))).join(", ") });
        if (st.fav)
            out.push({ key: "favorite", icon: "star", color: Theme.primary, label: Tr.t("favorite") });
        const use = usage(f);
        if (use === "daily" || use === "often")
            out.push({ key: "popular", icon: "local_fire_department", color: Theme.primary, label: usageWord(f) });
        else if (use !== "")
            out.push({ key: "used", icon: "person", color: Theme.surfaceVariantText, label: usageWord(f) });
        if (f.jump === "major")
            out.push({ key: "major", icon: "new_releases", color: Theme.secondary, label: Tr.t("major version") });
        if (st.routine)
            out.push({ key: "routine", icon: "autorenew", color: Theme.surfaceVariantText, label: Tr.t("updated often") });
        return out;
    }

    // A story's picture: its own icon, the shell's logo for the shell, or
    // a symbol for its kind when it has none (niri ships no icon)
    function iconFor(st) {
        if (!st)
            return "";
        const icon = st.icon || "";
        // This plugin's own update carries its own mark
        if (st.id === "plugin/dankSoftwareDepot" && widgetRoot && widgetRoot.appIconSource)
            return widgetRoot.appIconSource.toString();
        if (icon)
            return icon.indexOf("/") === 0 ? "file://" + icon : Quickshell.iconPath(icon, true);
        // The shell, Dux's own projects, and the projects whose icons the
        // plugin carries
        const m = /^system\/(.+)$/.exec(st.id || "");
        const own = m && widgetRoot && typeof widgetRoot.projectIcon === "function" ? widgetRoot.projectIcon(m[1]) : "";
        return own ? "file://" + own : "";
    }

    // Whether a story's own icon takes the tint: the projects whose icons
    // the plugin carries say so themselves
    function tintable(st) {
        if (st && st.id === "plugin/dankSoftwareDepot")
            return false;
        const m = /^system\/(.+)$/.exec((st && st.id) || "");
        return !m || !widgetRoot || typeof widgetRoot.iconTintable !== "function" || widgetRoot.iconTintable(m[1]);
    }

    // "done", "active", "error" or "pending" for a story right now
    function storyState(st) {
        if (pending)
            return "pending";
        if (!live && !settling)
            return st.status === "error" ? "error" : "done";
        const states = engine.itemStates || ({});
        const keys = st.id.indexOf("system/") === 0 ? st.packages.map(n => "system/" + n) : [st.id];
        let done = 0, err = 0, active = 0, n = 0;
        for (const k of keys) {
            const s = states[k];
            if (!s)
                continue;
            n++;
            // "confirming": installed, asked of the package database at the
            // end of the pass; the answer can still make it an error
            if (s.status === "done" || s.status === "confirming")
                done++;
            else if (s.status === "error")
                err++;
            else if (s.status === "active")
                active++;
        }
        if (n === 0)
            return "pending";
        if (err === n)
            return "error";
        if (done + err === n)
            return "done";
        return active > 0 || done > 0 ? "active" : "pending";
    }

    // How far a story is, 0 to 1: its packages' share of the work, each
    // weighed alike. The engine puts a download at 0.7 of a package.
    function storyFill(st) {
        if (!st || pending || preparing)
            return 0;
        if (!live && !settling)
            return 1;
        const states = engine.itemStates || ({});
        const keys = st.id.indexOf("system/") === 0 ? (st.packages || []).map(n => "system/" + n) : [st.id];
        let sum = 0, n = 0;
        for (const k of keys) {
            const s = states[k];
            if (!s)
                continue;
            n++;
            sum += s.status === "done" || s.status === "confirming" || s.status === "error" ? 1 : Math.max(0, Math.min(1, s.fraction || 0));
        }
        return n ? sum / n : 0;
    }

    // Before the system pass we can only predict a reboot. Once it ends,
    // a failed, cancelled or empty transaction must not create one.
    function willStage(st) {
        if (pending)
            return true;
        if (!live || !engine)
            return false;
        const states = engine.itemStates || {};
        return (st.packages || []).some(name => {
            const item = states["system/" + name];
            // rpm-ostree has no snapshot number here. Its restart flag is
            // saved only when the last pass, perhaps a Flatpak, finishes.
            return item && !item.nothingToDo && item.status !== "error" && (item.status !== "done" || Backend.ostree);
        });
    }

    function predictions(stories) {
        const out = [];
        let systemRestart = systemRestartPending;
        for (const st of stories) {
            const f = st.facts || ({});
            // Logging in again would start the old desktop from the running
            // system. A plugin in the same run still takes effect as usual.
            if (Backend.stagedActivation && st.id.startsWith("system/")) {
                systemRestart = systemRestart || willStage(st);
                continue;
            }
            if (f.role === "kernel")
                out.push({ kind: "reboot", story: st.id, text: Tr.t("Restart to use the new kernel") });
            else if (/^system\/(dms|quickshell)$/.test(st.id) || st.id === "plugin/dankSoftwareDepot")
                out.push({ kind: "shell", story: st.id, text: Tr.t("The shell restarts to use the new %1").arg(st.name) });
            else if (f.role === "desktop")
                out.push({ kind: "relogin", story: st.id, text: Tr.t("Log out and back in to use the new %1").arg(st.name) });
            for (const u of f.services || [])
                out.push({ kind: "service", story: st.id, unit: u, text: Tr.t("%1 uses the new version once it restarts").arg(u.replace(/\.service$/, "")) });
        }
        if (systemRestart && !out.some(x => x.kind === "reboot"))
            out.push({ kind: "reboot", text: restartAdvice });
        // The same order in every state: the weightiest first
        const order = { reboot: 0, relogin: 1, shell: 2, service: 3 };
        out.sort((a, b) => order[a.kind] - order[b.kind] || a.text.localeCompare(b.text));
        if (!out.some(x => x.kind === "reboot"))
            out.push({ kind: "calm", text: Tr.t("No restart of the computer needed") });
        return out;
    }

    // How urgent what is pending is, in one sentence: the worst severity
    // among its security fixes
    function urgency(stories) {
        // How urgent: the worst severity among what is ready
        const rank = { critical: 3, important: 2, high: 2, moderate: 1, medium: 1, low: 0 };
        let worst = -1;
        for (const st of stories) {
            const adv = (st.facts || {}).advisory;
            if (cvesOf(st) >= 0)
                worst = Math.max(worst, adv && adv.severity in rank ? rank[adv.severity] : 0);
        }
        return worst >= 3 ? Tr.t("Worth installing soon: it fixes a critical vulnerability.") : (worst === 2 ? Tr.t("Worth installing soon: it fixes an important vulnerability.") : (worst >= 0 ? Tr.t("Security fixes, none urgent.") : Tr.t("Nothing urgent.")));
    }
}
