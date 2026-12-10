import QtQuick
import QtQuick.Layouts
import QtQuick.Controls as QQC
import Quickshell
import Quickshell.Io
import qs.Common
import qs.Services
import qs.DCommon.Widgets
import qs.Widgets

// The run dashboard: an update run as an instrument panel, live while it
// runs and kept afterwards (scripts/edition.py).
//
// Everything on it comes from code over data: the engine's own account of
// the run (timeline, throughput, phases), the advisories, DMS's launcher
// history, what the machine says after the run, and the notes the projects
// and packagers wrote, shown as they wrote them. Sentences are templates in
// the user's language over facts; nothing is generated.
//
// Used by UpdaterWindow only. The widget does not instantiate it, so an
// update in place that adds it does not break the widget (DEVELOPMENT.md).
Item {
    id: dash

    property var engine: null
    property var widgetRoot: null
    // The window: the overview's facts (restSystemRows and the rest), the
    // reclaim card, and the formatting it already does
    property var host: null
    property var store: null
    // Called with a package name to show it in the Installed tab
    property var showInstalled: null
    signal closeRequested
    signal listRequested

    // ── Data ─────────────────────────────────────────────────────────────────
    readonly property bool live: engine !== null && (engine.running || engine.phase === "verifying")
    // Before a run: the updates that are ready, read the same way. A run
    // that has just finished stays on screen until it is closed, and the
    // last run is a press away.
    // A run opened from the log: shown as it was, whatever waits now, until
    // "Back to now"
    property bool reviewing: false
    signal backToNow
    readonly property int pendingCount: widgetRoot && widgetRoot.effectiveCount !== undefined ? widgetRoot.effectiveCount : 0
    // At rest: nothing to install and no run on screen. The last run is
    // shown with what the overview used to say about the system.
    // Just after a run, until its own edition is built: the run as it went,
    // not the edition of the run before it
    readonly property bool settling: {
        if (live || reviewing || !widgetRoot || !engine || widgetRoot.runStartUnix <= 0 || !widgetRoot.previewEdition)
            return false;
        const ed = widgetRoot.latestEdition;
        if (ed && ed.ts >= widgetRoot.runStartUnix - 10)
            return false;
        return engine.phase !== "idle" || pendingCount === 0;
    }
    // At rest the left column holds one short card (the system) beside
    // security and "After this run": the latter moves left when that side
    // is the shorter one, which always brings the two columns closer.
    readonly property real leftCardH: systemPanel.visible ? systemPanel.implicitHeight : -1
    // Security as it is at five rows, its header included: what it is
    // weighed at, before it grows into the room beside it
    readonly property real secBaseH: secFlick.baseH + 56
    // Outside rest the left column has no card of its own (the tiles above
    // say what is downloaded, fill as it is, and say how it went): security
    // and "After this run" go side by side instead of one under the other
    readonly property bool pairPending: !resting && grid.wide && secPanel.advised.length > 0
    readonly property bool afterLeft: {
        if (pairPending)
            return true;
        if (pending || live || settling || !grid.wide || !secPanel.visible)
            return false;
        return leftCardH >= 0 && leftCardH < secBaseH;
    }
    readonly property bool resting: !live && !reviewing && !settling && engine !== null && engine.phase === "idle" && pendingCount === 0
    readonly property bool checking: SystemUpdateService.isChecking === true
    // A check while nothing runs: the ring shows how far it is, as it does
    // for a run
    // Not over a run that has just finished: its outcome is what the band
    // is for then, and the check after a run is routine
    readonly property bool checkShown: checking && !live && engine !== null && engine.phase === "idle"
    // The ring is also a button: before a run it starts one, at rest it
    // starts a check — what the overview's logo did
    readonly property string ringAction: live || checking || reviewing ? "" : (pending ? "update" : (resting ? "check" : ""))
    // Updates found, their reading not built yet: the seconds between a
    // check's answer and the preview of it. Neither the last run (that is
    // not what waits) nor the pending view (there is nothing to show yet)
    readonly property bool preparing: !live && !reviewing && !settling && engine !== null && engine.phase === "idle" && pendingCount > 0 && widgetRoot !== null && !widgetRoot.pendingEdition
    readonly property bool pending: !live && !reviewing && engine !== null && engine.phase === "idle" && pendingCount > 0 && widgetRoot !== null && !!widgetRoot.pendingEdition
    // The advisories and the sizes are still coming in, so what the stories
    // add up to is not yet what they will add up to
    // ...but never indefinitely. One of the three streams can stall — a
    // debounce that keeps being restarted, a helper that never answers —
    // and a figure that resolves to nothing is worse than a figure that is
    // a little behind. Past the deadline it shows what it has.
    // Inline components do not resolve `flick`: it comes back as an object
    // with no properties at all. The root id does resolve, so the page is
    // reached through it.
    readonly property var page: flick
    readonly property bool factsSettling: widgetRoot !== null && widgetRoot.pendingFactsSettling && holdCap.running
    // This was a flat fifteen seconds, which was wrong: a reading that takes
    // longer than that — and on a large list it does — had the hold let go
    // while the advisories were still out, so the dashboard said "nothing
    // urgent" and took it back a moment later. The very thing it was meant
    // to prevent. It is a stall detector now: every sign of progress puts it
    // back, so it only gives way when a stream has genuinely gone quiet.
    Timer {
        id: holdCap
        interval: 20000
        Component.onCompleted: if (dash.widgetRoot && dash.widgetRoot.pendingFactsSettling) restart()
    }
    Connections {
        target: dash.widgetRoot
        ignoreUnknownSignals: true
        function onPendingFactsSettlingChanged() {
            if (dash.widgetRoot.pendingFactsSettling)
                holdCap.restart();
        }
        function onFactsTickChanged() {
            if (dash.widgetRoot.pendingFactsSettling)
                holdCap.restart();
        }
    }
    // The edition on screen: the one the widget built at the end of a run;
    // while a run goes, the preview built at its start; before one, the
    // reading of what is pending
    readonly property var edition: {
        if (!widgetRoot)
            return null;
        if (live)
            return widgetRoot.previewEdition || null;
        if (reviewing)
            return widgetRoot.latestEdition || null;
        if (settling)
            return widgetRoot.previewEdition;
        if (pending)
            return widgetRoot.pendingEdition || null;
        if (preparing)
            return null;
        return widgetRoot.latestEdition || null;
    }
    // The edition's stories, with the user's favourites marked and lifted:
    // a favourite counts as much as an app opened every day
    readonly property var favorites: widgetRoot && widgetRoot.favorites ? widgetRoot.favorites : []
    readonly property var stories: {
        const list = edition && edition.stories ? edition.stories : [];
        const favs = favorites;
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
    // A story's picture: its own icon, the shell's logo for the shell, or
    // a symbol for its kind when it has none (niri ships no icon)
    function iconFor(st) {
        if (!st)
            return "";
        const icon = st.icon || "";
        if (icon)
            return icon.indexOf("/") === 0 ? "file://" + icon : Quickshell.iconPath(icon, true);
        // The shell, Dux's own projects, and the projects whose icons the
        // plugin carries
        const m = /^system\/(.+)$/.exec(st.id || "");
        const own = m && widgetRoot && typeof widgetRoot.projectIcon === "function" ? widgetRoot.projectIcon(m[1]) : "";
        return own ? "file://" + own : "";
    }
    // A list inside the page scrolls to its own edge; past that the page
    // moves on, the way a page within a page is expected to behave. Without
    // it the pointer has to leave the list to scroll the dashboard again.
    // `up` is the scrollers above it, nearest first.
    function scrollBy(view, d) {
        const maxY = Math.max(view.originY, view.contentHeight - view.height + view.originY);
        view.contentY = Math.max(view.originY, Math.min(maxY, view.contentY - d));
        Ui.showScrollbar(view);
    }
    // A section the page has not finished showing scrolls the page first:
    // it comes into view whole before it starts scrolling inside itself.
    function pageFirst(section, d) {
        if (!page || !section || !section.mapToItem || !section.visible)
            return false;
        const at = section.mapToItem(page, 0, 0);
        if (!at)
            return false;
        return d < 0 ? at.y + section.height > page.height + 0.5 : at.y < -0.5;
    }
    function chainTarget(up, d) {
        for (const outer of up)
            if (outer && outer.visible && !atEdge(outer, d))
                return outer;
        return null;
    }
    // Which scroller the last event went to, so the end of the gesture can
    // be handed to the same one
    property var lastWheelTarget: null
    function wheelEnd() {
        const t = lastWheelTarget;
        lastWheelTarget = null;
        if (!t)
            return;
        if (!Ui.releaseOwned(t) && t.forwardWheelEnd)
            t.forwardWheelEnd();
    }
    // `section` is what has to be in view before the list scrolls; the list
    // itself when it is not given
    function wheelWithin(view, up, event, section) {
        event.accepted = true;
        const d = event.pixelDelta.y !== 0 ? event.pixelDelta.y : event.angleDelta.y;
        if (d === 0)
            return;
        // This list until its edge, then the first scroller above it with
        // room left
        const target = pageFirst(section || view, d) && !atEdge(page, d) ? page : (atEdge(view, d) ? chainTarget(up, d) : view);
        if (!target)
            return;
        // A gesture that moves on to another scroller lets the one before it
        // glide out rather than freezing mid-stride
        if (lastWheelTarget && lastWheelTarget !== target)
            wheelEnd();
        lastWheelTarget = target;
        // A list whose handler we own is scrolled by that handler, so it
        // keeps the shell's speed and momentum; the page still has its own.
        // scrollBy is the fallback for a view whose handler was not found.
        if (Ui.wheelToOwned(target, event))
            return;
        if (target.wheelEnabled)
            target.forwardWheel(event);
        else
            scrollBy(target, (event.pixelDelta.y !== 0 ? d : d / 120 * 60) * 3.5);
    }
    // Positive delta scrolls towards the start, as the shell's handler has it
    function atEdge(view, d) {
        const maxY = Math.max(view.originY, view.contentHeight - view.height + view.originY);
        return d > 0 ? view.contentY <= view.originY + 0.5 : view.contentY >= maxY - 0.5;
    }
    function tintable(st) {
        const m = /^system\/(.+)$/.exec((st && st.id) || "");
        return !m || !widgetRoot || typeof widgetRoot.iconTintable !== "function" || widgetRoot.iconTintable(m[1]);
    }
    function symbolFor(st) {
        const f = (st && st.facts) || ({});
        if (f.role === "kernel")
            return "memory";
        if (f.role === "desktop")
            return "space_dashboard";
        return Ui.sourceIcon(f.kind === "system" ? "" : f.kind);
    }
    // The link under a story's lines, to the ones left out. With nothing
    // shown above it, it offers them, rather than "and 1 routine commit"
    // under a sentence that already counts that very commit
    function moreText(st, picked) {
        if (picked.lines.length === 0) {
            if (st && st.notesFrom === "commits")
                return picked.rest === 1 ? Tr.t("Show the commit") : Tr.t("Show the %1 commits").arg(picked.rest);
            return Tr.t("Show the notes (%1)").arg(picked.rest);
        }
        if (picked.routine === picked.rest)
            return picked.rest === 1 ? Tr.t("and 1 routine commit") : Tr.t("and %1 routine commits").arg(picked.rest);
        return picked.routine > 0 ? Tr.t("and %1 more, %2 of them routine").arg(picked.rest).arg(picked.routine) : Tr.t("and %1 more").arg(picked.rest);
    }
    function storyById(id) {
        return stories.find(st => st.id === id) || null;
    }
    // The tiles by id, changed only when the projects in them change: the
    // notes arriving later then fill the tiles on screen instead of
    // building them anew
    property var feedIds: []
    // The order is kept while the projects stay the same: the next reading
    // of the same run (the preview, the run's own edition) ranks a little
    // differently, and a new order builds every tile anew. A new set of
    // projects, or another order picked, does take the new one.
    property string _idsOrder: feedOrder
    function _syncIds() {
        const f = feedStories.map(st => st.id);
        if (f.join("\n") === feedIds.join("\n"))
            return;
        const sameSet = f.length === feedIds.length && f.slice().sort().join("\n") === feedIds.slice().sort().join("\n");
        if (sameSet && _idsOrder === feedOrder)
            return;
        _idsOrder = feedOrder;
        feedIds = f;
    }
    onFeedStoriesChanged: _syncIds()

    // The notes are still on their way: edition.py says, story by story,
    // which it asks the projects for (widgetRoot.notesProgress)
    readonly property var notesProgress: widgetRoot && widgetRoot.notesProgress ? widgetRoot.notesProgress : ({})
    readonly property bool notesMine: {
        const np = notesProgress;
        if (!np.active)
            return false;
        if (np.which === "pending")
            return pending;
        if (np.which === "preview")
            return live || settling;
        return !pending && !live && !preparing && !settling;
    }
    readonly property bool notesLoading: notesMine || (pending && widgetRoot !== null && widgetRoot.editionNotesLoading === true && !notesProgress.started)
    // For one story: "fetching" while asked for, "queued" while it waits
    // its turn, "" otherwise (its notes are in, or none are asked for)
    function notesWait(st) {
        if (!notesMine || !st || !st.id)
            return notesLoading && !notesProgress.started ? "queued" : "";
        if ((notesProgress.busy || []).indexOf(st.id) >= 0)
            return "fetching";
        return (notesProgress.ids || []).indexOf(st.id) >= 0 ? "queued" : "";
    }
    function notesWaitText(st) {
        switch (notesWait(st)) {
        case "fetching":
            return Tr.t("fetching notes from the project…");
        case "queued":
            return Tr.t("notes on their way…");
        }
        return "";
    }
    // What is being worked on behind the page, for the strip in the band:
    // the reading of the updates, the notes, the write-up after a run.
    // fraction -1: how far is not known.
    readonly property var work: {
        if (!widgetRoot || reviewing)
            return null;
        if (preparing && widgetRoot.pendingEditionBusy)
            return {
                text: Tr.t("Reading the %1 updates: what they are, where they come from, what they fix…").arg(pendingCount),
                fraction: -1
            };
        if (notesMine) {
            const np = notesProgress;
            if (!np.started)
                return {
                    text: Tr.t("Getting ready to fetch the projects' release notes…"),
                    fraction: -1
                };
            if (np.total > 0) {
                // The ones still waiting on their project, by name: a few,
                // then how many more
                const names = (np.busy || []).map(id => (storyById(id) || {}).name || "").filter(x => x);
                const named = names.length > 3 ? Tr.t("%1 and %2 more").arg(names.slice(0, 3).join(", ")).arg(names.length - 3) : names.join(", ");
                return {
                    text: named ? Tr.t("Release notes from the projects · %1 of %2 · waiting on %3…").arg(np.done).arg(np.total).arg(named) : Tr.t("Release notes from the projects · %1 of %2…").arg(np.done).arg(np.total),
                    fraction: np.done / np.total
                };
            }
        }
        if (!live && !pending && !preparing) {
            switch (widgetRoot.editionStep) {
            case "build":
            case "resume":
                return {
                    text: Tr.t("Writing up the run…"),
                    fraction: -1
                };
            case "after":
                return {
                    text: Tr.t("Checking what still needs a restart…"),
                    fraction: -1
                };
            }
        }
        return null;
    }

    // ── Entrances ──
    // Each card fades in and rises a little, later the further down and to
    // the right it sits, so the page reads top to bottom when it opens, when
    // the state changes and when other projects come in; not when only the
    // notes arrive
    readonly property bool motion: Ui.busyMotion
    property int wave: 0
    property double waveAt: 0
    readonly property string phaseKey: live ? "live" : (pending || preparing ? "pending" : (resting ? "rest" : "last"))
    readonly property string storyKey: stories.map(st => st.id + "@" + st.to).join(",")
    onPhaseKeyChanged: waveTimer.restart()
    onStoryKeyChanged: waveTimer.restart()
    // One run goes through several readings of the same projects (the
    // pending list, the run's preview, the run's own edition) and several
    // states (ready, live, finished): the page came in anew at each, three
    // times in the first seconds and twice again at the end. It comes in
    // again only when it shows mostly other projects than the last time.
    property var _wavedIds: []
    function _newContent() {
        const now = stories.map(st => st.id);
        const was = _wavedIds;
        if (now.length === 0)
            return false;
        if (was.length === 0)
            return true;
        const seen = {};
        for (const id of was)
            seen[id] = true;
        const shared = now.filter(id => seen[id]).length;
        return shared < Math.max(now.length, was.length) / 2;
    }
    Timer {
        id: waveTimer
        interval: 40
        onTriggered: {
            if (!dash._newContent())
                return;
            dash._wavedIds = dash.stories.map(st => st.id);
            dash.startWave();
        }
    }
    function startWave() {
        waveAt = Date.now();
        wave++;
    }
    // A new card created just after a wave joins it
    function inWave() {
        return Date.now() - waveAt < 900;
    }
    function revealDelay(item) {
        // The wave is delayed, and a card can be gone by the time it runs
        const p = item && item.mapToItem ? item.mapToItem(dash, 0, 0) : null;
        if (!p)
            return 0;
        return Math.round(Math.max(0, Math.min(560, p.y * 0.28 + p.x * 0.05)));
    }
    function reveal(item, anim) {
        anim.stop();
        if (!motion || !item.visible) {
            item.opacity = 1;
            item.rise = 0;
            return;
        }
        // Hidden at once, started once the layout has placed it
        item.opacity = 0;
        Qt.callLater(() => {
            // Delayed: the card can be gone before this runs
            if (!item || !anim || !anim.restart)
                return;
            anim.delay = dash.revealDelay(item);
            anim.restart();
        });
    }
    Component.onCompleted: {
        _syncIds();
        _wavedIds = stories.map(st => st.id);
        startWave();
    }

    // The GitHub repository a story's notes came from ("owner/name"), for
    // the references in them
    function repoOf(st) {
        const m = /github\.com\/([^\/]+\/[^\/#?]+)/.exec((st && (st.notesUrl || st.homepage)) || "");
        return m ? m[1].replace(/\.git$/, "") : "";
    }
    // Where a line of notes points: a URL in it, a CVE, or a pull request
    // or issue of the project ("(#4411)")
    function linkOf(line, repo) {
        let m = /https?:\/\/[^\s)>\]]+/.exec(line);
        if (m)
            return m[0];
        m = /\bCVE-\d{4}-\d{4,}\b/i.exec(line);
        if (m)
            return "https://www.cve.org/CVERecord?id=" + m[0].toUpperCase();
        m = /(?:^|[\s(])#(\d+)\b/.exec(line);
        if (m && repo)
            return "https://github.com/" + repo + "/issues/" + m[1];
        return "";
    }

    // The order of the tiles: relevance, security, size, name
    property string feedOrder: "relevance"
    readonly property var feedStories: {
        const list = stories.slice();
        switch (feedOrder) {
        case "security":
            return list.sort((a, b) => cvesOf(b) - cvesOf(a) || b.rank - a.rank);
        case "size":
            return list.sort((a, b) => storyBytes(b) - storyBytes(a) || b.rank - a.rank);
        case "name":
            return list.sort((a, b) => a.name.localeCompare(b.name));
        }
        return list;
    }

    // ── Tiles ──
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
    // The symbols in use on the tiles, each once, with what it means
    readonly property var markLegend: {
        const words = {
            security: Tr.t("security"),
            kernel: Tr.t("kernel"),
            desktop: Tr.t("your desktop"),
            service: Tr.t("runs here"),
            favorite: Tr.t("favorite"),
            popular: Tr.t("used often"),
            used: Tr.t("you use it"),
            major: Tr.t("major version"),
            routine: Tr.t("updated often")
        };
        const seen = {}, out = [];
        for (const st of stories)
            for (const m of marks(st))
                if (!seen[m.key]) {
                    seen[m.key] = true;
                    out.push({ key: m.key, icon: m.icon, color: m.key === "security" ? Ui.failColor : m.color, label: words[m.key] || m.label });
                }
        const order = Object.keys(words);
        return out.sort((a, b) => order.indexOf(a.key) - order.indexOf(b.key));
    }
    // The tile under the pointer, after a moment, and where it is; the
    // story opened in full
    property string hoverId: ""
    property var hoverRect: null
    property string detailId: ""
    readonly property var detailStory: detailId !== "" ? storyById(detailId) : null

    function toggleFavorite(id) {
        if (widgetRoot && typeof widgetRoot.toggleFavorite === "function")
            widgetRoot.toggleFavorite(id);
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
    readonly property bool hasTimeline: engine !== null && engine.runTimeline !== undefined
    readonly property real elapsed: live ? clock : (settling ? (engine.runElapsed || 0) : (edition ? (edition.duration || 0) : 0))

    // The run's clock, read every frame while it runs: the engine reports
    // twice a second, and everything drawn against time follows this one
    // instead, so bars grow and the axes move smoothly
    property real clock: 0
    function _readClock() {
        if (!engine)
            return 0;
        const started = engine._runStartedAt || 0;
        return started > 0 ? (Date.now() - started) / 1000 : (engine.runElapsed || 0);
    }
    FrameAnimation {
        running: dash.live && dash.visible
        onTriggered: dash.clock = dash._readClock()
    }
    onLiveChanged: {
        clock = _readClock();
        _updateEstimate();
    }
    // Bytes per second, a sample every rateStep
    readonly property var rate: live || settling ? (engine.runRate || []) : (edition ? (edition.rate || []) : [])
    // Seconds between two of those samples
    readonly property real rateStep: live || settling ? (engine.runRateStep || 0.5) : (edition ? (edition.rateStep || 0.5) : 0.5)
    readonly property var phaseLog: live || settling ? (engine.runPhaseLog || []) : (edition ? (edition.phases || []) : [])
    readonly property var afterChecks: (!live && edition && edition.after) ? (edition.after.checks || []) : []
    // The kernel's story, which has its own card holding its notes: at
    // rest too, where it says what the last run did to the kernel
    readonly property var kernelStory: {
        return stories.find(x => (x.facts || {}).role === "kernel") || null;
    }
    property var dismissed: ({})
    property string selected: stories.length > 0 ? stories[0].id : ""

    // The timeline per story: from the edition after the run, from the engine
    // while it runs (a story's span is the span of its packages)
    function storySpans(st) {
        // Just after the run its edition is not there yet: the engine still
        // holds what it measured
        if (!live && !settling) {
            const t = st.t || ({});
            return t.dl || t.inst ? {
                dl: t.dl,
                inst: t.inst,
                work: null
            } : t;
        }
        const tl = engine.runTimeline || ({});
        const spans = {
            dl: null,
            inst: null,
            work: null
        };
        const keys = st.id.indexOf("system/") === 0 ? st.packages.map(n => "system/" + n) : [st.id];
        function widen(name, a, b) {
            for (const k of keys) {
                const e = tl[k];
                if (!e || e[a] === undefined)
                    continue;
                const cur = spans[name] || [e[a], e[b] !== undefined ? e[b] : null];
                cur[0] = Math.min(cur[0], e[a]);
                if (e[b] !== undefined)
                    cur[1] = Math.max(cur[1] || 0, e[b]);
                spans[name] = cur;
            }
        }
        widen("dl", "d0", "d1");
        widen("inst", "i0", "i1");
        // The generic "worked on" span is for passes without phases; a
        // package the helper reported phases for has those instead
        if (!spans.dl && !spans.inst)
            widen("work", "w0", "w1");
        return spans;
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

    // "#rrggbb" at an alpha, as a CSS colour the canvas takes
    function withAlpha(hex, a) {
        const n = parseInt(String(hex).slice(1).slice(-6), 16);
        return "rgba(" + ((n >> 16) & 255) + "," + ((n >> 8) & 255) + "," + (n & 255) + "," + a + ")";
    }

    function fmtTime(s) {
        s = Math.max(0, Math.round(s || 0));
        return Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0");
    }
    function mbps(bytesPerSecond) {
        const v = (bytesPerSecond || 0) / 1e6;
        return v < 10 ? v.toLocaleString(Qt.locale(), "f", 1) : Math.round(v).toString();
    }
    function bytes(n) {
        return engine ? engine.formatBytes(n || 0) : String(n);
    }
    function shortVer(v) {
        return (v || "").replace(/^\d+:/, "").replace(/\.(fc|el)\d+.*$/, "");
    }

    // The facts of a story as short phrases, in the order they matter
    function factPhrases(st) {
        const f = st.facts || ({});
        const out = [];
        if (f.failedAll)
            out.push(Tr.t("not installed"));
        const adv = f.advisory;
        if (adv && adv.type === "security") {
            const n = f.cves !== undefined ? f.cves : (adv.ids || []).filter(i => i.toUpperCase().indexOf("CVE-") === 0).length;
            out.push(n > 0 ? (n === 1 ? Tr.t("1 CVE") : Tr.t("%1 CVEs").arg(n)) : Tr.t("security update"));
            if (adv.severity)
                out.push(severityLabel(adv.severity));
        } else if (adv && adv.type === "bugfix") {
            out.push(Tr.t("bug fix"));
        } else if (adv && adv.type === "enhancement") {
            out.push(Tr.t("enhancement"));
        }
        if (f.role === "kernel")
            out.push(Tr.t("kernel"));
        else if (f.role === "desktop")
            out.push(Tr.t("your desktop"));
        for (const u of (f.services || []))
            out.push(Tr.t("%1 is running").arg(u.replace(/\.service$/, "")));
        if (st.fav)
            out.unshift(Tr.t("favorite"));
        if (f.uses > 0)
            out.push(usageWord(f));
        if (f.jump === "major")
            out.push(Tr.t("major version"));
        if (f.jump === "git" && f.commits > 0)
            out.push(f.commits === 1 ? Tr.t("1 commit") : Tr.t("%1 commits").arg(f.commits));
        if (st.routine)
            out.push(Tr.t("updated often"));
        return out;
    }

    // ── In words ─────────────────────────────────────────────────────────────
    // What a run is going to do, is doing, or did, told in sentences: each a
    // template in the user's language over the facts, the notes quoted as
    // their authors wrote them. Tense-free on purpose, so the same sentence
    // holds before, during and after the run.
    function cap(t) {
        return t ? t.charAt(0).toUpperCase() + t.slice(1) : t;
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
            return Tr.t("New build of %1, your desktop: %2 commits").arg(st.name).arg(f.commits);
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
    // A few sentences on what this means here
    function story(st) {
        const f = st.facts || ({});
        const out = [];
        const from = displayVersion(st.from), to = displayVersion(st.to);
        // The headline already counts a desktop build's commits
        if (f.jump === "git" && f.role === "desktop" && f.commits > 0) {
            // nothing to add
        } else if (f.jump === "git")
            out.push(f.commits > 0 ? (f.commits === 1 ? Tr.t("One commit since the previous build.") : Tr.t("%1 commits since the previous build.").arg(f.commits)) : Tr.t("A new build from the project's repository."));
        else if (f.jump === "major")
            out.push(Tr.t("A new major version: from %1 to %2.").arg(from).arg(to));
        else if (from && to)
            out.push(Tr.t("From %1 to %2.").arg(from).arg(to));
        const n = cvesOf(st);
        if (n > 0)
            out.push(n === 1 ? Tr.t("It fixes a known vulnerability, rated %1.").arg(severityLabel(f.advisory.severity || "")) : Tr.t("It fixes %1 known vulnerabilities, rated %2.").arg(n).arg(severityLabel(f.advisory.severity || "")));
        else if (n === 0)
            out.push(Tr.t("The distribution marks it as a security update, rated %1.").arg(severityLabel(f.advisory.severity || "")));
        if (f.role === "kernel")
            out.push(Tr.t("The new kernel is used after a restart."));
        else if (f.role === "desktop")
            out.push(Tr.t("It is part of your desktop."));
        const units = (f.services || []).map(u => u.replace(/\.service$/, ""));
        if (units.length)
            out.push(Tr.t("%1 runs on this system, so this concerns you directly.").arg(units.join(", ")));
        switch (usage(f)) {
        case "daily":
            out.push(Tr.t("You use it every day."));
            break;
        case "often":
            out.push(Tr.t("You use it regularly."));
            break;
        case "week":
            out.push(Tr.t("You used it this week."));
            break;
        case "before":
            out.push(Tr.t("You used it regularly before."));
            break;
        case "sometimes":
            out.push(Tr.t("It is one of the apps you use."));
            break;
        }
        if (f.uses > 0) {
            // said above
        }
        else if ((f.desktopIds || []).length > 0 && f.uses === 0)
            out.push(Tr.t("You have not opened it via the launcher."));
        if (st.routine)
            out.push(Tr.t("A routine build: it came along in recent runs too."));
        if (f.failed > 0 && !pending && !live)
            out.push(f.failedAll ? Tr.t("It was not installed.") : Tr.t("Part of it was not installed."));
        return out.join(" ");
    }
    // The labels of a story, each said once
    function chipsOf(st) {
        const f = st.facts || ({});
        const out = [];
        if (st.fav)
            out.push({ text: "★ " + Tr.t("favorite"), tone: "accent" });
        // One form for security: the severity here, the count in the sentence
        if (cvesOf(st) >= 0) {
            const sev = f.advisory && f.advisory.severity ? severityLabel(f.advisory.severity) : "";
            out.push({ text: Tr.t("security") + (sev ? " · " + sev : ""), tone: "error", sev: f.advisory ? f.advisory.severity || "" : "" });
        }
        if (f.role === "kernel")
            out.push({ text: Tr.t("kernel"), tone: "system" });
        else if (f.role === "desktop")
            out.push({ text: Tr.t("your desktop"), tone: "system" });
        for (const u of f.services || [])
            out.push({ text: Tr.t("%1 is running").arg(u.replace(/\.service$/, "")), tone: "system" });
        if (f.uses > 0)
            out.push({ text: usageWord(f), tone: "plain" });
        if (f.jump === "major")
            out.push({ text: Tr.t("major version"), tone: "plain" });
        if (st.routine)
            out.push({ text: Tr.t("updated often"), tone: "plain" });
        if (f.failedAll && !pending && !live)
            out.push({ text: Tr.t("not installed"), tone: "error" });
        return out;
    }
    // The one sentence that says what this means here: the weightiest fact
    function consequence(st) {
        const f = st.facts || ({});
        if (f.failed > 0 && !pending && !live)
            return f.failedAll ? Tr.t("It was not installed.") : Tr.t("Part of it was not installed.");
        const n = cvesOf(st);
        if (n > 0)
            return n === 1 ? Tr.t("It fixes a known vulnerability.") : Tr.t("It fixes %1 known vulnerabilities.").arg(n);
        if (n === 0)
            return Tr.t("The distribution marks it as a security update.");
        const units = (f.services || []).map(u => u.replace(/\.service$/, ""));
        if (units.length)
            return units.length === 1 ? Tr.t("%1 runs on this system.").arg(units[0]) : Tr.t("%1 run on this system.").arg(units.join(", "));
        if (f.role === "kernel")
            return Tr.t("The core of the system.");
        if (/^system\/(dms|quickshell)$/.test(st.id))
            return Tr.t("Your shell: the bar, the launcher, the notifications.");
        if (f.role === "desktop")
            return Tr.t("Your compositor: it draws and arranges every window.");
        switch (usage(f)) {
        case "daily":
            return Tr.t("You use it every day.");
        case "often":
            return Tr.t("You use it regularly.");
        case "week":
            return Tr.t("You used it this week.");
        case "before":
            return Tr.t("You used it regularly before.");
        case "sometimes":
            return Tr.t("It is one of the apps you use.");
        }
        if (f.jump === "git" && f.commits > 0)
            return f.commits === 1 ? Tr.t("One commit since the previous build.") : Tr.t("%1 commits since the previous build.").arg(f.commits);
        if (f.jump === "major")
            return Tr.t("A new major version.");
        return "";
    }
    // Commits that change nothing a user meets: build and CI plumbing,
    // version bumps, translation syncs, merges
    function routineNote(line) {
        return /^(ci|chore|build|nix|bump|test|tests|style|docs?|refactor)(\([^)]*\))?!?:/i.test(line) || /^(merge|bump|revert "?bump)\b/i.test(line) || /vendorHash|flake\.lock|\bi18n: sync\b|translations? (sync|update)/i.test(line);
    }
    // At most `max` lines worth reading, features and fixes first, with
    // their links; and how many were left out, and how many of those were
    // routine
    // A quoted line without what is not news: a trailing URL, the authors
    // in brackets, "(Changelog for …)"; a line that is only a heading goes
    function cleanNote(line) {
        return line.replace(/\s*https?:\/\/\S+/g, "").replace(/\s*\[[^\]]*\]\s*$/, "").replace(/\s*\(Changelog for [^)]*\)\s*$/i, "").trim();
    }
    function pickNotes(st, max) {
        const lines = st ? st.notes || [] : [], links = st ? st.noteLinks || [] : [];
        const items = lines.map((l, i) => ({ l: cleanNote(l), k: links[i] || linkOf(l, repoOf(st)), i: i })).filter(x => x.l.length > 0 && !/^\w+:?$/.test(x.l));
        const commits = st && st.notesFrom === "commits";
        const keep = commits ? items.filter(x => !routineNote(x.l)) : items;
        const rank = x => /^feat/i.test(x.l) ? 0 : (/^fix/i.test(x.l) ? 1 : 2);
        const ordered = commits ? keep.slice().sort((a, b) => rank(a) - rank(b) || a.i - b.i) : keep;
        const shown = ordered.slice(0, max);
        return { lines: shown.map(x => x.l), links: shown.map(x => x.k), rest: lines.length - shown.length, routine: Math.min(lines.length - shown.length, items.length - keep.length) };
    }

    // Who wrote the notes below a story
    // The whole run in one or two sentences
    function deck() {
        if (!edition)
            return "";
        const n = live ? totalPackages : (pending ? pendingCount : edition.totals.packages);
        const p = stories.length;
        let head;
        if (pending)
            head = n === 1 ? Tr.t("1 update is ready.") : (p === 1 ? Tr.t("%1 updates in 1 project are ready.").arg(n) : Tr.t("%1 updates in %2 projects are ready.").arg(n).arg(p));
        else if (live)
            head = Tr.t("Updating %1 packages in %2 projects.").arg(n).arg(p);
        else
            head = Tr.t("The last run updated %1 packages in %2 projects, %3.").arg(n).arg(p).arg(when(edition.ts));
        const parts = [];
        const sec = stories.filter(st => cvesOf(st) >= 0).length;
        if (sec > 0)
            parts.push(totalCves > 0 ? (sec === 1 ? Tr.t("1 security update closing %1 vulnerabilities").arg(totalCves) : Tr.t("%1 security updates closing %2 vulnerabilities").arg(sec).arg(totalCves)) : (sec === 1 ? Tr.t("1 security update") : Tr.t("%1 security updates").arg(sec)));
        if (stories.some(st => (st.facts || {}).role === "kernel"))
            parts.push(Tr.t("a new kernel"));
        const desk = stories.filter(st => (st.facts || {}).role === "desktop").length;
        if (desk > 0)
            parts.push(Tr.t("%1 for your desktop").arg(desk));
        const used = stories.filter(st => ((st.facts || {}).uses || 0) > 0).length;
        if (used > 0)
            parts.push(used === 1 ? Tr.t("1 app you use") : Tr.t("%1 apps you use").arg(used));
        const major = stories.filter(st => (st.facts || {}).jump === "major").length;
        if (major > 0)
            parts.push(major === 1 ? Tr.t("1 major version") : Tr.t("%1 major versions").arg(major));
        let out = head;
        // Counted while the advisories are still arriving, "Among them"
        // names a few of them and then corrects itself: it waits instead.
        if (pending && factsSettling)
            return out + " " + Tr.t("Reading the updates…");
        if (parts.length)
            out += " " + Tr.t("Among them: %1.").arg(parts.join(", "));
        const failed = !live && !pending ? failedTotal : 0;
        if (failed > 0)
            out += " " + (failed === 1 ? Tr.t("1 package failed.") : Tr.t("%1 packages failed.").arg(failed));
        return out;
    }
    // The status line at rest, as the overview's card had it
    // ── Still behind ──
    // The check says there is nothing to install, while packages the last
    // run could not update are still on their old version. Both cannot be
    // true of the same metadata: the check read a mirror that has not caught
    // up yet (2 December: one check saw sixteen updates, the next none, the
    // packages still old). Said in the band, with a check to try again.
    readonly property var behindAsk: {
        if (!resting || !widgetRoot || !widgetRoot.latestEdition)
            return [];
        return (widgetRoot.latestEdition.stories || []).filter(st => st.status === "error" && ((st.facts || {}).kind || "system") === "system" && (st.packages || []).length > 0 && st.to);
    }
    property var behind: []
    property bool _behindAgain: false
    onBehindAskChanged: probeBehind()
    onCheckingChanged: if (!checking)
        probeBehind()
    function probeBehind() {
        const ask = behindAsk;
        if (ask.length === 0) {
            behind = [];
            return;
        }
        if (behindProbe.running) {
            _behindAgain = true;
            return;
        }
        behindProbe.command = Backend.installedVersionsCommand([].concat.apply([], ask.map(st => st.packages)));
        behindProbe.running = true;
    }
    Process {
        id: behindProbe
        stdout: StdioCollector {
            onStreamFinished: {
                const have = {};
                for (const line of (text || "").split("\n")) {
                    const parts = line.split("\t");
                    if (parts.length === 2)
                        (have[parts[0].trim()] = have[parts[0].trim()] || []).push(parts[1].trim());
                }
                const noEpoch = v => (v || "").replace(/^\d+:/, "");
                // Behind: installed, and no installed build at the version
                // the run was to bring. One not installed at all is not
                // this story (it was removed since).
                dash.behind = dash.behindAsk.filter(st => st.packages.some(p => (have[p] || []).length > 0 && !have[p].some(v => Ui.compareVersions(noEpoch(v), noEpoch(st.to)) >= 0)));
            }
        }
        onRunningChanged: if (!running)
            Qt.callLater(dash._behindRetry)
    }
    function _behindRetry() {
        if (_behindAgain) {
            _behindAgain = false;
            probeBehind();
        }
    }
    function behindLine() {
        const names = behind.map(st => st.name);
        const named = names.length > 4 ? Tr.t("%1 and %2 more").arg(names.slice(0, 4).join(", ")).arg(names.length - 4) : names.join(", ");
        return (names.length === 1 ? Tr.t("Nothing to install, yet %1 from the last run is still on its old version.").arg(named) : Tr.t("Nothing to install, yet %1 from the last run are still on their old version.").arg(named)) + " " + Tr.t("The check may have read a mirror that has not caught up yet.");
    }

    function restLine() {
        if (checking)
            return Tr.t("Checking for updates…");
        if (SystemUpdateService.hasError)
            return Tr.t("Check failed");
        const parts = [];
        if (host && host.lastUpdateUnix > 0)
            parts.push(Tr.t("updated %1").arg(when(host.lastUpdateUnix)));
        const next = host ? host.formatIn(SystemUpdateService.nextCheckUnix) : "";
        if (next)
            parts.push(Tr.t("next check %1").arg(next));
        // What the overview's tiles said, only when there is something
        for (const r of host ? host.restStatusRows() : []) {
            if (r.label === Tr.t("Held") && Number(r.value) > 0)
                parts.push(Tr.t("%1 held").arg(r.value));
            if (r.label === "End-of-life" && Number(r.value) > 0)
                parts.push(Tr.t("%1 at end of life").arg(r.value));
            if (r.label === Tr.t("Automatic updates"))
                parts.push(Tr.t("automatically: %1").arg(r.value.toLowerCase()));
        }
        return parts.join(" · ");
    }

    // ── The band ─────────────────────────────────────────────────────────────
    // A moment as people say it: "today 10:11", "yesterday 21:47", a date
    function when(ts) {
        if (!ts)
            return "";
        const d = new Date(ts * 1000), now = new Date();
        const day = x => new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime();
        const time = d.toLocaleTimeString(Qt.locale(), Locale.ShortFormat);
        const diff = Math.round((day(now) - day(d)) / 86400000);
        if (diff === 0)
            return Tr.t("today %1").arg(time);
        if (diff === 1)
            return Tr.t("yesterday %1").arg(time);
        return d.toLocaleString(Qt.locale(), Locale.ShortFormat);
    }
    // While a run goes: how long it still takes, from how far it is, or
    // before that from how long runs take here; -1 when there is no telling
    readonly property real remaining: {
        if (!live || !engine)
            return -1;
        const frac = engine.overallFraction || 0;
        if (frac > 0.05)
            return Math.max(0, elapsed * (1 - frac) / frac);
        const est = widgetRoot && typeof widgetRoot.estimateRunSeconds === "function" ? widgetRoot.estimateRunSeconds(totalPackages) : -1;
        return est > 0 ? Math.max(0, est - elapsed) : -1;
    }
    // The estimate under the clock, in whole minutes and redone every few
    // seconds only: a figure that changes all the time is not believed.
    // -1 while there is no telling yet
    property int estMinutes: -1
    property real estSeconds: -1
    function _updateEstimate() {
        const r = remaining;
        estSeconds = r;
        estMinutes = r < 0 ? -1 : Math.max(0, Math.ceil((r - 10) / 60));
    }
    Timer {
        interval: 5000
        repeat: true
        triggeredOnStart: true
        running: dash.live
        onTriggered: dash._updateEstimate()
    }
    readonly property string estText: estMinutes < 0 ? Tr.t("estimating…") : (estMinutes > 1 ? Tr.t("about %1 min to go").arg(estMinutes) : (engine ? engine.overallFraction || 0 : 0) < 0.9 ? Tr.t("about 1 min to go") : estSeconds > 25 ? Tr.t("under a minute") : Tr.t("almost done"))
    // What a run will ask of the user afterwards, foreseen from the stories:
    // a restart for a kernel, logging in again for the desktop, the shell
    // restarting for the shell, a service restarting for a service
    function predictions() {
        const out = [];
        for (const st of stories) {
            const f = st.facts || ({});
            if (f.role === "kernel")
                out.push({ kind: "reboot", story: st.id, text: Tr.t("Restart to use the new kernel") });
            else if (/^system\/(dms|quickshell)$/.test(st.id))
                out.push({ kind: "shell", story: st.id, text: Tr.t("The shell restarts to use the new %1").arg(st.name) });
            else if (f.role === "desktop")
                out.push({ kind: "relogin", story: st.id, text: Tr.t("Log out and back in to use the new %1").arg(st.name) });
            for (const u of f.services || [])
                out.push({ kind: "service", story: st.id, unit: u, text: Tr.t("%1 uses the new version once it restarts").arg(u.replace(/\.service$/, "")) });
        }
        // The same order in every state: the weightiest first
        const order = { reboot: 0, relogin: 1, shell: 2, service: 3 };
        out.sort((a, b) => order[a.kind] - order[b.kind] || a.text.localeCompare(b.text));
        if (!out.some(x => x.kind === "reboot"))
            out.push({ kind: "calm", text: Tr.t("No restart of the computer needed") });
        return out;
    }
    // The apps the last run found on their old version, still running now
    // (looked up again: a restart or a reboot since settles them)
    readonly property var lastStale: {
        const ed = pending && widgetRoot ? widgetRoot.latestEdition : null;
        return ed && ed.after ? (ed.after.checks || []).filter(c => c.kind === "stale" && c.role !== "desktop" && (c.pids || []).length > 0).map(c => {
            const st = (ed.stories || []).find(x => x.id === c.story) || {};
            return {
                id: c.story,
                name: st.name || "",
                pids: c.pids,
                shell: /^system\/(dms|quickshell)$/.test(c.story || ""),
                desktopId: ((st.facts || {}).desktopIds || [])[0] || ""
            };
        }).filter(c => c.name !== "") : [];
    }
    // What the last run left to do that still waits, each with its action:
    // shown apart from what these updates will ask
    readonly property var carried: {
        const out = [];
        if (pending && widgetRoot && widgetRoot.rebootRecommended === true)
            out.push({ kind: "reboot", text: Tr.t("Restart the computer to finish the last run") });
        for (const c of aliveStale)
            out.push(Object.assign({ kind: "stale", text: Tr.t("%1 still runs its old version").arg(c.name) }, c));
        return out.filter(c => !dismissed["carried/" + c.kind + "/" + (c.id || "")]);
    }
    property var aliveStale: []
    onLastStaleChanged: probeStale()
    onPendingChanged: probeStale()
    function probeStale() {
        const pids = [].concat.apply([], lastStale.map(c => c.pids));
        if (!pending || pids.length === 0) {
            aliveStale = [];
            return;
        }
        staleProbe.command = ["ps", "-o", "pid=", "-p", pids.join(",")];
        staleProbe.running = true;
    }
    Process {
        id: staleProbe
        stdout: StdioCollector {
            onStreamFinished: {
                const alive = new Set(text.split(/\s+/).filter(x => x).map(Number));
                dash.aliveStale = dash.lastStale.filter(c => c.pids.some(p => alive.has(Number(p))));
            }
        }
    }
    readonly property bool checked: !live && edition !== null && edition.after !== null && edition.after !== undefined
    function tileSecurity() {
        // The advisories are still arriving: "none" is a denial the next
        // rebuild takes back
        if (pending && factsSettling)
            return { value: "…", label: Tr.t("security"), hint: Tr.t("Reading the updates…") };
        const sec = stories.filter(st => cvesOf(st) >= 0);
        const n = totalCves;
        const names = sec.map(st => st.name + (cvesOf(st) > 0 ? " (" + cvesOf(st) + ")" : "")).join(", ");
        if (sec.length === 0)
            return { value: Tr.t("none"), label: Tr.t("security"), hint: Tr.t("No security fixes in these updates.") };
        if (live)
            return { value: n > 0 ? closedCves + " / " + n : String(sec.length), label: n > 0 ? Tr.t("vulnerabilities closed") : Tr.t("security updates"), hint: names };
        if (pending)
            return { value: n > 0 ? String(n) : String(sec.length), label: n > 0 ? Tr.t("vulnerabilities to close") : Tr.t("security updates"), hint: names };
        return { value: n > 0 ? String(n) : String(sec.length), label: n > 0 ? Tr.t("vulnerabilities closed") : Tr.t("security updates"), hint: names };
    }
    function tileTouches() {
        const names = [], lines = [];
        for (const st of stories) {
            const f = st.facts || ({});
            if (f.role === "kernel") {
                names.push(Tr.t("kernel"));
                lines.push(Tr.t("The kernel"));
            } else if (f.role === "desktop") {
                names.push(st.name);
                lines.push(Tr.t("%1, part of your desktop").arg(st.name));
            }
            for (const u of f.services || []) {
                const unit = u.replace(/\.service$/, "");
                names.push(unit);
                lines.push(Tr.t("%1, running on this system").arg(unit));
            }
        }
        const used = stories.filter(st => ((st.facts || {}).uses || 0) > 0);
        for (const st of used)
            lines.push(Tr.t("%1, an app you use").arg(st.name));
        if (!names.length && used.length)
            names.push(used.length === 1 ? used[0].name : Tr.t("%1 apps you use").arg(used.length));
        const shown = names.slice(0, 2).join(", ") + (names.length > 2 ? " +" + (names.length - 2) : "");
        return { value: shown || "—", hint: lines.length ? lines.join("\n") : Tr.t("Nothing that runs here or that you use.") };
    }
    function tileAfter() {
        if (checked) {
            const reboot = afterChecks.find(c => c.kind === "reboot");
            const stale = afterChecks.filter(c => c.kind === "stale");
            const names = stale.map(c => (stories.find(s => s.id === c.story) || {}).name || "").filter(x => x);
            if (reboot && reboot.needed)
                return { value: Tr.t("restart"), label: Tr.t("after this run"), hint: Tr.t("Something the system runs on was updated.") };
            if (stale.length)
                return { value: Tr.t("%1 to restart").arg(stale.length), label: Tr.t("still on the old version"), hint: names.join(", ") };
            return { value: Tr.t("nothing"), label: Tr.t("left to do"), hint: Tr.t("No restart, no app on an old version.") };
        }
        let pr = predictions().filter(x => x.kind !== "calm");
        const hint = pr.length ? pr.map(x => x.text).join("\n") : Tr.t("Nothing asks for a restart or for logging in again.");
        let value = Tr.t("nothing");
        pr = pr.filter(x => x.kind !== "calm");
        if (pr.some(x => x.kind === "reboot"))
            value = Tr.t("restart");
        else if (pr.some(x => x.kind === "relogin"))
            value = Tr.t("log in again");
        else if (pr.some(x => x.kind === "shell"))
            value = Tr.t("shell restarts");
        else if (pr.some(x => x.kind === "service"))
            value = Tr.t("service restart");
        return { value: value, label: live || pending ? Tr.t("after the update") : Tr.t("after this run"), hint: hint };
    }
    function tileSize() {
        if (resting) {
            if (!edition)
                return { value: "–", label: Tr.t("last run"), hint: "" };
            const measured = totalBytes > 0 && elapsed > 0;
            return {
                value: measured ? bytes(totalBytes) : (edition.totals.packages === 1 ? Tr.t("1 package") : Tr.t("%1 packages").arg(edition.totals.packages)),
                label: measured ? Tr.t("last run, in %1").arg(fmtTime(elapsed)) : Tr.t("last run, %1").arg(when(edition.ts)),
                hint: measured ? Tr.t("Downloaded; the line is the speed over the run.") : ""
            };
        }
        if (pending) {
            // Half the sizes add up to a total that is not small but wrong
            if (factsSettling)
                return { value: "…", label: Tr.t("to download"), hint: Tr.t("Reading the updates…") };
            const parts = [];
            if (estimateSeconds > 0)
                parts.push("≈ " + engine.formatDuration(estimateSeconds));
            if (diskText())
                parts.push(diskText());
            const unsized = stories.filter(st => storyBytes(st) <= 0).length;
            const hint = [plan ? Tr.t("What the package manager will download for the system packages, after what is in its cache and what arrives as a delta.") : Tr.t("An upper bound: packages already in the download cache, and the parts a Flatpak shares with what is installed, are not downloaded again.")];
            if (unsized > 0)
                hint.push(unsized === 1 ? Tr.t("1 update has no known size beforehand and is not counted; Flatpak often only knows once it downloads.") : Tr.t("%1 updates have no known size beforehand and are not counted; Flatpak often only knows once it downloads.").arg(unsized));
            return { value: downloadText, label: parts.length ? parts.join(" · ") : Tr.t("to download"), hint: hint.join(" ") };
        }
        const now = rate.length ? rate[rate.length - 1] : 0;
        return {
            value: bytes(totalBytes),
            label: live ? mbps(now) + " MB/s · " + Tr.t("peak %1 MB/s").arg(mbps(peakRate)) : Tr.t("in %1").arg(fmtTime(elapsed)),
            hint: Tr.t("Downloaded; the line is the speed over the run.")
        };
    }
    // What follows, in a few words: from the checks after a run, foreseen
    // from the stories before and during one
    function followPhrase() {
        if (checked) {
            const reboot = afterChecks.find(c => c.kind === "reboot");
            const stale = afterChecks.filter(c => c.kind === "stale").map(c => (stories.find(x => x.id === c.story) || {}).name || "").filter(x => x);
            if (reboot && reboot.needed)
                return Tr.t("Restart the computer to finish.");
            if (stale.length)
                return Tr.t("Still on the old version: %1.").arg(stale.join(", "));
            return Tr.t("Nothing left to do.");
        }
        const pr = predictions();
        const name = kind => (stories.find(x => x.id === (pr.find(p => p.kind === kind) || {}).story) || {}).name || "";
        if (pr.some(x => x.kind === "reboot"))
            return Tr.t("Afterwards, restart the computer.");
        if (pr.some(x => x.kind === "relogin"))
            return Tr.t("Afterwards, log in again for %1.").arg(name("relogin"));
        if (pr.some(x => x.kind === "shell"))
            return Tr.t("Afterwards the shell restarts.");
        return Tr.t("Nothing to do afterwards.");
    }
    // The line beside the button: a conclusion in plain words, not the
    // figures again
    function bandLine() {
        if (checkShown)
            return Tr.t("Checking for updates…");
        if (live)
            return engine.phaseLabel.replace(/…$/, "") + " · " + Tr.t("%1 of %2").arg(Math.round(countShown)).arg(totalPackages);
        if (pending) {
            // "Nothing urgent" over advisories that have not arrived is a
            // claim the next rebuild overturns; the only honest line until
            // then is that it is still reading
            if (factsSettling)
                return Tr.t("Reading the updates…");
            // How urgent: the worst severity among what is ready
            const rank = { critical: 3, important: 2, high: 2, moderate: 1, medium: 1, low: 0 };
            let worst = -1;
            for (const st of stories) {
                const adv = (st.facts || {}).advisory;
                if (cvesOf(st) >= 0)
                    worst = Math.max(worst, adv && adv.severity in rank ? rank[adv.severity] : 0);
            }
            const judgement = worst >= 3 ? Tr.t("Worth installing soon: it fixes a critical vulnerability.") : (worst === 2 ? Tr.t("Worth installing soon: it fixes an important vulnerability.") : (worst >= 0 ? Tr.t("Security fixes, none urgent.") : Tr.t("Nothing urgent.")));
            const extra = planLine();
            return judgement + (extra ? " " + extra : "");
        }
        if (resting)
            return restLine();
        if (preparing)
            return widgetRoot.pendingEditionBusy ? Tr.t("Reading the updates…") : (pendingCount === 1 ? Tr.t("1 update is ready.") : Tr.t("%1 updates are ready.").arg(pendingCount));
        if (!edition)
            return "";
        const failedNames = stories.filter(st => storyState(st) === "error").map(st => st.name);
        return failedTotal > 0 ? Tr.t("Finished, but not everything was installed: %1.").arg(failedNames.join(", ")) : Tr.t("Finished without errors.");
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

    // Chart colours, all from the theme: the accent for downloading; for
    // installing the theme's tertiary when its hue is far enough from the
    // accent to tell apart (Material's secondary seldom is), else the
    // accent a step towards the background (a lighter one stood out white);
    // the rest in the quiet text colour.
    function _hueApart(a, b) {
        if (a.hslSaturation < 0.25 || b.hslSaturation < 0.25)
            return false;
        const d = Math.abs(a.hslHue - b.hslHue);
        return Math.min(d, 1 - d) >= 0.12;
    }
    readonly property var series: [String(Theme.primary), _hueApart(Theme.primary, Theme.tertiary) ? String(Theme.tertiary) : (_hueApart(Theme.primary, Theme.secondary) ? String(Theme.secondary) : String(Theme.withAlpha(Theme.surfaceText, 0.6))), String(Theme.withAlpha(Theme.surfaceVariantText, 0.5))]

    // An app still running its old program: closed (TERM to the processes
    // the check found) and opened again from its desktop entry
    function restartApp(pids, desktopId) {
        const ids = (pids || []).map(String).filter(x => /^\d+$/.test(x));
        const app = (desktopId || "").replace(/\.desktop$/, "");
        if (!ids.length || !/^[A-Za-z0-9._-]+$/.test(app))
            return;
        Quickshell.execDetached(["sh", "-c", "kill -TERM \"$@\" 2>/dev/null; for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 \"$@\" 2>/dev/null || break; sleep 0.3; done; exec gtk-launch \"$0\"", app].concat(ids));
    }

    // ── Totals ───────────────────────────────────────────────────────────────
    readonly property int totalPackages: live ? (engine.plannedCount || 0) : (edition ? edition.totals.packages : 0)
    // While a run goes: the packages whose state says installed, the same
    // states the tiles fill from. The engine's own count only takes a
    // system pass's packages in when the pass is verified at its end, which
    // left "0 of 90" beside a grid of ticks.
    // While a download phase goes: the packages that are in, installed or
    // not. The engine puts a downloaded package at 0.7 of its work.
    readonly property int downloadedPackages: {
        if (!live)
            return 0;
        const states = engine.itemStates || ({});
        let n = 0;
        for (const k in states) {
            const st = states[k];
            if (st && (st.status === "done" || st.status === "confirming" || (st.fraction || 0) >= 0.7))
                n++;
        }
        return n;
    }
    // The count the line beside the ring says while a run goes, counting
    // up to where it is rather than jumping; down (a new phase) it jumps
    readonly property int countNow: live ? (engine.phase.indexOf("download") !== -1 ? downloadedPackages : installedPackages) : 0
    property real countShown: countNow
    Behavior on countShown {
        enabled: dash.motion && dash.countNow > dash.countShown
        NumberAnimation {
            duration: 700
            easing.type: Easing.OutCubic
        }
    }
    readonly property int installedPackages: {
        if (live || settling) {
            const states = engine.itemStates || ({});
            let n = 0;
            for (const k in states)
                if (states[k] && (states[k].status === "done" || states[k].status === "confirming"))
                    n++;
            return Math.max(n, engine.completedCount || 0);
        }
        return edition ? edition.totals.packages - edition.totals.failed : 0;
    }
    // What failed: the engine's count until the run's edition says it
    readonly property int failedTotal: settling ? (engine.failedCount || 0) : (edition ? edition.totals.failed || 0 : 0)
    readonly property int totalCves: edition ? (edition.totals.cves || 0) : 0
    readonly property int closedCves: {
        let n = 0;
        for (const st of stories) {
            // Every story the total counts, the ones whose CVEs only their
            // notes name included: counted by the advisory alone, a run
            // whose fixes were all named in notes stayed at "0 of 242"
            // while the packages landed one after another
            const n_ = cvesOf(st);
            if (n_ > 0 && storyState(st) === "done")
                n += n_;
        }
        return n;
    }
    readonly property real totalBytes: {
        let sum = 0;
        for (const r of rate)
            sum += r * rateStep;
        return sum;
    }
    // What the run is to download: the resolver's estimate, or what the
    // stories add up to
    readonly property real plannedBytes: {
        const est = widgetRoot && widgetRoot.updateSizes ? (widgetRoot.updateSizes.totalBytes || 0) : 0;
        return est > 0 ? est : stories.reduce((n, st) => n + storyBytes(st), 0);
    }
    // A story's download: what the edition knew, or what the resolver has
    // said since, which can arrive after the edition was read
    function storyBytes(st) {
        // The resolver's figure first: what is really downloaded, the same
        // unit as the total at the top
        const ops = plan && plan.opBytes ? plan.opBytes : null;
        if (ops && (st.packages || []).some(p => ops[p] !== undefined))
            return (st.packages || []).reduce((n, p) => n + (ops[p] || 0), 0);
        if (st.bytes > 0)
            return st.bytes;
        const sizes = widgetRoot && widgetRoot.updateSizes ? (widgetRoot.updateSizes.rpmSizes || {}) : {};
        return (st.packages || []).reduce((n, p) => n + (sizes[p] || 0), 0);
    }
    // What the resolver will really do with the system packages, once it
    // has said: the download after cache and deltas, the room on disk,
    // dependencies, removals. The figure above, without it, is a bound.
    readonly property var plan: engine && engine.previewPlan ? engine.previewPlan : null
    // The resolver speaks for the system packages only: an AppImage or a
    // snap with a known size comes on top of its figure
    readonly property real otherBytes: stories.reduce((n, st) => n + ((st.facts || {}).kind !== "system" && (st.facts || {}).kind !== "" && (st.facts || {}).kind !== undefined ? storyBytes(st) : 0), 0)
    readonly property string downloadText: plan ? bytes(plan.downloadBytes + otherBytes) : (widgetRoot && widgetRoot.updateSizeText ? widgetRoot.updateSizeText : "–")
    readonly property real estimateSeconds: widgetRoot && typeof widgetRoot.estimateRunSeconds === "function" ? widgetRoot.estimateRunSeconds(plan ? plan.total : pendingCount) : -1
    // Room on disk, beside the download it comes with
    function diskText() {
        if (!plan || !plan.diskDeltaBytes)
            return "";
        return plan.diskDeltaBytes > 0 ? Tr.t("+%1 on disk").arg(bytes(plan.diskDeltaBytes)) : Tr.t("frees %1").arg(bytes(-plan.diskDeltaBytes));
    }
    // The plan's other news, for the status line
    function planLine() {
        if (!plan)
            return "";
        const parts = [];
        if (plan.extra > 0)
            parts.push(Tr.t("%1 pulled in as dependencies").arg(plan.extra));
        if (plan.removals > 0)
            parts.push(Tr.t("%1 will be removed: %2").arg(plan.removals).arg((plan.removedNames || []).slice(0, 3).join(", ")));
        return parts.join(" · ");
    }
    readonly property int doneStories: live ? stories.filter(st => storyState(st) === "done").length : 0
    readonly property real peakRate: rate.length ? Math.max.apply(null, rate) : 0
    readonly property int staleApps: afterChecks.filter(c => c.kind === "stale").length

    // ── Layout ───────────────────────────────────────────────────────────────
    // DFlickable rather than a bare Flickable: the shell's wheel and
    // touchpad momentum, and its scrollbar. A bare one has no handler of
    // its own, so a touchpad's pixel steps barely moved the page.
    DFlickable {
        id: flick
        anchors.fill: parent
        contentHeight: grid.implicitHeight + Theme.spacingL
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        Component.onCompleted: Ui.softenScrollbar(flick)

        GridLayout {
            id: grid
            width: flick.width
            columns: width > 900 ? 2 : 1
            columnSpacing: Theme.spacingS
            rowSpacing: Theme.spacingS
            readonly property bool wide: columns > 1
            // Two equal columns: each half panel asks for the same width
            readonly property real half: wide ? (width - columnSpacing) / 2 : width

            // ── Status ──
            // The band. One sentence says what is going on, one button does
            // the thing to do, and four figures mean the same in every
            // state: security, what it touches on this system, what follows,
            // and how big or how long.
            Panel {
                Layout.columnSpan: grid.wide ? 2 : 1
                Layout.preferredWidth: grid.width
                title: dash.live ? Tr.t("Update run · live") : (dash.reviewing ? Tr.t("Update run") : (dash.pending || dash.preparing ? Tr.t("Ready to install") : (dash.resting ? Tr.t("Status") : Tr.t("Last update run"))))
                note: dash.edition && !dash.live && !dash.pending && !dash.resting ? dash.when(dash.edition.ts) : ""

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingL

                    Item {
                        id: ringBox
                        Layout.preferredWidth: 112
                        Layout.preferredHeight: 112
                        // Above the figures beside it, for the tooltip
                        z: 2
                        // With updates waiting the ring offers two things:
                        // the left half starts them, the right half checks
                        // again; otherwise one
                        readonly property bool split: dash.ringAction === "update"
                        readonly property string half: !ringHover.hovered ? "" : (split ? (ringHover.point.position.x < width / 2 ? "update" : "check") : dash.ringAction)

                        // What the ring shows, whichever draws it. The shell's
                        // wavy ring when the shell has one (Dux Shell 2.1 and
                        // later); before that, the plugin's own simpler ring.
                        // The wavy one is loaded by file name, so a shell that
                        // lacks its type fails only that load, not this window,
                        // and the simple one takes its place.
                        Item {
                            id: ring
                            anchors.fill: parent
                            readonly property real fracTarget: Math.max(0, Math.min(1, dash.live ? (dash.engine.overallFraction || 0) : dash.checkShown ? (dash.host ? dash.host.checkFraction || 0 : 0) : (dash.pending ? 0 : 1)))
                            // Grows as the tiles fill: a spring that follows
                            // the figure, so steps and jumps in it come out as
                            // one steady growth. An animation restarted at
                            // every new figure started from standstill each
                            // time, which showed as small jolts. Going back (a
                            // new run, a check) it does at once
                            property real frac: fracTarget
                            property real fracVel: 0
                            onFracTargetChanged: {
                                if (!dash.motion || fracTarget < frac - 0.0005) {
                                    frac = fracTarget;
                                    fracVel = 0;
                                }
                            }
                            FrameAnimation {
                                running: dash.visible && dash.motion && (ring.fracTarget - ring.frac > 0.0002 || ring.fracVel > 0.0002)
                                onTriggered: {
                                    const dt = Math.min(0.05, frameTime);
                                    const w = 4.5;
                                    const gap = ring.fracTarget - ring.frac;
                                    let v = ring.fracVel + (w * w * gap - 2 * w * ring.fracVel) * dt;
                                    v = Math.max(0, v);
                                    let x = ring.frac + v * dt;
                                    if (x >= ring.fracTarget) {
                                        x = ring.fracTarget;
                                        v = 0;
                                    }
                                    ring.fracVel = v;
                                    ring.frac = x;
                                }
                            }
                            readonly property bool busy: dash.live || dash.checkShown
                            readonly property bool waving: busy && dash.motion
                            readonly property bool shown: dash.visible
                            // At rest the ring is quiet: the accent is for when
                            // there is something to do
                            readonly property color arc: dash.resting && !dash.checkShown ? Theme.withAlpha(Theme.surfaceVariantText, 0.45) : (!dash.live && !dash.resting && dash.edition && dash.failedTotal > 0 ? Ui.failColor : Theme.primary)
                            // Ready to go: the empty ring breathes in the accent,
                            // and fills when the pointer is on it
                            property real glow: 0
                            readonly property bool inviting: dash.ringAction === "update"
                            readonly property color invitingTrack: ringHover.hovered ? Theme.primary : Theme.withAlpha(Theme.primary, 0.3 + glow * 0.5)
                            function withAlpha(hex, a) {
                                return dash.withAlpha(hex, a);
                            }
                            SequentialAnimation on glow {
                                running: ring.inviting && !ringHover.hovered && dash.visible
                                loops: Animation.Infinite
                                NumberAnimation {
                                    from: 0
                                    to: 1
                                    duration: 1400
                                    easing.type: Easing.InOutSine
                                }
                                NumberAnimation {
                                    from: 1
                                    to: 0
                                    duration: 1400
                                    easing.type: Easing.InOutSine
                                }
                            }

                            Loader {
                                id: wavyRing
                                anchors.fill: parent
                                source: Qt.resolvedUrl("WavyRing.qml")
                                onLoaded: item.ring = ring
                            }
                            Loader {
                                anchors.fill: parent
                                active: wavyRing.status === Loader.Error
                                source: Qt.resolvedUrl("SimpleRing.qml")
                                onLoaded: item.ring = ring
                            }
                        }

                        // Hovered, the ring says what a press does
                        DIcon {
                            anchors.centerIn: parent
                            visible: ringHover.hovered && dash.ringAction !== "" && !ringBox.split
                            name: dash.ringAction === "update" ? "play_arrow" : "refresh"
                            size: 48
                            color: Theme.primary
                        }
                        // Split: the half under the pointer lit, a line between
                        Canvas {
                            id: halves
                            anchors.fill: parent
                            visible: ringHover.hovered && ringBox.split
                            readonly property string lit: ringBox.half
                            onLitChanged: requestPaint()
                            onVisibleChanged: requestPaint()
                            onPaint: {
                                const ctx = getContext("2d");
                                ctx.reset();
                                // Inside the ring and its gap
                                const r = width / 2 - Theme.spacingXS - Theme.spacingS, cx = width / 2, cy = height / 2;
                                ctx.fillStyle = dash.withAlpha(String(Theme.primary), 0.14);
                                ctx.beginPath();
                                if (lit === "update")
                                    ctx.arc(cx, cy, r, Math.PI / 2, Math.PI * 1.5);
                                else
                                    ctx.arc(cx, cy, r, -Math.PI / 2, Math.PI / 2);
                                ctx.closePath();
                                ctx.fill();
                                ctx.strokeStyle = dash.withAlpha(String(Theme.surfaceText), 0.18);
                                ctx.lineWidth = 1;
                                ctx.beginPath();
                                ctx.moveTo(cx, cy - r + 8);
                                ctx.lineTo(cx, cy + r - 8);
                                ctx.stroke();
                            }
                        }
                        DIcon {
                            visible: halves.visible
                            x: ringBox.width * 0.3 - size / 2 + 2
                            anchors.verticalCenter: parent.verticalCenter
                            name: "play_arrow"
                            size: 34
                            color: ringBox.half === "update" ? Theme.primary : Theme.surfaceVariantText
                        }
                        DIcon {
                            visible: halves.visible
                            x: ringBox.width * 0.7 - size / 2 - 2
                            anchors.verticalCenter: parent.verticalCenter
                            name: "refresh"
                            size: 28
                            color: ringBox.half === "check" ? Theme.primary : Theme.surfaceVariantText
                        }
                        HoverHandler {
                            id: ringHover
                            enabled: dash.ringAction !== ""
                            cursorShape: Qt.PointingHandCursor
                        }
                        TapHandler {
                            enabled: dash.ringAction !== ""
                            onTapped: eventPoint => {
                                const what = ringBox.split ? (eventPoint.position.x < ringBox.width / 2 ? "update" : "check") : dash.ringAction;
                                if (what === "update")
                                    dash.engine.start({});
                                else if (what === "check")
                                    SystemUpdateService.checkForUpdates();
                            }
                        }
                        // Beside the ring, inside the card: below it, the next
                        // card is drawn over it
                        Tip {
                            visible: ringHover.hovered && dash.ringAction !== ""
                            anchors.left: parent.right
                            anchors.leftMargin: 6
                            anchors.verticalCenter: parent.verticalCenter
                            z: 5
                            text: ringBox.half === "update" ? Tr.t("Update All") : Tr.t("Check for updates")
                        }

                        // While it runs: the time it has taken, as a clock;
                        // how far along it is on hover
                        HoverHandler {
                            id: ringTime
                            enabled: dash.live
                        }
                        Tip {
                            visible: ringTime.hovered && dash.live
                            anchors.left: parent.right
                            anchors.leftMargin: 6
                            anchors.verticalCenter: parent.verticalCenter
                            z: 5
                            text: Tr.t("%1% done").arg(Math.round((dash.engine.overallFraction || 0) * 100))
                        }

                        DIcon {
                            anchors.centerIn: parent
                            anchors.verticalCenterOffset: -8
                            visible: dash.resting && !dash.checkShown && !(ringHover.hovered && dash.ringAction !== "")
                            name: "check"
                            size: 34
                            color: Theme.surfaceVariantText
                        }

                        Column {
                            anchors.centerIn: parent
                            visible: !(ringHover.hovered && dash.ringAction !== "")
                            StyledText {
                                anchors.horizontalCenter: parent.horizontalCenter
                                visible: !(dash.resting && !dash.checkShown)
                                text: dash.checkShown ? dash.fmtTime(dash.host ? dash.host.checkElapsedSecs : 0) : dash.pending || dash.preparing ? String(dash.pendingCount) : (dash.live ? dash.fmtTime(Math.floor(dash.elapsed)) : String(dash.installedPackages))
                                font.pixelSize: 24
                                font.family: Theme.monoFontFamily || "monospace"
                                font.weight: Font.DemiBold
                                color: Theme.surfaceText
                            }
                            StyledText {
                                anchors.horizontalCenter: parent.horizontalCenter
                                topPadding: dash.resting && !dash.checkShown ? 34 : 0
                                text: dash.live ? dash.estText : dash.checkShown ? Math.round((dash.host ? dash.host.checkFraction || 0 : 0) * 100) + "%" : dash.pending || dash.preparing ? (dash.pendingCount === 1 ? Tr.t("update") : Tr.t("updates")) : dash.resting ? Tr.t("up to date") : (dash.edition && dash.failedTotal > 0 ? Tr.t("with failures") : Tr.t("updated"))
                                font.pixelSize: Theme.fontSizeSmall - 1
                                color: Theme.surfaceVariantText
                            }
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingS

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spacingS

                            StyledText {
                                Layout.fillWidth: true
                                // Something leaving is worth noticing before it goes
                                color: dash.pending && dash.plan && dash.plan.removals > 0 ? Theme.warning : Theme.surfaceText
                                text: dash.bandLine()
                                font.pixelSize: Theme.fontSizeMedium
                                font.weight: Font.Medium
                                wrapMode: Text.WordWrap
                                maximumLineCount: 2
                                elide: Text.ElideRight
                            }

                            // Only when looking back: the way to now
                            DButton {
                                visible: dash.reviewing && !dash.live
                                buttonHeight: 32
                                horizontalPadding: Theme.spacingM
                                iconName: "arrow_back"
                                iconSize: 16
                                text: Tr.t("Back to now")
                                backgroundColor: Ui.buttonFill("tonal", false)
                                textColor: Ui.buttonInk("tonal")
                                onClicked: dash.backToNow()
                            }
                        }

                        // Nothing to install, but the last run's failures
                        // still on their old version: a lagging mirror
                        RowLayout {
                            Layout.fillWidth: true
                            visible: dash.resting && !dash.checking && dash.behind.length > 0
                            spacing: Theme.spacingS
                            DIcon {
                                name: "sync_problem"
                                size: 18
                                color: Theme.warning
                            }
                            StyledText {
                                Layout.fillWidth: true
                                text: dash.behind.length > 0 ? dash.behindLine() : ""
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.surfaceText
                                wrapMode: Text.WordWrap
                            }
                            DButton {
                                buttonHeight: 32
                                horizontalPadding: Theme.spacingM
                                iconName: "refresh"
                                iconSize: 16
                                text: Tr.t("Check again")
                                backgroundColor: Ui.buttonFill("tonal", false)
                                textColor: Ui.buttonInk("tonal")
                                onClicked: SystemUpdateService.checkForUpdates()
                            }
                        }

                        GridLayout {
                            Layout.fillWidth: true
                            // Its tiles would tell of the last run
                            visible: !dash.preparing
                            columns: grid.wide ? 4 : 2
                            columnSpacing: Theme.spacingS
                            rowSpacing: Theme.spacingS

                            Kpi {
                                value: dash.tileSecurity().value
                                label: dash.tileSecurity().label
                                fill: dash.live && dash.totalCves > 0 ? dash.closedCves / dash.totalCves : -1
                                hint: dash.tileSecurity().hint
                            }
                            Kpi {
                                value: dash.tileTouches().value
                                label: dash.resting || (!dash.live && !dash.pending) ? Tr.t("touched by the last run") : Tr.t("touches this system")
                                hint: dash.tileTouches().hint
                            }
                            Kpi {
                                value: dash.tileAfter().value
                                label: dash.tileAfter().label
                                hint: dash.tileAfter().hint
                            }
                            Kpi {
                                value: dash.tileSize().value
                                label: dash.tileSize().label
                                hint: dash.tileSize().hint
                                fill: dash.live && dash.plannedBytes > 0 ? dash.totalBytes / dash.plannedBytes : -1
                                spark: dash.pending ? [] : dash.rate
                            }
                        }

                        // The phases, as long as each took; a name where there
                        // is room for it, on hover where there is not
                        Row {
                            id: phaseBar
                            visible: !dash.pending && !dash.resting && segments.length > 0
                            Layout.fillWidth: true
                            Layout.preferredHeight: 20
                            spacing: 3
                            readonly property var segments: {
                                const log = dash.phaseLog.filter(p => p[0] !== "idle");
                                const out = [];
                                for (let i = 0; i < log.length; i++) {
                                    const a = log[i][1], b = i + 1 < log.length ? log[i + 1][1] : (dash.live ? null : dash.elapsed);
                                    const label = dash.phaseName(log[i][0]);
                                    if (out.length && out[out.length - 1].label === label)
                                        out[out.length - 1].b = b;
                                    else if (label)
                                        out.push({
                                            label: label,
                                            a: a,
                                            b: b,
                                            current: dash.live && i === log.length - 1
                                        });
                                }
                                // Every phase keeps room for its name (see widths),
                                // so a short one stays: left out by its share of
                                // the run, it vanished once the run had gone on long
                                // enough. Only a blink under a second is noise.
                                return out.filter(x => x.current || ((x.b !== null ? x.b : dash.elapsed) - x.a) >= 1);
                            }

                            // Each phase's words, the time with them: the current
                            // one counts along, the others say how long they took
                            function segText(x) {
                                const end = x.b !== null ? x.b : dash.elapsed;
                                return x.label + " · " + dash.fmtTime(end - x.a);
                            }
                            FontMetrics {
                                id: segFont
                                font.pixelSize: Theme.fontSizeSmall - 2
                            }
                            // The widths: first what each phase needs to say its
                            // name and time (a new phase has it at once, it does
                            // not grow out of a sliver), then the rest of the bar
                            // by how long each took. When the words do not all
                            // fit, the names alone; when those do not, the
                            // current phase keeps its name and the others share
                            // what is left.
                            readonly property var widths: {
                                const segs = segments;
                                const n = segs.length;
                                if (n === 0)
                                    return [];
                                const avail = Math.max(0, width - spacing * (n - 1));
                                const pad = 14;
                                const total = Math.max(1, dash.elapsed);
                                const share = segs.map(x => Math.max(0, ((x.b !== null ? x.b : dash.elapsed) - x.a) / total));
                                const full = segs.map(x => Math.ceil(segFont.advanceWidth(segText(x))) + pad);
                                const bare = segs.map(x => Math.ceil(segFont.advanceWidth(x.label)) + pad);
                                const sum = a => a.reduce((t, v) => t + v, 0);
                                let need = sum(full) <= avail ? full : (sum(bare) <= avail ? bare : segs.map((x, i) => x.current ? bare[i] : 10));
                                if (sum(need) > avail)
                                    need = segs.map(() => avail / n);
                                // What is left over, by duration
                                const extra = Math.max(0, avail - sum(need));
                                const shares = sum(share) || 1;
                                return need.map((w, i) => w + extra * share[i] / shares);
                            }

                            Repeater {
                                model: phaseBar.segments
                                delegate: Rectangle {
                                    id: seg
                                    required property var modelData
                                    required property int index
                                    readonly property string text: phaseBar.segText(modelData)
                                    width: phaseBar.widths[index] || 10
                                    height: 20
                                    radius: 4
                                    color: modelData.current ? Theme.withAlpha(Theme.primary, 0.35) : Theme.withAlpha(Theme.surfaceText, 0.08)
                                    StyledText {
                                        id: segText
                                        anchors.fill: parent
                                        anchors.leftMargin: 6
                                        anchors.rightMargin: 4
                                        verticalAlignment: Text.AlignVCenter
                                        // Name and time; the name alone where only
                                        // that fits; on hover where nothing does
                                        readonly property bool fitsAll: segFont.advanceWidth(seg.text) <= width
                                        visible: fitsAll || segFont.advanceWidth(seg.modelData.label) <= width
                                        text: fitsAll ? seg.text : seg.modelData.label
                                        font.pixelSize: Theme.fontSizeSmall - 2
                                        font.features: { "tnum": 1 }
                                        color: seg.modelData.current ? Theme.surfaceText : Theme.surfaceVariantText
                                    }
                                    HoverHandler {
                                        id: segHover
                                        enabled: !segText.fitsAll
                                    }
                                    Tip {
                                        visible: segHover.hovered
                                        y: -height - 4
                                        z: 5
                                        text: seg.text
                                    }
                                }
                            }
                        }

                        // What is still being fetched or worked out, said in
                        // the band rather than in a corner of a card
                        WorkStrip {
                            Layout.fillWidth: true
                            work: dash.work
                        }
                    }
                }
            }

            // ── The updates ──
            // Every update of the run as a small tile, in the order that
            // matters: what it is, where it goes, and what it is about as
            // symbols. While the run goes each tile fills as its packages
            // download and install. Hovered, a tile shows its story; pressed,
            // all of it.
            Panel {
                id: tilesPanel
                Layout.columnSpan: grid.wide ? 2 : 1
                Layout.preferredWidth: grid.width
                title: Tr.t("Updates")
                note: {
                    const n = dash.stories.length;
                    const head = n === 1 ? Tr.t("1 project") : Tr.t("%1 projects").arg(n);
                    if (dash.live) {
                        const done = dash.stories.filter(st => dash.storyState(st) === "done").length;
                        return head + " · " + Tr.t("%1 done").arg(done);
                    }
                    if (dash.pending && dash.totalBytes > 0)
                        return head + " · " + (dash.plan ? dash.downloadText : dash.bytes(dash.totalBytes));
                    return head;
                }
                visible: dash.edition !== null && dash.stories.length > 0
                tools: Component {
                    Row {
                        spacing: Theme.spacingS
                        StyledText {
                            text: Tr.t("Sort:")
                            font.pixelSize: Theme.fontSizeSmall - 2
                            color: Theme.surfaceVariantText
                        }
                        Repeater {
                            model: [["relevance", Tr.t("relevance")], ["security", Tr.t("security")], ["size", Tr.t("size")], ["name", Tr.t("name")]]
                            delegate: StyledText {
                                required property var modelData
                                readonly property bool on: dash.feedOrder === modelData[0]
                                text: modelData[1]
                                font.pixelSize: Theme.fontSizeSmall - 2
                                font.weight: on ? Font.DemiBold : Font.Normal
                                font.underline: sortHover.hovered && !on
                                color: on ? Theme.primary : Theme.surfaceVariantText
                                HoverHandler {
                                    id: sortHover
                                    cursorShape: Qt.PointingHandCursor
                                }
                                Tip {
                                    visible: sortHover.hovered && parent.modelData[0] === "relevance"
                                    maxWidth: 340
                                    y: parent.height + 4
                                    x: -width + parent.width
                                    z: 10
                                    text: Tr.t("First what touches this system: security fixes, services that run here, the kernel. Then your favourites, your desktop, the apps you use, and the size of the step.")
                                }
                                TapHandler {
                                    onTapped: dash.feedOrder = parent.modelData[0]
                                }
                            }
                        }
                    }
                }

                StyledText {
                    Layout.fillWidth: true
                    text: dash.deck()
                    font.pixelSize: Theme.fontSizeMedium
                    color: Theme.surfaceText
                    wrapMode: Text.WordWrap
                }

                Flow {
                    id: tileFlow
                    Layout.fillWidth: true
                    spacing: Theme.spacingS
                    // As many columns as fit at the smallest width, the room
                    // shared out so every row ends at the edge
                    readonly property int cols: Math.max(1, Math.floor((width + spacing) / (176 + spacing)))
                    readonly property real tileW: Math.floor((width - spacing * (cols - 1)) / cols)
                    Repeater {
                        model: dash.feedIds
                        delegate: UpdateTile {
                            required property string modelData
                            width: tileFlow.tileW
                            st: dash.storyById(modelData)
                        }
                    }
                }

                // What the symbols mean: only the ones on screen
                Flow {
                    Layout.fillWidth: true
                    spacing: Theme.spacingM
                    visible: dash.markLegend.length > 0
                    Repeater {
                        model: dash.markLegend
                        delegate: Row {
                            required property var modelData
                            spacing: 4
                            DIcon {
                                anchors.verticalCenter: parent.verticalCenter
                                name: modelData.icon
                                size: 14
                                filled: true
                                color: modelData.color
                            }
                            StyledText {
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData.label
                                font.pixelSize: Theme.fontSizeSmall - 2
                                color: Theme.surfaceVariantText
                            }
                        }
                    }
                }

                LinkText {
                    visible: !dash.live && !dash.pending && dash.host !== null
                    text: Tr.t("All runs, in the log") + " →"
                    onActivated: dash.host.openTab(4)
                }
            }

            // ── The kernel ──
            // Rare and consequential: its own card when a run has one,
            // with what changes and where to read more
            Panel {
                id: kernelPanel
                Layout.columnSpan: grid.wide ? 2 : 1
                Layout.preferredWidth: grid.width
                readonly property var st: dash.kernelStory
                readonly property string to: st ? dash.displayVersion(st.to) : ""
                readonly property string from: st ? dash.displayVersion(st.from) : ""
                readonly property var toParts: to.split(".")
                readonly property string series: toParts.length >= 2 ? toParts[0] + "." + toParts[1] : to
                readonly property bool newSeries: from !== "" && from.split(".").slice(0, 2).join(".") !== series
                readonly property string running: dash.host && dash.host.dashboard ? dash.displayVersion(dash.host.dashboard.kernel || "") : ""
                readonly property var reboot: dash.afterChecks.find(c => c.kind === "reboot") || null
                title: Tr.t("Kernel")
                note: st ? (from ? from + " → " + to : to) : ""
                visible: st !== null

                StyledText {
                    Layout.fillWidth: true
                    text: "Linux " + kernelPanel.to
                    font.pixelSize: Theme.fontSizeLarge
                    font.weight: Font.DemiBold
                    color: Theme.surfaceText
                }
                StyledText {
                    Layout.fillWidth: true
                    wrapMode: Text.WordWrap
                    font.pixelSize: Theme.fontSizeMedium
                    color: Theme.surfaceVariantText
                    text: {
                        const out = [];
                        out.push(kernelPanel.newSeries ? Tr.t("A new kernel series, %1: new drivers and features, besides the fixes.").arg(kernelPanel.series) : Tr.t("A maintenance release in the %1 series: fixes, no new features.").arg(kernelPanel.series));
                        if (kernelPanel.st && dash.cvesOf(kernelPanel.st) > 0)
                            out.push(Tr.t("It fixes %1 known vulnerabilities, rated %2.").arg(dash.cvesOf(kernelPanel.st)).arg(dash.severityLabel(kernelPanel.st.facts.advisory.severity || "")));
                        if (kernelPanel.reboot)
                            out.push(kernelPanel.reboot.needed ? Tr.t("Restart to start using it.") : Tr.t("It is in use."));
                        else if (kernelPanel.running)
                            out.push(Tr.t("This system runs %1 now; the new kernel is used after a restart.").arg(kernelPanel.running));
                        return out.join(" ");
                    }
                }
                Repeater {
                    model: kernelPanel.st ? (kernelPanel.st.notes || []).slice(0, 4) : []
                    delegate: StyledText {
                        required property string modelData
                        Layout.fillWidth: true
                        text: "› " + modelData
                        font.pixelSize: Theme.fontSizeSmall
                        font.family: Theme.monoFontFamily || "monospace"
                        color: Theme.surfaceText
                        wrapMode: Text.WordWrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                    }
                }
                RowLayout {
                    spacing: Theme.spacingL
                    LinkText {
                        visible: kernelPanel.toParts.length >= 2
                        text: Tr.t("Changelog on kernel.org") + " ↗"
                        onActivated: Qt.openUrlExternally("https://cdn.kernel.org/pub/linux/kernel/v" + kernelPanel.toParts[0] + ".x/ChangeLog-" + kernelPanel.to)
                    }
                    LinkText {
                        visible: kernelPanel.newSeries
                        text: Tr.t("What is new in Linux %1").arg(kernelPanel.series) + " ↗"
                        onActivated: Qt.openUrlExternally("https://kernelnewbies.org/Linux_" + kernelPanel.series.replace(".", "."))
                    }
                }
            }

            // ── Firmware ──
            // Rarer still, and easy to miss: every device with new firmware
            Panel {
                id: fwPanel
                Layout.columnSpan: grid.wide ? 2 : 1
                Layout.preferredWidth: grid.width
                // What waits, from fwupd, before a run and at rest; the
                // run's own firmware stories while it goes and after it, so
                // the card says what happened too
                readonly property var waiting: dash.host && dash.host.firmware ? (dash.host.firmware.updates || []) : []
                readonly property var ran: dash.stories.filter(st => (st.facts || {}).kind === "firmware").map(st => ({
                            name: st.name,
                            current: st.from || "",
                            next: st.to || "",
                            summary: st.error || "",
                            homepage: st.homepage || "",
                            story: st
                        }))
                readonly property bool fromRun: dash.live || dash.settling || dash.reviewing || (!dash.pending && waiting.length === 0)
                readonly property var updates: fromRun ? ran : waiting
                title: Tr.t("Firmware")
                note: updates.length === 1 ? Tr.t("1 device") : Tr.t("%1 devices").arg(updates.length)
                visible: updates.length > 0

                Repeater {
                    model: fwPanel.updates
                    delegate: Rectangle {
                        id: fwRow
                        required property var modelData
                        readonly property bool urgent: ["critical", "high"].indexOf((modelData.urgency || "").toLowerCase()) >= 0
                        Layout.fillWidth: true
                        implicitHeight: fwCol.implicitHeight + Theme.spacingM * 2
                        radius: Theme.cornerRadius / 2
                        color: Theme.withAlpha(Theme.surfaceText, 0.03)
                        HoverHandler {
                            id: fwHover
                        }
                        RowLayout {
                            id: fwCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Theme.spacingM
                            spacing: Theme.spacingM
                            Rectangle {
                                Layout.preferredWidth: 36
                                Layout.preferredHeight: 36
                                Layout.alignment: Qt.AlignTop
                                radius: 9
                                color: Theme.withAlpha(fwRow.urgent ? Ui.failColor : Theme.primary, 0.16)
                                DIcon {
                                    anchors.centerIn: parent
                                    name: "memory"
                                    size: 20
                                    color: fwRow.urgent ? Ui.failColor : Theme.primary
                                }
                            }
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 3
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacingS
                                    StyledText {
                                        text: fwRow.modelData.name
                                        font.pixelSize: Theme.fontSizeMedium
                                        font.weight: Font.DemiBold
                                        color: Theme.surfaceText
                                    }
                                    StyledText {
                                        Layout.fillWidth: true
                                        text: (fwRow.modelData.current ? fwRow.modelData.current + " → " : "") + fwRow.modelData.next
                                        font.pixelSize: Theme.fontSizeSmall - 1
                                        font.family: Theme.monoFontFamily || "monospace"
                                        color: Theme.surfaceVariantText
                                        elide: Text.ElideRight
                                    }
                                    // From the run: installed or failed
                                    StateBadge {
                                        readonly property string st_: fwRow.modelData.story ? dash.storyState(fwRow.modelData.story) : ""
                                        visible: st_ === "done" || st_ === "error" || (dash.live && st_ === "active")
                                        state_: st_
                                    }
                                    DActionButton {
                                        visible: fwHover.hovered && (fwRow.modelData.homepage || "") !== ""
                                        buttonSize: 24
                                        iconName: "open_in_new"
                                        iconSize: 16
                                        iconColor: Theme.surfaceVariantText
                                        tooltipText: Tr.t("Website")
                                        onClicked: Qt.openUrlExternally(fwRow.modelData.homepage)
                                    }
                                }
                                StyledText {
                                    Layout.fillWidth: true
                                    visible: text !== ""
                                    text: [fwRow.urgent ? Tr.t("urgent") : "", fwRow.modelData.summary || ""].filter(x => x).join(" · ")
                                    font.pixelSize: Theme.fontSizeSmall
                                    font.weight: Font.Medium
                                    color: fwRow.urgent ? Ui.failColor : Theme.primary
                                    wrapMode: Text.WordWrap
                                }
                                StyledText {
                                    Layout.fillWidth: true
                                    visible: text !== ""
                                    text: (fwRow.modelData.notesHtml || "").replace(/<[^>]+>/g, " ").replace(/\s+/g, " ").trim()
                                    font.pixelSize: Theme.fontSizeSmall
                                    color: Theme.surfaceVariantText
                                    wrapMode: Text.WordWrap
                                    maximumLineCount: 4
                                    elide: Text.ElideRight
                                }
                                StyledText {
                                    Layout.fillWidth: true
                                    visible: (fwRow.modelData.blocker || "") !== ""
                                    text: fwRow.modelData.blocker || ""
                                    font.pixelSize: Theme.fontSizeSmall
                                    color: Theme.warning
                                    wrapMode: Text.WordWrap
                                }
                            }
                        }
                    }
                }
                LinkText {
                    text: Tr.t("Firmware") + " →"
                    onActivated: dash.host.openTab(3)
                }
            }

            // ── The left column: the system at rest ──
            // "After this run" joins it when this side is the shorter one,
            // and takes it over outside rest (see afterLeft)
            ColumnLayout {
                id: leftColumn
                Layout.preferredWidth: grid.half
                Layout.fillHeight: true
                Layout.alignment: Qt.AlignTop
                spacing: Theme.spacingS
                // From the same facts as the panels in it, never from their
                // visibility, which follows this one's
                visible: dash.pairPending || (dash.resting && dash.host !== null)

                // ── System (at rest) ──
                Panel {
                    id: systemPanel
                    Layout.fillWidth: true
                    Layout.fillHeight: !dash.afterLeft
                    title: Tr.t("System")
                    visible: dash.resting && dash.host !== null
                    Repeater {
                        model: dash.resting && dash.host ? dash.host.restSystemRows() : []
                        delegate: FactRow {
                            required property var modelData
                            label: modelData.label
                            value: modelData.value
                        }
                    }
                    // What is installed, in one line: the Installed tab has it all
                    LinkText {
                        Layout.topMargin: 4
                        text: dash.host ? dash.host.restInstalledRows().filter(r => r.count > 0).map(r => r.count + " " + r.label).join(" · ") + " →" : ""
                        onActivated: dash.host.openTab(1)
                    }
                }
            }

            // ── What it means: security, and what follows ──
            ColumnLayout {
                id: sideColumn
                // Before a run without advisories the left side has nothing:
                // "After this run" then takes the width
                Layout.columnSpan: grid.wide && !leftColumn.visible ? 2 : 1
                Layout.preferredWidth: grid.wide && !leftColumn.visible ? grid.width : grid.half
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.alignment: Qt.AlignTop
                spacing: Theme.spacingS
                // From the same facts as the cards in it: a child's
                // visibility follows its parent's, so asking theirs would
                // keep a column hidden once it had been
                visible: dash.edition !== null

                // ── Security ──
                Panel {
                    id: secPanel
                    Layout.fillWidth: true
                    // Alone in its column: down to where the other ends
                    Layout.fillHeight: dash.afterLeft
                    title: Tr.t("Security")
                    // Only when there is something to say: "none" is in the band
                    visible: advised.length > 0
                    readonly property var advised: dash.stories.filter(st => dash.cvesOf(st) >= 0)
                    note: advised.length === 1 ? Tr.t("1 advisory") : Tr.t("%1 advisories").arg(advised.length)

                    StyledText {
                        visible: secPanel.advised.length === 0
                        Layout.fillWidth: true
                        text: Tr.t("No security advisories in this run.")
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceVariantText
                        wrapMode: Text.WordWrap
                    }

                    // Five at a time, the rest a scroll away: a long list of
                    // advisories does not stretch the page
                    DFlickable {
                        id: secFlick
                        Layout.fillWidth: true
                        readonly property real rowH: secRepeater.count > 0 && secRepeater.itemAt(0) ? secRepeater.itemAt(0).implicitHeight : 60
                        readonly property real baseH: secRepeater.count > 5 ? Math.round(5.4 * (rowH + Theme.spacingS)) : secList.implicitHeight
                        // With "After this run" on the left: as tall as that
                        // column, scrolling only past it
                        readonly property real roomH: dash.afterLeft ? (dash.leftCardH >= 0 ? dash.leftCardH + Theme.spacingS : 0) + afterPanel.implicitHeight - 56 : 0
                        Layout.preferredHeight: Math.min(secList.implicitHeight, Math.max(baseH, roomH))
                        contentHeight: secList.implicitHeight
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        interactive: contentHeight > height
                        WheelHandler {
                            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                            onWheel: event => dash.wheelWithin(secFlick, [dash.page], event, secPanel)
                            onActiveChanged: if (!active) dash.wheelEnd()
                        }
                        Component.onCompleted: {
                            Ui.softenScrollbar(secFlick);
                            Ui.ownWheel(secFlick);
                        }
                        Column {
                            id: secList
                            width: secFlick.width - (secFlick.interactive ? 10 : 0)
                            spacing: Theme.spacingS
                            Repeater {
                                id: secRepeater
                                model: secPanel.advised
                                delegate: Rectangle {
                                    id: advRow
                                    required property var modelData
                                    readonly property var adv: modelData.facts.advisory || ({})
                                    // CVEs the notes name, for a story without an advisory
                                    readonly property int cves: dash.cvesOf(modelData)
                                    readonly property bool fixed: dash.storyState(modelData) === "done"
                                    width: secList.width
                                    implicitHeight: advCol.implicitHeight + Theme.spacingS * 2
                                    radius: Theme.cornerRadius / 2
                                    // Critical and important stand out from the row itself
                                    color: !fixed && dash.severityRank(adv.severity) >= 3 ? Theme.withAlpha(dash.severityColor(adv.severity), 0.1) : Theme.withAlpha(Theme.surfaceText, 0.04)

                                    RowLayout {
                                        id: advCol
                                        anchors.fill: parent
                                        anchors.margins: Theme.spacingS
                                        spacing: Theme.spacingS

                                        Rectangle {
                                            Layout.preferredWidth: 24
                                            Layout.preferredHeight: 24
                                            radius: 7
                                            color: advRow.fixed ? Theme.success : dash.severityColor(advRow.adv.severity)
                                            DIcon {
                                                anchors.centerIn: parent
                                                name: advRow.fixed ? "check" : dash.severityIcon(advRow.adv.severity)
                                                size: 16
                                                color: Ui.onColor(parent.color)
                                            }
                                        }
                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 0
                                            StyledText {
                                                Layout.fillWidth: true
                                                text: advRow.modelData.name + " " + dash.shortVer(advRow.modelData.to)
                                                font.pixelSize: Theme.fontSizeSmall
                                                font.weight: Font.Medium
                                                color: Theme.surfaceText
                                                elide: Text.ElideRight
                                            }
                                            StyledText {
                                                Layout.fillWidth: true
                                                text: (advRow.cves > 0 ? (advRow.cves === 1 ? Tr.t("1 CVE") : Tr.t("%1 CVEs").arg(advRow.cves)) : Tr.t("no CVE number")) + " · " + (advRow.adv.severity ? dash.severityLabel(advRow.adv.severity) : Tr.t("named in the notes"))
                                                font.pixelSize: Theme.fontSizeSmall - 1
                                                color: Theme.surfaceVariantText
                                                elide: Text.ElideRight
                                            }
                                        }
                                        StyledText {
                                            text: advRow.fixed ? Tr.t("fixed") : (dash.live || dash.pending ? Tr.t("open") : Tr.t("not installed"))
                                            font.pixelSize: Theme.fontSizeSmall - 1
                                            font.weight: Font.Medium
                                            color: advRow.fixed ? Theme.success : dash.severityInk(advRow.adv.severity)
                                        }
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: dash.select(advRow.modelData.id)
                                    }
                                }
                            }
                        }
                    }
                }

                // ── After the run ──
                Panel {
                    id: afterPanel
                    // Where the columns come out closest in height
                    parent: dash.afterLeft ? leftColumn : sideColumn
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    // Before and during a run, what it will ask of you, foreseen
                    // from what it updates; after it, what this system says
                    title: Tr.t("After this run")
                    // A replay is never checked: it did not happen here
                    // Foreseen before it is checked; a replay is never checked,
                    // as it did not happen here
                    note: dash.checked && !dash.edition.replay ? Tr.t("checked on this system") : (dash.edition && dash.edition.replay && !dash.live && !dash.pending ? Tr.t("foreseen; a replay is not checked") : (dash.live || dash.pending ? (dash.carried.length > 0 ? "" : Tr.t("foreseen")) : Tr.t("checking…")))
                    visible: dash.edition !== null

                    // What is still open can run to a dozen entries; past the height
                    // below it scrolls, the way the security card does, instead of
                    // stretching the page and the column beside it
                    DFlickable {
                        id: afterView
                        Layout.fillWidth: true
                        Layout.preferredHeight: Math.min(afterCol.implicitHeight, 320)
                        contentHeight: afterCol.implicitHeight
                        clip: true
                        interactive: contentHeight > height
                        WheelHandler {
                            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                            onWheel: event => dash.wheelWithin(afterView, [dash.page], event, afterPanel)
                            onActiveChanged: if (!active) dash.wheelEnd()
                        }
                        Component.onCompleted: {
                            Ui.softenScrollbar(afterView);
                            Ui.ownWheel(afterView);
                        }
                        ColumnLayout {
                            id: afterCol
                            width: afterView.width
                            spacing: Theme.spacingS

                            // Still open from the last run: checked now, so above
                            // what is only foreseen
                            StyledText {
                                visible: dash.carried.length > 0
                                text: Tr.t("Still open from the last run")
                                font.pixelSize: Theme.fontSizeSmall - 1
                                font.weight: Font.DemiBold
                                color: Theme.surfaceVariantText
                            }
                            Repeater {
                                model: dash.carried
                                delegate: Rectangle {
                                    id: carry
                                    required property var modelData
                                    Layout.fillWidth: true
                                    implicitHeight: carryRow.implicitHeight + Theme.spacingS * 2
                                    radius: Theme.cornerRadius / 2
                                    color: Theme.withAlpha(Theme.warning, 0.08)
                                    RowLayout {
                                        id: carryRow
                                        anchors.fill: parent
                                        anchors.margins: Theme.spacingS
                                        spacing: Theme.spacingS
                                        Rectangle {
                                            Layout.preferredWidth: 24
                                            Layout.preferredHeight: 24
                                            Layout.alignment: Qt.AlignTop
                                            radius: 7
                                            color: Theme.withAlpha(Theme.warning, 0.18)
                                            DIcon {
                                                anchors.centerIn: parent
                                                name: carry.modelData.kind === "reboot" ? "restart_alt" : "history"
                                                size: 15
                                                color: Theme.warning
                                            }
                                        }
                                        StyledText {
                                            Layout.fillWidth: true
                                            text: carry.modelData.text
                                            font.pixelSize: Theme.fontSizeSmall
                                            color: Theme.surfaceText
                                            wrapMode: Text.WordWrap
                                        }
                                        DButton {
                                            visible: carry.modelData.kind === "reboot"
                                            buttonHeight: 26
                                            horizontalPadding: Theme.spacingM
                                            text: dash.widgetRoot && dash.widgetRoot.confirmReboot ? Tr.t("Press again to restart") : Tr.t("Restart")
                                            backgroundColor: Ui.buttonFill("filled", false)
                                            textColor: Ui.buttonInk("filled")
                                            onClicked: dash.widgetRoot.requestReboot()
                                        }
                                        // Closed and opened again; asked twice, since
                                        // unsaved work in it would be lost
                                        DButton {
                                            id: carryRestart
                                            property bool armed: false
                                            visible: carry.modelData.kind === "stale" && (carry.modelData.shell || carry.modelData.desktopId !== "")
                                            buttonHeight: 26
                                            horizontalPadding: Theme.spacingM
                                            text: carry.modelData.shell ? Tr.t("Restart the shell") : (armed ? Tr.t("Press again: unsaved work is lost") : Tr.t("Restart %1").arg(carry.modelData.name))
                                            backgroundColor: Ui.buttonFill("filled", false)
                                            textColor: Ui.buttonInk("filled")
                                            onClicked: {
                                                if (carry.modelData.shell) {
                                                    Quickshell.execDetached(["dms", "restart"]);
                                                    return;
                                                }
                                                if (!armed) {
                                                    armed = true;
                                                    carryDisarm.restart();
                                                    return;
                                                }
                                                armed = false;
                                                dash.restartApp(carry.modelData.pids || [], carry.modelData.desktopId);
                                                // Looked up again once it has had time to go
                                                carryProbe.restart();
                                            }
                                            Timer {
                                                id: carryDisarm
                                                interval: 4000
                                                onTriggered: carryRestart.armed = false
                                            }
                                            Timer {
                                                id: carryProbe
                                                interval: 4000
                                                onTriggered: dash.probeStale()
                                            }
                                        }
                                        DButton {
                                            visible: carry.modelData.kind === "stale"
                                            buttonHeight: 26
                                            horizontalPadding: Theme.spacingM
                                            text: Tr.t("Later")
                                            backgroundColor: Ui.buttonFill("tonal", false)
                                            textColor: Ui.buttonInk("tonal")
                                            onClicked: {
                                                const d = Object.assign({}, dash.dismissed);
                                                d["carried/" + carry.modelData.kind + "/" + (carry.modelData.id || "")] = true;
                                                dash.dismissed = d;
                                            }
                                        }
                                    }
                                }
                            }
                            StyledText {
                                visible: dash.carried.length > 0 && !dash.checked
                                Layout.topMargin: Theme.spacingS
                                text: Tr.t("Foreseen for these updates")
                                font.pixelSize: Theme.fontSizeSmall - 1
                                font.weight: Font.DemiBold
                                color: Theme.surfaceVariantText
                            }

                            Repeater {
                                model: dash.checked ? [] : dash.predictions()
                                delegate: Rectangle {
                                    required property var modelData
                                    Layout.fillWidth: true
                                    implicitHeight: predRow.implicitHeight + Theme.spacingS * 2
                                    radius: Theme.cornerRadius / 2
                                    color: Theme.withAlpha(Theme.surfaceText, 0.04)
                                    RowLayout {
                                        id: predRow
                                        anchors.fill: parent
                                        anchors.margins: Theme.spacingS
                                        spacing: Theme.spacingS
                                        Rectangle {
                                            Layout.preferredWidth: 24
                                            Layout.preferredHeight: 24
                                            radius: 7
                                            color: Theme.withAlpha(Theme.tertiary, 0.18)
                                            DIcon {
                                                anchors.centerIn: parent
                                                name: parent.parent.parent.modelData.kind === "calm" ? "check" : (parent.parent.parent.modelData.kind === "reboot" ? "restart_alt" : (parent.parent.parent.modelData.kind === "relogin" ? "logout" : "autorenew"))
                                                size: 15
                                                color: parent.parent.parent.modelData.kind === "calm" ? Theme.success : Theme.tertiary
                                            }
                                        }
                                        StyledText {
                                            Layout.fillWidth: true
                                            text: parent.parent.modelData.text
                                            font.pixelSize: Theme.fontSizeSmall
                                            color: Theme.surfaceText
                                            wrapMode: Text.WordWrap
                                        }
                                    }
                                }
                            }
                            StyledText {
                                visible: false
                                Layout.fillWidth: true
                                text: Tr.t("Nothing in these updates asks for a restart or for logging in again.")
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.surfaceVariantText
                                wrapMode: Text.WordWrap
                            }

                            Repeater {
                                // What asks for something first; "no restart needed" last,
                                // and only said when nothing else does
                                model: {
                                    const open = dash.afterChecks.filter(c => !dash.dismissed[c.kind + "/" + (c.story || c.unit || "")]);
                                    const calm = c => (c.kind === "reboot" && !c.needed) || (c.kind === "service" && c.restarted);
                                    // What asks something of you, then what is fine, then
                                    // the tidy-up tips
                                    const tip = c => c.kind === "unused";
                                    return open.filter(c => !calm(c) && !tip(c)).concat(open.filter(calm), open.filter(tip));
                                }
                                delegate: Rectangle {
                                    id: act
                                    required property var modelData
                                    readonly property var story: dash.stories.find(s => s.id === modelData.story) || null
                                    readonly property string name: story ? story.name : ""
                                    readonly property bool good: (modelData.kind === "reboot" && !modelData.needed) || (modelData.kind === "service" && modelData.restarted)
                                    readonly property bool warn: !good && modelData.kind !== "unused"
                                    Layout.fillWidth: true
                                    implicitHeight: actRow.implicitHeight + Theme.spacingS * 2
                                    radius: Theme.cornerRadius / 2
                                    color: Theme.withAlpha(Theme.surfaceText, 0.04)

                                    RowLayout {
                                        id: actRow
                                        anchors.fill: parent
                                        anchors.margins: Theme.spacingS
                                        spacing: Theme.spacingS

                                        Rectangle {
                                            Layout.preferredWidth: 24
                                            Layout.preferredHeight: 24
                                            Layout.alignment: Qt.AlignTop
                                            radius: 7
                                            color: act.good ? Theme.success : (act.warn ? Theme.warning : Theme.withAlpha(Theme.surfaceText, 0.25))
                                            DIcon {
                                                anchors.centerIn: parent
                                                name: act.good ? "check" : (act.modelData.kind === "unused" ? "help" : "restart_alt")
                                                size: 15
                                                color: Ui.onColor(parent.color)
                                            }
                                        }

                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 1
                                            StyledText {
                                                Layout.fillWidth: true
                                                text: {
                                                    const c = act.modelData;
                                                    switch (c.kind) {
                                                    case "reboot":
                                                        return c.needed ? Tr.t("A restart is needed") : Tr.t("No restart of the computer needed");
                                                    case "service":
                                                        return c.restarted ? Tr.t("%1 already runs the new version").arg(c.unit.replace(/\.service$/, "")) : Tr.t("%1 still runs the old version").arg(c.unit.replace(/\.service$/, ""));
                                                    case "stale":
                                                        return Tr.t("%1 still runs the previous version").arg(act.name);
                                                    case "unused":
                                                        return Tr.t("%1 is never opened from the launcher").arg(act.name);
                                                    }
                                                    return "";
                                                }
                                                font.pixelSize: Theme.fontSizeSmall
                                                font.weight: Font.Medium
                                                color: Theme.surfaceText
                                                wrapMode: Text.WordWrap
                                            }
                                            StyledText {
                                                Layout.fillWidth: true
                                                text: {
                                                    const c = act.modelData;
                                                    switch (c.kind) {
                                                    case "reboot":
                                                        return c.needed ? Tr.t("Something the system runs on was updated.") : Tr.t("No kernel, core library or system service asks for it.");
                                                    case "service":
                                                        return c.restarted ? Tr.t("Restarted by itself at %1.").arg(new Date(c.at * 1000).toLocaleTimeString(Qt.locale(), Locale.ShortFormat)) : Tr.t("It picks up the new version when it restarts, or at the next boot.");
                                                    case "stale":
                                                        if (c.role === "desktop")
                                                            return Tr.t("The new version starts when you log out and back in.");
                                                        return Tr.t("Open since %1. Restart it to use the new version.").arg(dash.when(c.since));
                                                    case "unused":
                                                        // A tip, not a consequence: what keeping it costs
                                                        return c.cves > 0 ? Tr.t("Updated anyway, with %1 security fixes. Remove it if you do not need it.").arg(c.cves) : (c.bytes > 1e6 ? Tr.t("Updated anyway: %1. Remove it if you do not need it.").arg(dash.bytes(c.bytes)) : Tr.t("Updated anyway. Remove it if you do not need it."));
                                                    }
                                                    return "";
                                                }
                                                font.pixelSize: Theme.fontSizeSmall - 1
                                                color: Theme.surfaceVariantText
                                                wrapMode: Text.WordWrap
                                            }
                                        }

                                        DButton {
                                            Layout.alignment: Qt.AlignTop
                                            visible: act.modelData.kind === "reboot" && act.modelData.needed && dash.widgetRoot !== null
                                            buttonHeight: 26
                                            horizontalPadding: Theme.spacingM
                                            text: dash.widgetRoot && dash.widgetRoot.confirmReboot ? Tr.t("Press again to restart") : Tr.t("Restart")
                                            backgroundColor: Ui.buttonFill("filled", false)
                                            textColor: Ui.buttonInk("filled")
                                            onClicked: dash.widgetRoot.requestReboot()
                                        }
                                        DButton {
                                            Layout.alignment: Qt.AlignTop
                                            visible: act.modelData.kind === "unused" && act.story !== null && dash.showInstalled !== null
                                            buttonHeight: 26
                                            horizontalPadding: Theme.spacingM
                                            text: Tr.t("Show")
                                            backgroundColor: Ui.buttonFill("tonal", false)
                                            textColor: Ui.buttonInk("tonal")
                                            onClicked: dash.showInstalled(act.story.source)
                                        }
                                        // The thing to do: restart the shell, or the app
                                        // (closed and opened again; asked twice, since
                                        // unsaved work in it would be lost)
                                        DButton {
                                            id: restartApp
                                            Layout.alignment: Qt.AlignTop
                                            property bool armed: false
                                            readonly property bool shell: act.story !== null && /^system\/(dms|quickshell)$/.test(act.story.id)
                                            readonly property string desktopId: act.story && ((act.story.facts || {}).desktopIds || []).length ? act.story.facts.desktopIds[0] : ""
                                            visible: act.modelData.kind === "stale" && act.modelData.role !== "desktop" && (shell || desktopId !== "")
                                            buttonHeight: 26
                                            horizontalPadding: Theme.spacingM
                                            text: shell ? Tr.t("Restart the shell") : (armed ? Tr.t("Press again: unsaved work is lost") : Tr.t("Restart %1").arg(act.name))
                                            backgroundColor: Ui.buttonFill("filled", false)
                                            textColor: Ui.buttonInk("filled")
                                            onClicked: {
                                                if (shell) {
                                                    Quickshell.execDetached(["dms", "restart"]);
                                                    return;
                                                }
                                                if (!armed) {
                                                    armed = true;
                                                    return;
                                                }
                                                armed = false;
                                                dash.restartApp(act.modelData.pids || [], desktopId);
                                                const d = Object.assign({}, dash.dismissed);
                                                d[act.modelData.kind + "/" + (act.modelData.story || "")] = true;
                                                dash.dismissed = d;
                                            }
                                        }
                                        DButton {
                                            Layout.alignment: Qt.AlignTop
                                            visible: act.modelData.kind === "stale" || act.modelData.kind === "unused"
                                            buttonHeight: 26
                                            horizontalPadding: Theme.spacingM
                                            text: Tr.t("Later")
                                            backgroundColor: Ui.buttonFill("tonal", false)
                                            textColor: Ui.buttonInk("tonal")
                                            onClicked: {
                                                const d = Object.assign({}, dash.dismissed);
                                                d[act.modelData.kind + "/" + (act.modelData.story || act.modelData.unit || "")] = true;
                                                dash.dismissed = d;
                                            }
                                        }
                                    }
                                }
                            }

                            StyledText {
                                visible: dash.checked && dash.edition.replay === true
                                Layout.fillWidth: true
                                text: Tr.t("A replay plays a recorded run; what is left to do is about this machine, so it is not checked.")
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.surfaceVariantText
                                wrapMode: Text.WordWrap
                            }

                            StyledText {
                                visible: dash.edition !== null && dash.edition.after !== null && dash.afterChecks.length === 0
                                Layout.fillWidth: true
                                text: Tr.t("Nothing left to do.")
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.surfaceVariantText
                            }
                        }
                    }
                }


            }

            // ── Reclaimable space (at rest) ──
            // The overview's card itself, from the window
            Loader {
                Layout.columnSpan: grid.wide ? 2 : 1
                Layout.fillWidth: true
                active: dash.resting && dash.host !== null
                sourceComponent: dash.host ? dash.host.cleanupCard : null
                visible: active && item !== null && item.wanted
                onLoaded: item.color = Ui.cardSurface
            }

            // ── Support links (at rest) ──
            // As at the foot of the list overview: only when nothing else
            // needs doing. Stacked where three across do not fit.
            SupportChips {
                Layout.columnSpan: grid.wide ? 2 : 1
                Layout.alignment: Qt.AlignHCenter
                Layout.topMargin: Theme.spacingXS
                visible: dash.resting
                columns: grid.width < 520 ? 1 : chipCount
                Component.onCompleted: if (dash.host && dash.host.githubUrl) repoUrl = dash.host.githubUrl
            }
        }
    }

    // ── A tile's story, on hover ──
    // The story card as "In short" told it, beside the tile, until the
    // pointer moves on. It takes no input, so the tiles under it still do.
    Connections {
        target: flick
        function onContentYChanged() {
            dash.hoverId = "";
        }
    }
    Item {
        id: hoverCard
        readonly property var st: dash.hoverId !== "" && dash.detailId === "" ? dash.storyById(dash.hoverId) : null
        readonly property var r: dash.hoverRect || Qt.rect(0, 0, 0, 0)
        z: 60
        enabled: false
        width: Math.min(400, dash.width - Theme.spacingL * 2)
        height: hoverBody.implicitHeight
        x: Math.max(Theme.spacingS, Math.min(dash.width - width - Theme.spacingS, r.x + r.width / 2 - width / 2))
        readonly property bool below: r.y + r.height + 6 + height < dash.height - Theme.spacingS
        y: below ? r.y + r.height + 6 : Math.max(Theme.spacingS, r.y - height - 6)
        opacity: st !== null ? 1 : 0
        visible: opacity > 0
        Behavior on opacity {
            NumberAnimation {
                duration: 140
            }
        }
        // Kept while it fades out, so it does not go blank first
        property var shown: null
        onStChanged: if (st) shown = st
        Rectangle {
            id: hoverBody
            width: parent.width
            implicitHeight: hoverCol.implicitHeight
            radius: Theme.cornerRadius / 2
            color: Theme.surfaceContainerHigh
            border.width: 1
            border.color: Theme.withAlpha(Theme.outline, 0.3)
            ColumnLayout {
                id: hoverCol
                width: parent.width
                spacing: 0
                StoryCard {
                    Layout.fillWidth: true
                    st: hoverCard.shown
                    color: "transparent"
                }
                // While a run goes: how far it is. Always: that there is more
                RowLayout {
                    visible: hoverCard.shown !== null
                    Layout.fillWidth: true
                    Layout.leftMargin: Theme.spacingM
                    Layout.rightMargin: Theme.spacingM
                    Layout.bottomMargin: Theme.spacingM
                    spacing: Theme.spacingS
                    StateBadge {
                        visible: dash.live
                        state_: hoverCard.shown ? dash.storyState(hoverCard.shown) : ""
                    }
                    StyledText {
                        visible: dash.live
                        text: hoverCard.shown ? Math.round(dash.storyFill(hoverCard.shown) * 100) + "%" : ""
                        font.pixelSize: Theme.fontSizeSmall - 1
                        color: Theme.surfaceVariantText
                    }
                    StyledText {
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignRight
                        text: Tr.t("Click for all of it")
                        font.pixelSize: Theme.fontSizeSmall - 2
                        color: Theme.surfaceVariantText
                    }
                }
            }
        }
    }

    // ── A tile's story, in full ──
    Item {
        id: detail
        anchors.fill: parent
        z: 100
        readonly property var st: dash.detailStory
        // Kept while it fades out
        property var shown: null
        onStChanged: if (st) shown = st
        readonly property bool showing: st !== null
        visible: scrim.opacity > 0
        onShowingChanged: if (showing) sheet.forceActiveFocus()
        readonly property var s: shown || ({})
        readonly property var notes: s.notes || []
        readonly property string notesLink: s.notesUrl || ""
        readonly property string site: s.homepage || ""
        readonly property real size: shown ? dash.storyBytes(shown) : 0
        readonly property var spans: shown && !dash.pending ? dash.storySpans(shown) : ({})

        Rectangle {
            id: scrim
            anchors.fill: parent
            color: Qt.rgba(0, 0, 0, 0.45)
            opacity: detail.showing ? 1 : 0
            Behavior on opacity {
                NumberAnimation {
                    duration: Theme.shortDuration
                }
            }
            MouseArea {
                anchors.fill: parent
                onClicked: dash.detailId = ""
                onWheel: wheel => wheel.accepted = true
            }
        }

        Rectangle {
            id: sheet
            anchors.centerIn: parent
            width: Math.min(parent.width - Theme.spacingXL * 2, 640)
            height: Math.min(parent.height - Theme.spacingXL * 2, sheetCol.implicitHeight + Theme.spacingL * 2)
            radius: Theme.cornerRadius
            color: Ui.chipSurface
            scale: detail.showing ? 1 : 0.95
            opacity: detail.showing ? 1 : 0
            Behavior on scale {
                NumberAnimation {
                    duration: Theme.mediumDuration
                    easing.type: Easing.OutCubic
                }
            }
            Behavior on opacity {
                NumberAnimation {
                    duration: Theme.shortDuration
                }
            }
            Keys.onEscapePressed: dash.detailId = ""
            MouseArea {
                anchors.fill: parent
                onWheel: wheel => wheel.accepted = true
            }

            DFlickable {
                id: sheetFlick
                anchors.fill: parent
                anchors.margins: Theme.spacingL
                contentHeight: sheetCol.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                Component.onCompleted: Ui.softenScrollbar(sheetFlick)

                ColumnLayout {
                    id: sheetCol
                    width: sheetFlick.width
                    spacing: Theme.spacingM

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingM
                        Item {
                            Layout.preferredWidth: 44
                            Layout.preferredHeight: 44
                            Layout.alignment: Qt.AlignTop
                            Image {
                                id: detailImage
                                anchors.fill: parent
                                source: dash.iconFor(detail.shown)
                                sourceSize: Qt.size(88, 88)
                                smooth: true
                                visible: status === Image.Ready
                                layer.enabled: Ui.tintAppIcons && dash.tintable(detail.shown)
                                layer.effect: TintedIconEffect {}
                            }
                            Rectangle {
                                anchors.fill: parent
                                visible: !detailImage.visible
                                radius: 10
                                color: Theme.withAlpha(Theme.primary, 0.16)
                                DIcon {
                                    anchors.centerIn: parent
                                    name: dash.symbolFor(detail.shown)
                                    size: 24
                                    color: Theme.primary
                                }
                            }
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2
                            StyledText {
                                Layout.fillWidth: true
                                text: detail.shown ? dash.headline(detail.shown) : ""
                                font.pixelSize: Theme.fontSizeLarge
                                font.weight: Font.DemiBold
                                color: Theme.surfaceText
                                wrapMode: Text.WordWrap
                            }
                            StyledText {
                                Layout.fillWidth: true
                                text: (detail.s.from ? detail.s.from + " → " : "") + (detail.s.to || "")
                                font.pixelSize: Theme.fontSizeSmall - 1
                                font.family: Theme.monoFontFamily || "monospace"
                                color: Theme.surfaceVariantText
                                wrapMode: Text.WrapAnywhere
                            }
                        }
                        DActionButton {
                            Layout.alignment: Qt.AlignTop
                            buttonSize: 28
                            iconName: "star"
                            iconFilled: detail.s.fav === true
                            iconSize: 18
                            iconColor: detail.s.fav === true ? Theme.primary : Theme.surfaceVariantText
                            tooltipText: detail.s.fav === true ? Tr.t("Remove from favorites") : Tr.t("Mark as favorite")
                            onClicked: dash.toggleFavorite(detail.s.id)
                        }
                        DActionButton {
                            Layout.alignment: Qt.AlignTop
                            buttonSize: 28
                            iconName: "close"
                            iconSize: 18
                            iconColor: Theme.surfaceVariantText
                            tooltipText: Tr.t("Close")
                            onClicked: dash.detailId = ""
                        }
                    }

                    Chips {
                        Layout.fillWidth: true
                        st: detail.shown
                    }

                    StyledText {
                        Layout.fillWidth: true
                        visible: text !== ""
                        text: detail.shown ? dash.story(detail.shown) : ""
                        font.pixelSize: Theme.fontSizeMedium
                        color: Theme.surfaceText
                        wrapMode: Text.WordWrap
                    }
                    StyledText {
                        Layout.fillWidth: true
                        visible: detail.s.status === "error" && (detail.s.error || "") !== ""
                        text: detail.s.error || ""
                        font.pixelSize: Theme.fontSizeSmall
                        color: Ui.failColor
                        wrapMode: Text.WordWrap
                    }

                    // While a run goes: where it is
                    RowLayout {
                        visible: dash.live && detail.shown !== null
                        Layout.fillWidth: true
                        spacing: Theme.spacingS
                        StateBadge {
                            state_: detail.shown ? dash.storyState(detail.shown) : ""
                        }
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 6
                            radius: 3
                            color: Theme.withAlpha(Theme.surfaceText, 0.08)
                            Rectangle {
                                width: parent.width * (detail.shown ? dash.storyFill(detail.shown) : 0)
                                height: parent.height
                                radius: 3
                                color: Theme.primary
                            }
                        }
                    }

                    // The facts in a few rows
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2
                        FactRow {
                            visible: detail.size > 0
                            label: Tr.t("Size")
                            value: dash.bytes(detail.size)
                        }
                        FactRow {
                            visible: (detail.s.packages || []).length > 1
                            label: Tr.t("Packages")
                            value: (detail.s.packages || []).join(", ")
                        }
                        FactRow {
                            visible: !!detail.spans.dl
                            label: Tr.t("download")
                            value: detail.spans.dl ? dash.fmtTime(detail.spans.dl[0]) + " – " + (detail.spans.dl[1] !== null && detail.spans.dl[1] !== undefined ? dash.fmtTime(detail.spans.dl[1]) : "…") : ""
                        }
                        FactRow {
                            visible: !!detail.spans.inst
                            label: Tr.t("install")
                            value: detail.spans.inst ? dash.fmtTime(detail.spans.inst[0]) + " – " + (detail.spans.inst[1] !== null && detail.spans.inst[1] !== undefined ? dash.fmtTime(detail.spans.inst[1]) : "…") : ""
                        }
                    }

                    StyledText {
                        visible: detail.notes.length > 0 || dash.notesWaitText(detail.shown) !== ""
                        text: (detail.s.notesFrom === "commits" ? Tr.t("The commits") : Tr.t("Release notes")).toUpperCase()
                        font.pixelSize: Theme.fontSizeSmall - 2
                        font.weight: Font.DemiBold
                        font.letterSpacing: 1.4
                        color: Theme.surfaceVariantText
                    }
                    BusyText {
                        visible: detail.notes.length === 0 && text !== ""
                        text: dash.notesWaitText(detail.shown)
                        pixelSize: Theme.fontSizeSmall - 1
                        color: dash.notesWait(detail.shown) === "fetching" ? Theme.primary : Theme.surfaceVariantText
                    }
                    NotesList {
                        Layout.fillWidth: true
                        chainTo: [sheetFlick]
                        lines: detail.notes
                        links: detail.s.noteLinks || []
                        repo: dash.repoOf(detail.shown)
                        maxHeight: 100000
                    }

                    RowLayout {
                        spacing: Theme.spacingL
                        LinkText {
                            visible: detail.notesLink !== ""
                            text: (detail.s.notesFrom === "commits" ? Tr.t("The commits") : Tr.t("Release notes")) + " ↗"
                            onActivated: Qt.openUrlExternally(detail.notesLink)
                        }
                        LinkText {
                            visible: detail.site !== "" && detail.site !== detail.notesLink
                            text: Tr.t("Website") + " ↗"
                            onActivated: Qt.openUrlExternally(detail.site)
                        }
                        LinkText {
                            visible: typeof dash.showInstalled === "function" && (detail.s.id || "").indexOf("system/") === 0 && !dash.pending
                            text: Tr.t("In Installed") + " →"
                            onActivated: {
                                const name = detail.s.name;
                                dash.detailId = "";
                                dash.showInstalled(name);
                            }
                        }
                    }
                }
            }
        }
    }

    function select(id) {
        selected = id;
        hoverId = "";
        detailId = id;
    }

    function phaseName(p) {
        if (p.indexOf("download") !== -1)
            return Tr.t("download");
        if (p === "dnf-install" || p.indexOf("install") !== -1)
            return Tr.t("install");
        switch (p) {
        case "dnf-transaction":
            return Tr.t("transaction check");
        case "dnf-finishing":
            return Tr.t("finishing");
        case "starting":
            return Tr.t("authorise");
        case "verifying":
            return Tr.t("verify");
        case "flatpak":
            return "Flatpak";
        case "snap":
            return "Snap";
        case "firmware":
            return Tr.t("firmware");
        case "appimage":
            return "AppImage";
        case "brew":
            return "Homebrew";
        case "plugins":
            return Tr.t("plugins");
        case "aur":
            return "AUR";
        case "dms":
            return "Dux Shell";
        case "done":
        case "failed":
        case "cancelled":
            return "";
        }
        return p;
    }

    // ── Small parts ──────────────────────────────────────────────────────────
    // Notes as their authors wrote them, one per line; past maxHeight the
    // block scrolls rather than pushing the page down
    component NotesList: DFlickable {
        id: nl
        // The scrollers above this block, nearest first
        property var chainTo: [dash.page]
        WheelHandler {
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            onWheel: event => dash.wheelWithin(nl, nl.chainTo, event)
            onActiveChanged: if (!active) dash.wheelEnd()
        }
        property var lines: []
        property int maxHeight: 200
        property bool small: false
        // "owner/name", for "#123" in a line
        property string repo: ""
        // Parallel to lines: where each leads when the line itself does not
        // say (a commit)
        property var links: []
        visible: lines.length > 0
        // Lines that arrive later (the notes, fetched) fade in
        onVisibleChanged: if (visible && dash.motion) nlFade.restart()
        NumberAnimation {
            id: nlFade
            target: nl
            property: "opacity"
            from: 0
            to: 1
            duration: 320
            easing.type: Easing.OutCubic
        }
        implicitHeight: Math.min(maxHeight, nlCol.implicitHeight)
        contentHeight: nlCol.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        Component.onCompleted: {
            Ui.softenScrollbar(nl);
            Ui.ownWheel(nl);
        }
        Column {
            id: nlCol
            width: nl.width - (nl.interactive ? 10 : 0)
            spacing: 2
            Repeater {
                model: nl.lines
                // A line that points somewhere lights up under the pointer
                // and opens it in the browser
                delegate: Rectangle {
                    id: noteLine
                    required property string modelData
                    required property int index
                    readonly property string link: dash.linkOf(modelData, nl.repo) || (nl.links[index] || "")
                    width: nlCol.width
                    height: noteText.implicitHeight + 2
                    radius: 4
                    color: noteHover.hovered && link !== "" ? Theme.withAlpha(Theme.primary, 0.12) : "transparent"
                    StyledText {
                        id: noteText
                        x: 2
                        y: 1
                        // Room for the arrow kept whether it shows or not, so
                        // the line does not rewrap under the pointer
                        width: parent.width - 4 - (noteLine.link !== "" ? 18 : 0)
                        text: "› " + noteLine.modelData
                        // Quoted, so set apart: monospace, a size down and in
                        // the quiet colour, under the sentences of our own
                        font.pixelSize: Theme.fontSizeSmall - (nl.small ? 2 : 1)
                        font.family: Theme.monoFontFamily || "monospace"
                        color: noteHover.hovered && noteLine.link !== "" ? Theme.primary : Theme.surfaceVariantText
                        wrapMode: Text.WordWrap
                    }
                    DIcon {
                        visible: noteHover.hovered && noteLine.link !== ""
                        anchors.right: parent.right
                        anchors.rightMargin: 2
                        anchors.top: parent.top
                        anchors.topMargin: 2
                        name: "open_in_new"
                        size: 14
                        color: Theme.primary
                    }
                    HoverHandler {
                        id: noteHover
                        enabled: noteLine.link !== ""
                        cursorShape: Qt.PointingHandCursor
                    }
                    TapHandler {
                        enabled: noteLine.link !== ""
                        onTapped: Qt.openUrlExternally(noteLine.link)
                    }
                }
            }
        }
    }

    // A story told: what it is about (chips), what it is (name, from →
    // to), what it means here (one sentence), and what its authors wrote,
    // the routine commits left out
    component StoryCard: Rectangle {
        id: sc
        property var st: null
        property bool big: false
        implicitHeight: scCol.implicitHeight + Theme.spacingM * 2
        property real rise: 0
        transform: Translate {
            y: sc.rise
        }
        property bool settled: false
        clip: scGrow.running
        Behavior on implicitHeight {
            enabled: sc.settled && dash.motion
            NumberAnimation {
                id: scGrow
                duration: 260
                easing.type: Easing.OutCubic
            }
        }
        Reveal {
            id: scIn
            target: sc
        }
        Timer {
            interval: 500
            running: true
            onTriggered: sc.settled = true
        }
        Component.onCompleted: if (dash.inWave()) dash.reveal(sc, scIn)
        Connections {
            target: dash
            function onWaveChanged() {
                dash.reveal(sc, scIn);
            }
        }
        radius: Theme.cornerRadius / 2
        color: st && dash.selected === st.id ? Theme.withAlpha(Theme.primary, 0.08) : Theme.withAlpha(Theme.surfaceText, 0.03)
        visible: st !== null
        property bool all: false
        // The kernel's notes are on its own card
        readonly property bool notesElsewhere: st !== null && dash.kernelStory !== null && dash.kernelStory.id === st.id
        readonly property var picked: notesElsewhere ? { lines: [], links: [], rest: 0, routine: 0 } : dash.pickNotes(st, big ? 4 : 3)
        readonly property string state_: st && dash.live ? dash.storyState(st) : ""

        Item {
            id: scIcon
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.margins: Theme.spacingM
            width: sc.big ? 40 : 32
            height: width
            Image {
                id: scImage
                anchors.fill: parent
                source: dash.iconFor(sc.st)
                sourceSize: Qt.size(80, 80)
                smooth: true
                visible: status === Image.Ready
                layer.enabled: Ui.tintAppIcons && dash.tintable(sc.st)
                layer.effect: TintedIconEffect {}
            }
            Rectangle {
                anchors.fill: parent
                visible: !scImage.visible
                radius: 9
                color: Theme.withAlpha(Theme.primary, 0.16)
                DIcon {
                    anchors.centerIn: parent
                    name: dash.symbolFor(sc.st)
                    size: sc.big ? 22 : 18
                    color: Theme.primary
                }
            }
        }

        ColumnLayout {
            id: scCol
            anchors.left: scIcon.right
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Theme.spacingM
            spacing: 4
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacingS
                Chips {
                    Layout.fillWidth: true
                    st: sc.st
                }
                // While a run goes, where this story is
                StateBadge {
                        visible: sc.state_ === "done" || sc.state_ === "error"
                        state_: sc.state_
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacingS
                StyledText {
                    text: sc.st ? sc.st.name : ""
                    font.pixelSize: sc.big ? Theme.fontSizeLarge : Theme.fontSizeMedium
                    font.weight: Font.DemiBold
                    color: Theme.surfaceText
                }
                StyledText {
                    Layout.fillWidth: true
                    text: sc.st ? (sc.st.from ? dash.displayVersion(sc.st.from) + " → " : "") + dash.displayVersion(sc.st.to) : ""
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.surfaceVariantText
                    elide: Text.ElideRight
                }
            }
            StyledText {
                Layout.fillWidth: true
                visible: text !== ""
                text: sc.st ? dash.consequence(sc.st) : ""
                font.pixelSize: sc.big ? Theme.fontSizeMedium : Theme.fontSizeSmall
                color: Theme.surfaceText
                wrapMode: Text.WordWrap
            }
            BusyText {
                Layout.topMargin: 2
                visible: text !== "" && sc.st !== null && !sc.notesElsewhere && (sc.st.notes || []).length === 0
                text: dash.notesWaitText(sc.st)
                pixelSize: Theme.fontSizeSmall - 1
                color: dash.notesWait(sc.st) === "fetching" ? Theme.primary : Theme.surfaceVariantText
            }
            NotesList {
                Layout.fillWidth: true
                lines: sc.all && !sc.notesElsewhere ? (sc.st ? sc.st.notes || [] : []) : sc.picked.lines
                links: sc.all && !sc.notesElsewhere ? (sc.st ? sc.st.noteLinks || [] : []) : sc.picked.links
                repo: dash.repoOf(sc.st)
                maxHeight: 220
                small: true
            }
            LinkText {
                visible: !sc.notesElsewhere && (sc.picked.rest > 0 || sc.all)
                text: sc.all ? Tr.t("Fewer") : dash.moreText(sc.st, sc.picked)
                onActivated: sc.all = !sc.all
            }
        }
        TapHandler {
            onTapped: if (sc.st) dash.select(sc.st.id)
        }
    }

    // One update, small: its icon, its name, where it goes, and what it is
    // about as symbols. While a run goes it fills as its packages are
    // downloaded and installed, so the grid is the progress.
    component UpdateTile: Rectangle {
        id: tile
        property var st: null
        readonly property string state_: st ? dash.storyState(st) : ""
        readonly property real fill: st ? dash.storyFill(st) : 0
        readonly property var marks: dash.marks(st)
        readonly property bool failed: state_ === "error"
        readonly property bool showFill: dash.live || dash.settling
        implicitHeight: 58
        radius: Theme.cornerRadius / 2
        color: tileHover.hovered ? Theme.withAlpha(Theme.surfaceText, 0.07) : Theme.withAlpha(Theme.surfaceText, 0.035)
        border.width: st && dash.detailId === st.id ? 1 : 0
        border.color: Theme.withAlpha(Theme.primary, 0.6)
        visible: st !== null
        clip: true
        property real rise: 0
        transform: Translate {
            y: tile.rise
        }
        Reveal {
            id: tileIn
            target: tile
        }
        Component.onCompleted: {
            fillShown = fillTarget;
            if (dash.inWave())
                dash.reveal(tile, tileIn);
        }
        Connections {
            target: dash
            function onWaveChanged() {
                dash.reveal(tile, tileIn);
            }
        }
        Behavior on color {
            ColorAnimation {
                duration: 120
            }
        }

        // The fill: the share done, in the accent; a failure in its colour.
        // The work is reported in steps (a tenth of a second apart at best,
        // sometimes a third of a package at once), so the fill does not take
        // them as they come: it follows them like a critically damped
        // spring, every frame, keeping its speed between reports. It grows
        // on without stopping at each step, never past where the work is,
        // and a big step is a quick, smooth growth rather than a jump.
        readonly property bool fillSolid: failed || state_ === "done"
        readonly property color fillColor: failed ? Theme.withAlpha(Ui.failColor, 0.16) : (state_ === "done" ? Theme.withAlpha(Theme.primary, 0.14) : Theme.withAlpha(Theme.primary, 0.22))
        readonly property real fillTarget: failed ? 1 : Math.max(0, Math.min(1, fill))
        property real fillShown: 0
        property real fillVel: 0
        onFillTargetChanged: {
            // Back (a new run) or without motion: at once
            if (!dash.motion || fillTarget < fillShown - 0.0005) {
                fillShown = fillTarget;
                fillVel = 0;
            }
        }
        FrameAnimation {
            running: tile.visible && dash.motion && (tile.fillTarget - tile.fillShown > 0.0002 || tile.fillVel > 0.0002)
            onTriggered: {
                const dt = Math.min(0.05, frameTime);
                const w = 4.5;
                const gap = tile.fillTarget - tile.fillShown;
                let v = tile.fillVel + (w * w * gap - 2 * w * tile.fillVel) * dt;
                v = Math.max(0, v);
                let x = tile.fillShown + v * dt;
                if (x >= tile.fillTarget) {
                    x = tile.fillTarget;
                    v = 0;
                }
                tile.fillVel = v;
                tile.fillShown = x;
            }
        }
        readonly property real fillW: width * fillShown
        // In device pixels: on a scaled screen a logical pixel is more
        readonly property real dpr: Screen.devicePixelRatio > 0 ? Screen.devicePixelRatio : 1
        readonly property real fillPx: Math.floor(fillW * dpr) / dpr
        Item {
            anchors.fill: parent
            visible: tile.showFill || tile.failed
            Rectangle {
                id: tileFill
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: tile.fillPx
                radius: tile.radius
                // Square while it moves, so the edge pixel meets it
                topRightRadius: tile.fillSolid ? tile.radius : 0
                bottomRightRadius: tile.fillSolid ? tile.radius : 0
                color: tile.fillColor
                Behavior on color {
                    ColorAnimation {
                        duration: 300
                    }
                }
            }
            Rectangle {
                x: tile.fillPx
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: 1 / tile.dpr
                visible: !tile.fillSolid && tile.fillW > 0
                color: tile.fillColor
                opacity: (tile.fillW - tile.fillPx) * tile.dpr
            }
        }

        Item {
            id: tileIcon
            anchors.left: parent.left
            anchors.leftMargin: Theme.spacingS + 2
            anchors.verticalCenter: parent.verticalCenter
            width: 30
            height: 30
            Image {
                id: tileImage
                anchors.fill: parent
                source: dash.iconFor(tile.st)
                sourceSize: Qt.size(60, 60)
                smooth: true
                visible: status === Image.Ready
                layer.enabled: Ui.tintAppIcons && dash.tintable(tile.st)
                layer.effect: TintedIconEffect {}
            }
            Rectangle {
                anchors.fill: parent
                visible: !tileImage.visible
                radius: 8
                color: Theme.withAlpha(Theme.primary, 0.16)
                DIcon {
                    anchors.centerIn: parent
                    name: dash.symbolFor(tile.st)
                    size: 18
                    color: Theme.primary
                }
            }
        }

        ColumnLayout {
            anchors.left: tileIcon.right
            anchors.leftMargin: Theme.spacingS
            anchors.right: parent.right
            anchors.rightMargin: Theme.spacingS
            anchors.verticalCenter: parent.verticalCenter
            spacing: 1
            RowLayout {
                Layout.fillWidth: true
                spacing: 4
                StyledText {
                    Layout.fillWidth: true
                    text: tile.st ? tile.st.name : ""
                    font.pixelSize: Theme.fontSizeSmall
                    font.weight: Font.DemiBold
                    color: tile.failed ? Ui.failColor : Theme.surfaceText
                    elide: Text.ElideRight
                    maximumLineCount: 1
                }
                // Installed, failed: said by a symbol where the run is told
                DIcon {
                    visible: tile.failed || (tile.showFill && tile.state_ === "done")
                    name: tile.failed ? "error" : "check_circle"
                    filled: true
                    size: 14
                    color: tile.failed ? Ui.failColor : Theme.success
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: 3
                StyledText {
                    Layout.fillWidth: true
                    // Before a run also what it downloads: the tiles are where
                    // the sizes are now
                    text: !tile.st ? "" : dash.displayVersion(tile.st.to) + (dash.pending && dash.storyBytes(tile.st) > 0 ? " · " + dash.bytes(dash.storyBytes(tile.st)) : "")
                    font.pixelSize: Theme.fontSizeSmall - 2
                    color: Theme.surfaceVariantText
                    elide: Text.ElideRight
                    maximumLineCount: 1
                }
                // Its notes still on their way
                Rectangle {
                    id: notesDot
                    readonly property string wait: dash.notesWait(tile.st)
                    visible: wait !== ""
                    Layout.preferredWidth: 6
                    Layout.preferredHeight: 6
                    radius: 3
                    color: wait === "fetching" ? Theme.primary : Theme.surfaceVariantText
                    SequentialAnimation on opacity {
                        running: notesDot.visible && notesDot.wait === "fetching" && dash.motion
                        loops: Animation.Infinite
                        NumberAnimation {
                            to: 0.25
                            duration: 500
                        }
                        NumberAnimation {
                            to: 1
                            duration: 500
                        }
                    }
                }
                Repeater {
                    model: tile.marks.slice(0, 4)
                    delegate: DIcon {
                        required property var modelData
                        name: modelData.icon
                        filled: true
                        size: 14
                        color: modelData.color
                    }
                }
            }
        }

        HoverHandler {
            id: tileHover
            cursorShape: Qt.PointingHandCursor
            onHoveredChanged: {
                if (hovered) {
                    hoverWait.restart();
                } else {
                    hoverWait.stop();
                    if (tile.st && dash.hoverId === tile.st.id)
                        dash.hoverId = "";
                }
            }
        }
        // A moment's rest on a tile shows its story, a pass over the grid
        // does not
        Timer {
            id: hoverWait
            interval: 380
            onTriggered: {
                if (!tile.st || dash.detailId !== "")
                    return;
                const p = tile.mapToItem(dash, 0, 0);
                dash.hoverRect = Qt.rect(p.x, p.y, tile.width, tile.height);
                dash.hoverId = tile.st.id;
            }
        }
        TapHandler {
            onTapped: if (tile.st) dash.select(tile.st.id)
        }
    }

    // What a story is about, as small labels: the user's star, security,
    // what it touches here, how it is used
    component Chips: Flow {
        id: chips
        property var st: null
        // Where the star is a button beside it, it is not said twice
        property bool noFavorite: false
        spacing: 4
        Repeater {
            model: chips.st ? dash.chipsOf(chips.st).filter(c => !(chips.noFavorite && c.tone === "accent")) : []
            delegate: Rectangle {
                required property var modelData
                height: 20
                width: chipText.implicitWidth + 14
                radius: 10
                color: Theme.withAlpha(modelData.tone === "error" ? (modelData.sev ? dash.severityColor(modelData.sev) : Ui.failColor) : (modelData.tone === "accent" ? Theme.primary : (modelData.tone === "system" ? Theme.tertiary : Theme.surfaceText)), modelData.tone === "plain" ? 0.06 : 0.14)
                StyledText {
                    id: chipText
                    anchors.centerIn: parent
                    text: parent.modelData.text
                    font.pixelSize: Theme.fontSizeSmall - 2
                    font.weight: Font.Medium
                    color: parent.modelData.tone === "error" ? (parent.modelData.sev ? dash.severityInk(parent.modelData.sev) : Ui.failColor) : (parent.modelData.tone === "accent" ? Theme.primary : (parent.modelData.tone === "system" ? Theme.tertiary : Theme.surfaceVariantText))
                }
            }
        }
    }

    // Waiting, downloading, installed, failed
    component StateBadge: Rectangle {
        property string state_: ""
        implicitHeight: 20
        implicitWidth: badgeText.implicitWidth + 14
        radius: 10
        color: state_ === "done" ? Theme.withAlpha(Theme.success, 0.16) : (state_ === "error" ? Theme.withAlpha(Ui.failColor, 0.16) : (state_ === "active" ? Theme.withAlpha(Theme.primary, 0.16) : Theme.withAlpha(Theme.surfaceText, 0.06)))
        StyledText {
            id: badgeText
            anchors.centerIn: parent
            text: parent.state_ === "done" ? "✓ " + Tr.t("installed") : (parent.state_ === "error" ? Tr.t("failed") : (parent.state_ === "active" ? Tr.t("in progress") : Tr.t("waiting")))
            font.pixelSize: Theme.fontSizeSmall - 2
            color: parent.state_ === "done" ? Theme.success : (parent.state_ === "error" ? Ui.failColor : Theme.surfaceVariantText)
        }
    }

    // A label and its value, as the overview's cards list them
    component FactRow: RowLayout {
        property string icon: ""
        property string label: ""
        property string value: ""
        Layout.fillWidth: true
        spacing: Theme.spacingS
        DIcon {
            visible: parent.icon !== ""
            name: parent.icon
            size: 16
            color: Theme.surfaceVariantText
        }
        StyledText {
            Layout.preferredWidth: 110
            text: parent.label
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.surfaceVariantText
            elide: Text.ElideRight
        }
        StyledText {
            Layout.fillWidth: true
            text: parent.value
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.surfaceText
            elide: Text.ElideRight
            horizontalAlignment: parent.icon !== "" ? Text.AlignRight : Text.AlignLeft
        }
    }

    // The entrance: hidden, a pause for its turn, then a fade and a short
    // rise. The target carries a "rise" property under a Translate.
    component Reveal: SequentialAnimation {
        id: rv
        property Item target: null
        property int delay: 0
        PropertyAction {
            target: rv.target
            property: "opacity"
            value: 0
        }
        PropertyAction {
            target: rv.target
            property: "rise"
            value: 14
        }
        PauseAnimation {
            duration: rv.delay
        }
        ParallelAnimation {
            NumberAnimation {
                target: rv.target
                property: "opacity"
                to: 1
                duration: 300
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: rv.target
                property: "rise"
                to: 0
                duration: 380
                easing.type: Easing.OutCubic
            }
        }
    }

    component Panel: Rectangle {
        id: panel
        property string title: ""
        property string note: ""
        // In the header, before the note: controls of the card's own
        property Component tools: null
        default property alias content: body.data
        readonly property real bodyHeight: body.implicitHeight
        Layout.fillWidth: true
        implicitHeight: body.implicitHeight + head.implicitHeight + Theme.spacingM * 2 + Theme.spacingS
        radius: Theme.cornerRadius
        color: Ui.cardSurface
        // A card that comes in fades in and rises, in its turn, so a change
        // of state reads as one and not as the page being swapped
        property real rise: 0
        transform: Translate {
            y: panel.rise
        }
        onVisibleChanged: if (visible) dash.reveal(panel, panelIn)
        Reveal {
            id: panelIn
            target: panel
        }
        Connections {
            target: dash
            function onWaveChanged() {
                dash.reveal(panel, panelIn);
            }
        }

        RowLayout {
            id: head
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Theme.spacingM
            StyledText {
                text: panel.title.toUpperCase()
                font.pixelSize: Theme.fontSizeSmall - 2
                font.weight: Font.DemiBold
                font.letterSpacing: 1.4
                color: Theme.surfaceVariantText
            }
            Item {
                Layout.fillWidth: true
            }
            Loader {
                active: panel.tools !== null
                sourceComponent: panel.tools
            }
            StyledText {
                visible: text !== ""
                text: panel.note
                font.pixelSize: Theme.fontSizeSmall - 2
                color: Theme.surfaceVariantText
                elide: Text.ElideRight
            }
        }
        ColumnLayout {
            id: body
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: head.bottom
            anchors.leftMargin: Theme.spacingM
            anchors.rightMargin: Theme.spacingM
            anchors.topMargin: Theme.spacingS
            spacing: Theme.spacingS
        }
    }

    component Kpi: Rectangle {
        id: kpi
        property real rise: 0
        transform: Translate {
            y: kpi.rise
        }
        Reveal {
            id: kpiIn
            target: kpi
        }
        Connections {
            target: dash
            function onWaveChanged() {
                dash.reveal(kpi, kpiIn);
            }
        }
        property string value: ""
        property string label: ""
        // A count ("22", "22 / 242") counts up to its new value instead of
        // jumping; anything else (a size, a word) is shown as it is. Down
        // it jumps: a count that falls is a new count, not progress.
        readonly property var _count: /^(\d+)(\s*\/\s*\d+)?$/.exec(value)
        readonly property int _target: _count ? Number(_count[1]) : 0
        property real _num: _target
        Behavior on _num {
            enabled: dash.motion && kpi._target > kpi._num
            NumberAnimation {
                duration: 700
                easing.type: Easing.OutCubic
            }
        }
        // How far along, 0–1, as a line filling along the bottom while a run
        // goes; below zero, no line
        property real fill: -1
        // What the figure does and does not count, on hover
        property string hint: ""
        // Samples drawn as a faint line behind the figure (the download speed)
        property var spark: []
        Canvas {
            id: sparkLine
            visible: kpi.spark.length > 1
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.rightMargin: 6
            anchors.bottomMargin: 8
            width: parent.width * 0.46
            height: parent.height * 0.6
            onVisibleChanged: requestPaint()
            Connections {
                target: kpi
                function onSparkChanged() {
                    sparkLine.requestPaint();
                }
            }
            onPaint: {
                const ctx = getContext("2d");
                ctx.reset();
                const v = kpi.spark, n = v.length;
                if (n < 2)
                    return;
                // Buckets of at least a second: progress comes in bursts, so
                // one sample alone is often nothing or double. Only whole
                // buckets are drawn; a part-filled last one stood at the
                // right edge as a stroke that kept coming back
                const step = Math.max(1, Math.ceil(n / 80), Math.round(1 / Math.max(0.05, dash.rateStep)));
                const whole = n - n % step;
                if (whole < 2 * step)
                    return;
                const pts = [];
                let most = 1;
                for (let i = 0; i < whole; i += step) {
                    let sum = 0, m = 0;
                    for (let j = i; j < i + step; j++, m++)
                        sum += v[j];
                    pts.push(sum / m);
                    most = Math.max(most, sum / m);
                }
                const x = i => width * i / Math.max(1, pts.length - 1);
                const y = val => height - 2 - (height - 4) * val / most;
                ctx.beginPath();
                ctx.moveTo(0, height);
                for (let i = 0; i < pts.length; i++)
                    ctx.lineTo(x(i), y(pts[i]));
                ctx.lineTo(width, height);
                ctx.closePath();
                ctx.fillStyle = dash.withAlpha(String(Theme.primary), 0.12);
                ctx.fill();
                ctx.beginPath();
                for (let i = 0; i < pts.length; i++)
                    i === 0 ? ctx.moveTo(x(i), y(pts[i])) : ctx.lineTo(x(i), y(pts[i]));
                ctx.strokeStyle = dash.withAlpha(String(Theme.primary), 0.6);
                ctx.lineWidth = 1.5;
                ctx.stroke();
            }
        }
        HoverHandler {
            id: kpiHover
            enabled: kpi.hint !== ""
        }
        // Drawn on the dashboard rather than inside the card: above the
        // figure the page's clip cut it off near the top, and below it the
        // next card is drawn over it. On the dashboard it is neither.
        Tip {
            id: kpiTip
            parent: dash
            visible: kpiHover.hovered && kpi.hint !== ""
            maxWidth: 380
            z: 100
            text: kpi.hint
            // The tile's place on the dashboard, followed while the page
            // scrolls and while the cards come in
            readonly property point origin: {
                flick.contentY;
                kpi.rise;
                return kpi.mapToItem(dash, 0, 0);
            }
            // Above the figure where there is room, below it otherwise, and
            // never past either edge of the window
            x: Math.max(4, Math.min(dash.width - width - 4, origin.x))
            y: origin.y - height - 4 >= 0 ? origin.y - height - 4 : origin.y + kpi.height + 4
        }
        property real _shown: Math.max(0, Math.min(1, fill))
        Behavior on _shown {
            NumberAnimation {
                duration: 600
                easing.type: Easing.OutCubic
            }
        }
        Rectangle {
            visible: kpi.fill >= 0
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.leftMargin: Theme.spacingS
            anchors.rightMargin: Theme.spacingS
            anchors.bottomMargin: 4
            height: 3
            radius: 1.5
            color: Theme.withAlpha(Theme.primary, 0.18)
            Rectangle {
                width: parent.width * kpi._shown
                height: parent.height
                radius: parent.radius
                color: Theme.primary
            }
        }
        Layout.fillWidth: true
        implicitHeight: kpiCol.implicitHeight + Theme.spacingS * 2
        radius: Theme.cornerRadius / 2
        color: Theme.withAlpha(Theme.surfaceText, 0.04)
        Column {
            id: kpiCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.margins: Theme.spacingS
            // The line has the right half; the words keep the left
            anchors.rightMargin: kpi.spark.length > 1 ? parent.width * 0.5 : Theme.spacingS
            StyledText {
                width: parent.width
                text: kpi._count ? Math.round(kpi._num) + (kpi._count[2] || "") : kpi.value
                font.pixelSize: Theme.fontSizeLarge
                font.weight: Font.DemiBold
                color: Theme.surfaceText
                elide: Text.ElideRight
            }
            StyledText {
                width: parent.width
                text: parent.parent.label
                font.pixelSize: Theme.fontSizeSmall - 1
                color: Theme.surfaceVariantText
                elide: Text.ElideRight
            }
        }
    }

    // A line of what goes on behind the page, with how far it is: a bar
    // that fills, or one that sweeps when how far is not known
    component WorkStrip: ColumnLayout {
        id: strip
        property var work: null
        // Kept while it fades out, so the words do not vanish first
        property var shown: null
        onWorkChanged: if (work) shown = work
        spacing: 4
        // Always in the layout, only faded: the strip coming and going must
        // not push what is above it up and let it drop back
        Layout.preferredHeight: 28
        Layout.minimumHeight: 28
        Layout.maximumHeight: 28
        opacity: work ? 1 : 0
        Behavior on opacity {
            enabled: dash.motion
            NumberAnimation {
                duration: Theme.mediumDuration
            }
        }
        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: 20
            spacing: Theme.spacingS
            DIcon {
                name: "cloud_download"
                size: 16
                color: Theme.primary
            }
            BusyText {
                Layout.fillWidth: true
                text: strip.shown ? strip.shown.text : ""
                pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceText
            }
        }
        Rectangle {
            id: track
            Layout.fillWidth: true
            Layout.preferredHeight: 4
            radius: 2
            clip: true
            color: Theme.withAlpha(Theme.surfaceText, 0.08)
            readonly property real fraction: strip.shown ? strip.shown.fraction : -1
            Rectangle {
                visible: track.fraction >= 0
                height: parent.height
                radius: 2
                color: Theme.primary
                width: Math.max(6, parent.width * Math.min(1, track.fraction))
                Behavior on width {
                    enabled: dash.motion
                    NumberAnimation {
                        duration: Theme.longDuration
                        easing.type: Easing.OutCubic
                    }
                }
            }
            Rectangle {
                id: sweep
                visible: track.fraction < 0
                height: parent.height
                radius: 2
                width: parent.width * 0.25
                color: Theme.primary
                opacity: 0.8
                NumberAnimation on x {
                    // From the state, not from visible: that one the
                    // running animation feeds back into
                    running: track.fraction < 0 && strip.work !== null && dash.motion
                    loops: Animation.Infinite
                    from: -sweep.width
                    to: track.width
                    duration: 1400
                    easing.type: Easing.InOutSine
                }
            }
        }
    }

    component Tip: Rectangle {
        id: tip
        property string text: ""
        // Above zero, longer text wraps at this width
        property int maxWidth: 0
        width: maxWidth > 0 ? Math.min(maxWidth, tipText.implicitWidth + 16) : tipText.implicitWidth + 16
        height: tipText.height + 10
        radius: 6
        color: Theme.tooltipSurface !== undefined ? Theme.tooltipSurface : Theme.surfaceContainerHighest
        StyledText {
            id: tipText
            x: 8
            anchors.verticalCenter: parent.verticalCenter
            width: tip.maxWidth > 0 ? tip.width - 16 : implicitWidth
            text: tip.text
            wrapMode: tip.maxWidth > 0 ? Text.WordWrap : Text.NoWrap
            font.pixelSize: Theme.fontSizeSmall - 1
            color: Theme.tooltipText !== undefined ? Theme.tooltipText : Theme.surfaceText
        }
    }

    // "+7 more · show all", or "show fewer": so a card that shows part of
    // a run never reads as all of it
    component MoreLine: RowLayout {
        id: more
        property int shown: 0
        property int total: 0
        property bool all: false
        property string extra: ""
        signal toggled
        visible: total > shown || all || extra !== ""
        spacing: Theme.spacingS
        LinkText {
            visible: more.total > more.shown || more.all
            text: more.all ? Tr.t("Show fewer") : Tr.t("Show all %1").arg(more.total)
            onActivated: more.toggled()
        }
        StyledText {
            visible: more.extra !== ""
            text: (more.total > more.shown || more.all ? "· " : "") + more.extra
            font.pixelSize: Theme.fontSizeSmall - 1
            color: Theme.surfaceVariantText
        }
    }

    component LinkText: StyledText {
        signal activated
        font.pixelSize: Theme.fontSizeSmall - 1
        color: Theme.primary
        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: parent.activated()
        }
    }
}
