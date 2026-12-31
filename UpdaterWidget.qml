import QtQuick
import QtQuick.Layouts
import QtQuick.Shapes
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import qs.Common
import qs.Services
import qs.DCommon.Widgets
import qs.Widgets
import qs.Modules.Plugins

// Dux Software Depot — DankBar widget.
// The pill shows the update count (or live progress during an update run).
// Clicking opens a compact popout; the full experience lives in the
// standalone window (UpdaterWindow).
PluginComponent {
    id: root

    // ── This copy of the widget ──────────────────────────────────────────────
    // The core it shows: its own, or the one another copy built. Null only
    // for the moment between being created and finding or building one; the
    // pills and the popout wait for it.
    property var core: null

    readonly property var engine: core ? core.engineItem : null
    readonly property var store: core ? core.storeItem : null
    readonly property var firmware: core ? core.firmwareItem : null
    readonly property var updaterWindow: core ? core.windowItem : null
    readonly property bool pillOpensWindow: pluginData.pillOpensWindow === true

    Component {
        id: coreComponent

        UpdaterCore {}
    }

    // The hidden copy that carries the core (Backend.createCoreHost). It is on
    // no bar, so it draws no pill and is nobody's popout.
    property bool coreHost: false

    readonly property bool _sharesCores: typeof PluginService.getGlobalVar === "function" && typeof PluginService.setGlobalVar === "function"

    function _sharedCore() {
        return _sharesCores ? PluginService.getGlobalVar("dankSoftwareDepot", "core", null) : null;
    }

    // The bar may throw a pill away at any moment and build it again: DMS's
    // island does so with every widget in it whenever an icon comes or goes. A
    // core built by the pill went with it, window, run and all (#71). So the
    // core belongs to a copy that is on no bar, and pills only show it.
    //
    // Without that (a shell still running the Backend from before an update in
    // place) the pill builds the core itself, as it used to; a shell without
    // global variables gets a core per copy.
    function _attachCore() {
        const shared = _sharedCore();
        if (shared === root.core && shared)
            return;
        if (shared) {
            root.core = shared;
            return;
        }
        if (!root.coreHost && _sharesCores && typeof Backend.createCoreHost === "function") {
            const host = Backend.createCoreHost(coreComponent.url, {
                coreHost: true,
                pluginId: "dankSoftwareDepot",
                pluginService: PluginService
            });
            const hosted = _sharedCore();
            if (hosted) {
                root.core = hosted;
                return;
            }
            if (host)
                host.destroy();
        }
        const built = coreComponent.createObject(root, {
            owner: root.coreHost ? null : root
        });
        if (!built) {
            console.warn("dankSoftwareDepot: could not build the updater");
            return;
        }
        root.core = built;
        if (_sharesCores)
            PluginService.setGlobalVar("dankSoftwareDepot", "core", built);
        built.pluginData = Qt.binding(() => root.pluginData);
    }

    Connections {
        target: PluginService
        enabled: root._sharesCores
        ignoreUnknownSignals: true

        function onGlobalVarChanged(pluginId, varName) {
            if (pluginId !== "dankSoftwareDepot" || varName !== "core")
                return;
            const shared = root._sharedCore();
            // Gone: the old core stays until a new one replaces it, rather
            // than null, which the pills and the popout would read as it
            // went. A timer, not Qt.callLater: it goes with this copy, which
            // may be on its way out too (a reload replaces every copy).
            if (!shared)
                reattach.restart();
            else if (shared !== root.core)
                root.core = shared;
        }
    }

    Timer {
        id: reattach
        interval: 0
        onTriggered: root._attachCore()
    }

    Component.onCompleted: _attachCore()

    // The core opens the popout of one pill, its owner. When that pill goes,
    // another takes over: the one built in its place, or another monitor's.
    function _claimCore() {
        if (!root.coreHost && root.core && !root.core.owner)
            root.core.owner = root;
    }

    Connections {
        target: root.core
        ignoreUnknownSignals: true

        function onOwnerChanged() {
            root._claimCore();
        }
    }

    Component.onDestruction: {
        if (root.core && root.core.owner === root)
            root.core.owner = null;
    }

    // The hidden copy goes when the plugin is unloaded (disabled, or reloaded
    // with a new version), taking the core along. The variable is cleared
    // first: destroy() waits for the event loop, and a widget built in the
    // meantime would settle on the old core.
    function _retireHost() {
        if (_sharedCore() === root.core)
            PluginService.setGlobalVar("dankSoftwareDepot", "core", null);
        root.destroy();
    }

    Connections {
        target: PluginService
        enabled: root.coreHost
        ignoreUnknownSignals: true

        function onPluginUnloaded(pluginId) {
            if (pluginId === "dankSoftwareDepot")
                root._retireHost();
        }
    }

    // Also once no bar has shown a pill for a while (taken off the bar), but
    // never under an open window or a run
    Timer {
        interval: 30000
        repeat: true
        running: root.coreHost && !!root.core && !root.core.owner && !root.core.inUse
        onTriggered: root._retireHost()
    }

    // From the popout's dashboard: this popout steps aside for the window
    function openRunStory(storyId) {
        root.closePopout();
        if (root.core)
            root.core.openRunStory(storyId);
    }

    // The DMS polkit prompt is an ordinary floating window, and the popout a
    // layer-shell surface above every window: with the popout open, the
    // prompt for "Update all" came up behind it, out of reach (#57). DMS
    // spares its own update popout the same way, by not showing the prompt
    // while it is open; a plugin's popout has no such exception, so it steps
    // aside instead. The run goes on, in the bar and in the window.
    Connections {
        target: PolkitService.polkitAvailable ? PolkitService.agent : null
        ignoreUnknownSignals: true

        function onAuthenticationRequestStarted() {
            if (root.interactionActive)
                root.closePopout();
        }
    }

    // ── What the pill does when it is activated ─────────────────────────────
    // DankBar has a "hover popouts" setting, and a widget that names a
    // pillClickAction gets that action on hover as well — DMS calls the same
    // function for both, with the same arguments, so there is nothing here
    // that can tell them apart.
    //
    // For a widget that opens a popout that is fine: DMS can see its own
    // popouts, knows the one it asked for is already up, and stops asking.
    // This window is not one of them. It is a window, DMS never learns it
    // opened, and it asks again at every hover tick — against a toggle, which
    // answers open, closed, open, closed for as long as the pointer rests on
    // the pill.
    //
    // So with hover popouts on, the pill only ever opens. Closing by clicking
    // the pill again is not something that configuration can offer anyway:
    // every click is preceded by the hover that would reopen it. Without the
    // setting — the default — nothing changes.
    readonly property bool barHoverPopouts: (barConfig && barConfig.hoverPopouts === true) || false

    function activatePill() {
        if (!updaterWindow)
            return;
        if (!barHoverPopouts) {
            updaterWindow.toggle();
            return;
        }
        // Deliberately not activate(): that focuses, and a hover tick every
        // 150ms would take the keyboard away from whatever is under the
        // pointer, over and over.
        if (!updaterWindow.visible)
            updaterWindow.visible = true;
    }

    pillClickAction: root.pillOpensWindow && !(root.core && root.core.staged === true) ? (() => root.activatePill()) : null

    // Right-click opens the window whatever a left click does: the popout
    // and the window are a click apart either way. DMS never calls this on
    // hover, so it can bring the window forward rather than only show it.
    pillRightClickAction: () => {
        if (updaterWindow)
            updaterWindow.activate();
    }

    visibilityCommand: ""

    // Asked of the host rather than bound to its `conditionVisible`, which
    // was doing nothing at all (#12). The host only consults that property
    // when a visibilityCommand is set — with none, it returns true and, worse,
    // assigns `conditionVisible = true` itself, which breaks any binding a
    // plugin puts on it. setVisibilityOverride is the way a plugin says this,
    // and it means the same thing in every DMS that has plugins.
    function _applyPillVisibility() {
        if (typeof setVisibilityOverride === "function")
            setVisibilityOverride(root.core ? root.core.pillWanted : false);
    }

    Connections {
        target: root.core

        function onPillWantedChanged() {
            root._applyPillVisibility();
        }
    }

    onCoreChanged: {
        _applyPillVisibility();
        _claimCore();
    }

    popoutWidth: 480
    popoutHeight: 0

    // Upgrading Fedora to its next release, from the banner that announces
    // it: check what it involves, download it in the background, restart
    // into it. scripts/fedora_upgrade.py does the work; this keeps the state.
    //
    // Inline rather than a file of its own, on purpose: the shell rebuilds
    // only this file when the plugin updates in place, and keeps the folder
    // as it saw it at startup, so a QML file new in an update "is not a
    // type" until the shell restarts — which kept the whole widget from
    // loading after the update to 1.8 (issue #42). See docs/DEVELOPMENT.md.
    component FedoraUpgradeJob: Item {
        id: upgrade

        // The release to go to (Bodhi's newest), 0 when there is none
        property int target: 0
        // "idle" → "planning" → "planned" → "downloading" → "ready"; "failed"
        // when a download did not finish. "ready" comes from dnf5's state file,
        // so it survives the shell's restart as well as the depot's.
        property string phase: "idle"
        property var plan: null             // the helper's upgrade-plan event
        property string planError: ""
        property string error: ""           // why the download failed
        property string stage: ""           // repos | resolving | testing | stored
        property int index: 0               // packages downloaded …
        property int total: 0               // … of
        property real bytes: 0
        // The release a prepared upgrade goes to — the state file's word for it,
        // which is what will be installed, whatever Bodhi says by now
        property int preparedTarget: 0
        property bool busy: false           // reboot or clean under way
        property bool statusKnown: false

        signal downloaded(int releasever)

        readonly property string helper: Qt.resolvedUrl("scripts/fedora_upgrade.py").toString().replace("file://", "")
        readonly property real fraction: {
            if (phase !== "downloading")
                return 0;
            const planned = plan && plan.ok ? plan.downloadBytes : 0;
            if (planned > 0 && bytes > 0)
                return Math.min(1, bytes / planned);
            return total > 0 ? index / total : 0;
        }

        readonly property bool supported: Backend.fedoraFamily && Backend.backendId === "dnf"
        onSupportedChanged: if (supported) refreshStatus()

        function refreshStatus() {
            if (supported && !statusProc.running)
                statusProc.running = true;
        }

        function startPlan() {
            if (!supported || target <= 0 || phase === "downloading")
                return;
            // Closed and reopened while the first look was still going: that
            // one answers, for the same release
            if (planProc.running) {
                phase = "planning";
                return;
            }
            plan = null;
            planError = "";
            phase = "planning";
            planProc.command = [Backend.python, helper, "plan", String(target)];
            planProc.running = true;
        }

        function startDownload() {
            if (!supported || !plan || !plan.ok || downloadProc.running)
                return;
            error = "";
            stage = "";
            index = 0;
            total = 0;
            bytes = 0;
            phase = "downloading";
            const args = [Backend.python, helper, "download", String(plan.releasever)];
            if (plan.allowErasing)
                args.push("--allowerasing");
            downloadProc.command = Backend.privileged(args);
            downloadProc.running = true;
        }

        // A plan the user walked away from is not kept: the next look should
        // be at the repositories as they are then
        function dropPlan() {
            if (phase === "planned" || phase === "planning" || phase === "failed")
                phase = "idle";
            plan = null;
            planError = "";
        }

        function reboot() {
            if (!supported || busy || phase !== "ready")
                return;
            busy = true;
            actionProc.command = Backend.privileged(["dnf5", "offline", "reboot", "-y"]);
            actionProc.running = true;
        }

        function cancel() {
            if (!supported || busy || phase !== "ready")
                return;
            busy = true;
            actionProc.command = Backend.privileged(["dnf5", "offline", "clean", "-y"]);
            actionProc.running = true;
        }

        Process {
            id: statusProc
            command: [Backend.python, upgrade.helper, "status"]

            stdout: StdioCollector {
                onStreamFinished: {
                    let status = null;
                    try {
                        status = JSON.parse(text);
                    } catch (e) {
                        status = null;
                    }
                    upgrade.statusKnown = true;
                    if (!status)
                        return;
                    const prepared = status.prepared === true && parseInt(status.targetReleasever) > (status.current || 0);
                    upgrade.preparedTarget = prepared ? parseInt(status.targetReleasever) : 0;
                    if (prepared)
                        upgrade.phase = "ready";
                    else if (upgrade.phase === "ready")
                        upgrade.phase = "idle";
                }
            }
        }

        Process {
            id: planProc

            stdout: SplitParser {
                onRead: line => {
                    let event;
                    try {
                        event = JSON.parse(line);
                    } catch (e) {
                        return;
                    }
                    if (event.event !== "upgrade-plan")
                        return;
                    upgrade.plan = event;
                    upgrade.planError = event.ok ? "" : (event.error || "");
                }
            }

            onExited: (exitCode, exitStatus) => {
                if (upgrade.phase !== "planning")
                    return;
                if (!upgrade.plan || !upgrade.plan.ok) {
                    if (upgrade.planError === "")
                        upgrade.planError = Tr.t("exit %1").arg(exitCode);
                }
                upgrade.phase = "planned";
            }
        }

        Process {
            id: downloadProc

            stdout: SplitParser {
                onRead: line => {
                    let event;
                    try {
                        event = JSON.parse(line);
                    } catch (e) {
                        return;
                    }
                    switch (event.event) {
                    case "status":
                        upgrade.stage = event.message || "";
                        break;
                    case "progress":
                        upgrade.index = event.index || 0;
                        upgrade.total = event.total || 0;
                        upgrade.bytes = event.totalTransferred || 0;
                        break;
                    case "error":
                        upgrade.error = event.message || "";
                        break;
                    }
                }
            }

            onExited: (exitCode, exitStatus) => {
                if (exitCode === 0) {
                    upgrade.preparedTarget = upgrade.plan ? upgrade.plan.releasever : upgrade.target;
                    upgrade.phase = "ready";
                    upgrade.downloaded(upgrade.preparedTarget);
                } else {
                    // 126/127: pkexec's dialog was dismissed, which is a no
                    // rather than a failure
                    if (exitCode === 126 || exitCode === 127) {
                        upgrade.phase = "planned";
                        upgrade.error = "";
                    } else {
                        if (upgrade.error === "")
                            upgrade.error = Tr.t("exit %1").arg(exitCode);
                        upgrade.phase = "failed";
                    }
                }
                upgrade.refreshStatus();
            }
        }

        Process {
            id: actionProc

            onExited: (exitCode, exitStatus) => {
                upgrade.busy = false;
                upgrade.refreshStatus();
            }
        }

        Component.onCompleted: refreshStatus()
    }

    // ── The updater ──────────────────────────────────────────────────────────
    // Everything behind the pill and the popout: the engine, the window, the
    // checks, the notifications, the IPC. DankBar builds this widget once
    // per bar, so once per monitor, and each copy used to carry its own
    // updater: a run started on one monitor did not show on the others, and
    // every copy sent the same notification and ran the same checks (#58).
    // Now there is one core, shared through the plugin's global variables;
    // every copy shows that one. A hidden copy carries it, see _attachCore.
    //
    // Inline for the reason FedoraUpgradeJob is: an update in place rebuilds
    // only this file, so a new sibling file could not be found (#42). Inside,
    // `root` is the core, as it was the widget before; what is only the
    // widget's (its popout, its bar) is reached through `owner`.
    // The app's mark drawn from its three shapes, as in
    // assets/icons/dux-software-depot-*.svg, so a run can set them moving: one
    // after the other they dip and spring back, the tall block first, then the
    // square, then the circle. At rest it is the icon.
    component IslandMark: Item {
        id: mark

        property bool moving: false
        readonly property real u: width / 512
        readonly property var colors: Theme.isLightMode ? ["#5D3A66", "#7C5488", "#E8A852"] : ["#EBDDF5", "#BFA3D2", "#E8A852"]

        Repeater {
            // x, y, width, height, radius on the 512 grid of the svg
            model: [[56, 56, 176, 400, 52], [280, 56, 176, 176, 52], [280, 280, 176, 176, 88]]

            Rectangle {
                id: shape

                required property var modelData
                required property int index

                x: shape.modelData[0] * mark.u
                y: shape.modelData[1] * mark.u
                width: shape.modelData[2] * mark.u
                height: shape.modelData[3] * mark.u
                radius: shape.modelData[4] * mark.u
                color: mark.colors[shape.index]
                antialiasing: true

                SequentialAnimation {
                    running: mark.moving
                    loops: Animation.Infinite
                    onRunningChanged: {
                        if (!running) {
                            shape.scale = 1;
                            shape.opacity = 1;
                        }
                    }

                    PauseAnimation {
                        duration: shape.index * 170
                    }
                    ParallelAnimation {
                        NumberAnimation {
                            target: shape
                            property: "scale"
                            to: 0.7
                            duration: 300
                            easing.type: Easing.InOutSine
                        }
                        NumberAnimation {
                            target: shape
                            property: "opacity"
                            to: 0.55
                            duration: 300
                            easing.type: Easing.InOutSine
                        }
                    }
                    ParallelAnimation {
                        NumberAnimation {
                            target: shape
                            property: "scale"
                            to: 1
                            duration: 420
                            easing.type: Easing.OutBack
                            easing.overshoot: 2.2
                        }
                        NumberAnimation {
                            target: shape
                            property: "opacity"
                            to: 1
                            duration: 420
                            easing.type: Easing.OutCubic
                        }
                    }
                    // The three together take one beat, then rest
                    PauseAnimation {
                        duration: 1600 - shape.index * 170 - 720
                    }
                }
            }
        }
    }

    component UpdaterCore: Item {
        id: root

        // The pill whose popout this core opens (null for the moment between
        // one pill and the next, see _claimCore), and the settings the
        // shell hands it, handed on once the core is complete so the
        // handlers for their arrival run as they do in a widget
        property var owner: null
        property var pluginData: ({})

        // For the widgets that show this core
        readonly property var engineItem: engine
        readonly property var storeItem: store
        readonly property var firmwareItem: firmware
        readonly property var windowItem: updaterWindow

        // An open window or work under way: not to be cleaned up
        readonly property bool inUse: updaterWindow.visible || engine.running || fedoraUpgradeState.phase === "downloading"

        // The next copy builds a new core when this one goes, with the copy
        // that built it (plugin reloaded, last pill gone)
        Component.onDestruction: {
            _islandUnregister();
            if (typeof PluginService.getGlobalVar === "function" && PluginService.getGlobalVar("dankSoftwareDepot", "core", null) === root)
                PluginService.setGlobalVar("dankSoftwareDepot", "core", null);
        }


        // ── Settings ─────────────────────────────────────────────────────────────
        readonly property bool hideWhenUpToDate: pluginData.hideWhenUpToDate === true
        readonly property bool showRuntimes: pluginData.showRuntimes === true
        readonly property bool confirmBeforeUpdate: pluginData.confirmBeforeUpdate === true
        readonly property bool pillOpensWindow: pluginData.pillOpensWindow === true
        readonly property bool includeFirmware: pluginData.includeFirmware !== false
        // The offer to place a launcher entry is made once; declining it is a
        // decision, not something to be asked again on the next window open
        readonly property bool launcherPromptDone: pluginData.launcherPromptDone === true

        // The .appimage association is never claimed on our own: it is the
        // switch under Settings, off until someone turns it on. A plugin that made
        // itself the handler for a file type on first run was deciding for the
        // user what double-clicking a download does (dms-plugin-registry#720).

        property bool confirmArmed: false

        // Last known update list, persisted across restarts: the daemon loses
        // its in-memory state when it restarts (reboot, dms restart) and only
        // repopulates at its next check — until the service has real state the
        // snapshot is shown, so previously found updates reappear immediately.
        readonly property bool _serviceHasState: SystemUpdateService.lastCheckUnix > 0 || (SystemUpdateService.availableUpdates || []).length > 0
        // Some Dux Shell versions only parse stream/update-list. Leap puts
        // that list inside update-status. Keep the daemon's check schedule,
        // and only consult the local cache when it returned no native rows.
        // rpm-ostree tells the daemon nothing of a newer container image,
        // which is how Bazzite and Bluefin arrive: that one is looked up.
        readonly property bool useOwnCheck: (Backend.zypper || Backend.ostree) && !Backend.replaying
            && !(SystemUpdateService.availableUpdates || []).some(p => p.repo !== "flatpak")
        property var ownUpdates: []
        onUseOwnCheckChanged: {
            if (useOwnCheck)
                ownCheck.restart();
            else
                ownUpdates = [];
        }

        Timer {
            id: ownCheck
            interval: 400
            onTriggered: {
                if (root.useOwnCheck && !SystemUpdateService.isChecking)
                    ownCheckProcess.running = true;
            }
        }

        Process {
            id: ownCheckProcess
            command: Backend.ostree ? [Backend.python, Backend.packageHelper, "updates"]
                : [Backend.python, Backend.metadataHelper, "zypper-updates"]
            stdout: StdioCollector {
                onStreamFinished: {
                    // Empty: the registry was out of reach. Keep what is known.
                    if (!root.useOwnCheck || text.trim() === "")
                        return;
                    try {
                        root.ownUpdates = JSON.parse(text);
                        store.refresh(root.pendingUpdates);
                        sizesDebounce.restart();
                    } catch (e) {
                        console.warn("DuxSoftwareDepot: cannot read the updates", e);
                    }
                }
            }
        }

        readonly property var pendingUpdates: {
            // A replay shows what was pending when the recording was taken. The
            // machine has moved on — those packages are installed — so the live
            // list would be the one thing in a simulated run that is not part of
            // the simulation.
            let raw = Backend.replaying ? (Backend.simPackages || [])
                : (_serviceHasState ? (SystemUpdateService.availableUpdates || []) : ((pluginData.updatesSnapshot || {}).packages || []));
            if (useOwnCheck && !raw.some(p => p.repo !== "flatpak"))
                raw = raw.concat(ownUpdates.filter(p => !heldNames.has(p.name)));
            // The daemon can name the same package twice — one entry per
            // repository carrying it, which for a package in two enabled Coprs is
            // two. The list has always collapsed those, because it keys its rows
            // by package; the count above it did not, and the two disagreed on
            // screen: "4 updates" over a list of three.
            const seen = new Set();
            const out = [];
            for (const pkg of raw) {
                const key = store.keyFor(pkg);
                if (seen.has(key))
                    continue;
                seen.add(key);
                if (!Backend.replaying && Backend.stagedActivation && key.indexOf("system/") === 0) {
                    const change = Backend.pendingChange(store.stripArch(pkg.name));
                    if (change && (change.action === "remove" || Backend.stagedVersion(change, pkg.toVersion)))
                        continue;
                } else if (!Backend.replaying && _justUpdated(key, pkg.toVersion)) {
                    continue;
                }
                out.push(pkg);
            }
            return out;
        }

        // ── What the last run just installed ────────────────────────────────────
        // A list shown after a run must not offer again what that run has just
        // installed. The refresh before a transaction and the check after it are
        // meant to see to that, but the check is the daemon's, and the daemon can
        // answer from what it knew before the run — then a row that the run
        // reported as done, and that verification confirmed, came straight back
        // as pending. So every list here also leaves out what the last run did,
        // as a safety net under the check rather than instead of it.
        //
        // key -> {to: target version, at: ms}. With a target version only that
        // version is hidden: a newer one released since is a real update. A row
        // that never named one (a Flatpak's is often "?") is hidden until a check
        // that finished after the run, and succeeded, has had its say — a fixed
        // quarter of an hour let it come back while the daemon still answered
        // from before. An entry goes once such a check no longer reports it, or
        // after a day; it is persisted, because the DMS pass restarts the shell
        // and with it this plugin.
        readonly property var _succeeded: Backend.replaying ? ({}) : (pluginData.justUpdated || {})
        readonly property int _succeededMs: 24 * 3600 * 1000

        function _justUpdated(key, toVersion) {
            const entry = _succeeded[key];
            if (!entry)
                return false;
            const noEpoch = v => String(v || "").replace(/^\d+:/, "");
            const want = noEpoch(entry.to);
            const offered = noEpoch(toVersion);
            if (want === "" || offered === "" || offered === "?")
                return (SystemUpdateService.lastCheckUnix || 0) * 1000 <= (entry.at || 0) || SystemUpdateService.hasError;
            return want === offered;
        }

        function _rememberSucceeded() {
            const done = [];
            for (const item of engine.runItems || []) {
                const state = engine.itemStates[item.key];
                if (state && state.status === "done" && !state.staged && !state.nothingToDo)
                    done.push({
                        key: item.key,
                        to: (item.pkg && item.pkg.toVersion) || ""
                    });
            }
            _addSucceeded(done, Date.now());
        }

        // [{key, to}] that arrived, as of `at` (ms): the end of the run, or for a
        // run that ended in the shell's reload, the moment it handed over to it
        // Set when a run starts: whether it is a replay (see onRunningChanged)
        property bool _runIsReplay: false

        function _addSucceeded(done, at) {
            if (Backend.replaying || _runIsReplay || done.length === 0)
                return;
            const map = Object.assign({}, _succeeded);
            for (const item of done)
                map[item.key] = {
                    to: item.to || "",
                    at: at
                };
            _saveSucceeded(map);
        }

        // `present` holds the keys the daemon's latest list reports; null when
        // only expiry applies. A key is only dropped for being absent when that
        // list is from a check that started after the run — the stale answer is
        // exactly the one this exists for.
        function _pruneSucceeded(present) {
            const keys = Object.keys(_succeeded);
            if (keys.length === 0)
                return;
            const now = Date.now();
            const checkedMs = (SystemUpdateService.lastCheckUnix || 0) * 1000;
            const map = {};
            for (const key of keys) {
                const entry = _succeeded[key];
                if (now - (entry.at || 0) >= _succeededMs)
                    continue;
                const daemonKind = key.indexOf("system/") === 0 || key.indexOf("flatpak/") === 0;
                if (present && daemonKind && checkedMs > (entry.at || 0) && !present.has(key))
                    continue;
                map[key] = entry;
            }
            if (Object.keys(map).length !== keys.length)
                _saveSucceeded(map);
        }

        function _saveSucceeded(map) {
            PluginService.savePluginData("dankSoftwareDepot", "justUpdated", map);
        }

        Timer {
            interval: 60000
            repeat: true
            running: Object.keys(root._succeeded).length > 0
            onTriggered: root._pruneSucceeded(null)
        }

        // ── A list older than the last run ──────────────────────────────────────
        // Every run ends by asking the daemon for a forced check, and usually
        // that is the end of it. Not when the run updated the shell itself: the
        // daemon is restarted with it, and it keeps its list on disk. Killed in
        // the seconds between installing and clearing that list, it came back
        // with the list from before the run, and with it a check time from
        // before the run — real state, as far as anyone could tell, so nothing
        // asked again until the daily check. Twelve hours later "Update all"
        // ran the morning's updates a second time.
        //
        // So a list from a check older than the last run is stale by
        // definition, and gets a check of its own. Not at once: the run's own
        // check is usually on its way. And again a few times, because the daemon
        // ignores a refresh while it is still finishing an upgrade.
        readonly property bool _listOlderThanRun: !Backend.replaying && SystemUpdateService.lastCheckUnix > 0
            && SystemUpdateService.lastCheckUnix < lastUpdateUnix
        property int _staleChecks: 0

        on_ListOlderThanRunChanged: _staleChecks = 0

        Timer {
            interval: 15000
            repeat: true
            running: root._listOlderThanRun && !engine.running && root._staleChecks < 8
            onTriggered: {
                if (SystemUpdateService.isChecking || SystemUpdateService.isUpgrading)
                    return;
                root._staleChecks++;
                DMSService.sysupdateRefresh(true, null);
            }
        }

        // Held packages (dnf versionlock/excludes) never count as real updates
        readonly property var heldSystemKeys: {
            const keys = [];
            for (const pkg of pendingUpdates) {
                if (store.isHeld(pkg))
                    keys.push(store.keyFor(pkg));
            }
            return keys;
        }

        // Browsing native updates still needs the actual count. Only the
        // action button needs to know whether a run could do any work.
        readonly property bool canRunUpdates: Backend.nativeChanges !== false || effectiveCount > pendingUpdates.filter(p => p.repo !== "flatpak" && !store.isHeld(p)).length

        readonly property int effectiveCount: {
            let count = 0;
            for (const pkg of pendingUpdates) {
                if (!store.isHeld(pkg))
                    count++;
            }
            if (includeFirmware)
                count += (firmware.updates || []).length;
            count += (appimageUpdates || []).length;
            count += (pluginUpdates || []).length;
            count += (brewUpdates || []).length;
            count += (snapUpdates || []).length;
            return count;
        }

        FirmwareService {
            id: firmware
        }

        // Own app icon (Claude-designed), following the active light/dark theme
        readonly property url appIconSource: Qt.resolvedUrl("assets/icons/dux-software-depot-" + (Theme.isLightMode ? "light" : "dark") + ".svg")

        // DMS penguin logo from the running shell's assets (path changes per
        // version). Dux Shell 2.0 unpacks the shell under dms-shell/, older
        // versions under danklinux-shell/ — which can linger after an upgrade
        // until the next reboot, so the current name is asked first.
        //
        // Now the plugin carries the shell's icon itself: the shell's assets
        // moved with each rename (dms-shell, danklinux-shell, dfiles-shell),
        // and every move left the shell's packages without a picture. Also the
        // picture for the Dux projects that have none of their own.
        readonly property string dankLogoPath: Qt.resolvedUrl("assets/icons/dux-shell.svg").toString().replace("file://", "")

        // Icons the plugin carries for projects that install none
        // (assets/icons/projects/README.md says whose they are and on what
        // terms). The Hyprland logo is a trademark shown unaltered: it is never
        // tinted.
        function projectIcon(base) {
            if (/^niri$/.test(base))
                return Qt.resolvedUrl("assets/icons/projects/niri.svg").toString().replace("file://", "");
            if (/^hyprland$/.test(base))
                return Qt.resolvedUrl("assets/icons/projects/hyprland.svg").toString().replace("file://", "");
            if (/^(dms|dms-cli|quickshell|dux-.*)$/.test(base))
                return dankLogoPath;
            return "";
        }
        function iconTintable(base) {
            return base !== "hyprland";
        }

        // ── Update-size estimate (upper bound; flatpak sizes are full downloads)
        property var updateSizes: null
        readonly property string updateSizeText: {
            let total = (updateSizes && updateSizes.totalBytes > 0) ? updateSizes.totalBytes : 0;
            for (const ai of appimageUpdates || [])
                total += ai.size || 0;
            return total > 0 ? ("≤ " + engine.formatBytes(total)) : "";
        }

        Timer {
            id: sizesDebounce
            interval: 400
            onTriggered: root._refreshSizes()
        }

        function _refreshSizes() {
            const flatpaks = [];
            const rpms = [];
            for (const pkg of pendingUpdates) {
                if (store.isHeld(pkg))
                    continue;
                if (pkg.repo === "flatpak")
                    flatpaks.push(pkg.name);
                else
                    rpms.push(store.stripArch(pkg.name));
            }
            if (flatpaks.length === 0 && rpms.length === 0) {
                updateSizes = null;
                root._sizesFresh = true;
                return;
            }
            sizesProcess.command = [Backend.python, Qt.resolvedUrl("scripts/enrich.py").toString().replace("file://", ""), "--update-sizes", JSON.stringify({
                flatpak: flatpaks,
                rpm: rpms
            })];
            sizesProcess.running = true;
        }

        Process {
            id: sizesProcess

            onRunningChanged: if (!running) root._sizesFresh = true

            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        root.updateSizes = JSON.parse(text);
                    } catch (e) {
                        root.updateSizes = null;
                    }
                }
            }
        }

        // ── Holds outside the daemon's own list ─────────────────────────────────
        // A hold is a name in DMS's ignored list. The daemon reads that list for
        // the packages it reports, so a held rpm or Flatpak never reaches us; but
        // DMS plugins, Homebrew formulae and AppImages are found by us, not by the
        // daemon, and nothing removed the held ones. They stayed in their own
        // section beside the Held line, counted in the badge, and Update all
        // updated them (#30). Every list below is filtered here, once, so the
        // count, the rows and the run all agree.
        readonly property var heldNames: new Set(SettingsData.updaterIgnoredPackages || [])

        // ── Pending AppImage updates (GitHub releases via scripts/appimage.py) ──
        property var _appimageFound: []
        readonly property var appimageUpdates: _appimageFound.filter(u => !heldNames.has(u.id) && !_justUpdated("appimage/" + u.id, u.latest))

        // Answers from the script's cache unless an AppImage changed
        function refreshAppimageUpdates() {
            appimageCheckProcess.running = true;
        }

        Process {
            id: appimageCheckProcess
            command: [Backend.python, Qt.resolvedUrl("scripts/appimage.py").toString().replace("file://", ""), "--check-updates"]

            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        root._appimageFound = JSON.parse(text);
                    } catch (e) {
                        root._appimageFound = [];
                    }
                }
            }
        }

        // ── Homebrew ────────────────────────────────────────────────────────────
        // Brew sits beside the distribution's own package manager rather than
        // instead of it, so it is a kind of software here, like Flatpak and
        // AppImages — not a fourth entry in the dnf/apt/pacman list, which are
        // mutually exclusive and chosen by the machine.
        //
        // Absent on nearly every machine, and asking a program that is not there
        // costs a process start per check, so the answer to "is there a brew" is
        // remembered and the rest only runs when it is yes.
        property bool brewSupported: false
        property var _brewFound: []
        readonly property var brewUpdates: _brewFound.filter(f => !heldNames.has(f.name) && !_justUpdated("brew/" + f.name, f.toVersion))
        property var brewInstalled: []

        readonly property string brewScript: Qt.resolvedUrl("scripts/brew_helper.py").toString().replace("file://", "")

        function refreshBrew(refresh) {
            if (brewProcess.running)
                return;
            brewProcess.command = refresh ? [Backend.python, brewScript, "--state", "--refresh"]
                                          : [Backend.python, brewScript, "--state"];
            brewProcess.running = true;
        }

        Process {
            id: brewProcess

            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        const data = JSON.parse(text);
                        root.brewSupported = data.supported === true;
                        root.brewInstalled = data.installed || [];
                        // A pinned formula is brew's own word for held, and it
                        // means what held means here: leave this one alone
                        root._brewFound = (data.outdated || []).filter(row => row.pinned !== true).map(row => ({
                            name: row.name,
                            displayName: row.displayName || row.name,
                            repo: "brew",
                            fromVersion: row.fromVersion || "",
                            toVersion: row.toVersion || ""
                        }));
                    } catch (e) {
                        root.brewSupported = false;
                        root._brewFound = [];
                        root.brewInstalled = [];
                    }
                }
            }
        }

        // ── Snaps ───────────────────────────────────────────────────────────────
        // Another kind of software beside the distribution's own, read from
        // snapd's REST API by scripts/snap_helper.py. Asking the store what is
        // newer is snapd's work and its network round trip, so it runs with the
        // other checks rather than on a timer of its own; snapd refreshes snaps
        // by itself as well, so what is pending here is what it has not got to.
        //
        // Absent on most machines: one process that finds no socket and says so.
        property bool snapSupported: false
        property var _snapFound: []
        readonly property var snapUpdates: _snapFound.filter(s => !heldNames.has(s.name) && !_justUpdated("snap/" + s.name, s.toVersion))
        // Every installed snap, bases and snapd itself included; the Installed
        // tab shows only the applications
        property var snapInstalled: []

        readonly property string snapScript: Qt.resolvedUrl("scripts/snap_helper.py").toString().replace("file://", "")

        function refreshSnaps() {
            if (snapProcess.running)
                return;
            snapProcess.command = [Backend.python, snapScript, "--state"];
            snapProcess.running = true;
        }

        Process {
            id: snapProcess

            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        const data = JSON.parse(text);
                        root.snapSupported = data.supported === true;
                        root.snapInstalled = data.installed || [];
                        // A snap held in snapd (`snap refresh --hold`) is held
                        // here too: snapd would refuse to refresh it anyway
                        root._snapFound = (data.outdated || []).filter(row => row.held !== true).map(row => ({
                            name: row.name,
                            displayName: row.displayName || row.name,
                            repo: "snap",
                            fromVersion: row.fromVersion || "",
                            toVersion: row.toVersion || "",
                            size: row.downloadSize || 0,
                            icon: row.icon || ""
                        }));
                    } catch (e) {
                        root.snapSupported = false;
                        root._snapFound = [];
                        root.snapInstalled = [];
                    }
                }
            }
        }

        // ── DMS plugin updates ──────────────────────────────────────────────────
        // The daemon already works out which installed plugins the registry has a
        // newer build of — the same `hasUpdate` flag Settings → Plugins counts its
        // "Available Updates" from. A software centre that reports on four kinds
        // of software and stays quiet about the fifth, which is sitting in the
        // same shell it is running in, is being arbitrary about it.
        //
        // Answering it needs daemon API 8; older ones do not carry the flag, and a
        // missing flag would read as "nothing to update" rather than as "cannot
        // say", so the whole section stays away instead.
        readonly property bool pluginUpdatesSupported: DMSService.dmsAvailable && DMSService.apiVersion >= 8

        readonly property var pluginUpdates: {
            const out = [];
            if (selfUpdateItem)
                out.push(selfUpdateItem);
            if (!pluginUpdatesSupported)
                return out;
            for (const plugin of (DMSService.installedPlugins || [])) {
                if (plugin.hasUpdate !== true)
                    continue;
                const id = plugin.id || plugin.name || "";
                // Ourselves, deliberately: this plugin already offers its own
                // update from its own release notes, and replacing the code that
                // is running the transaction, during the transaction, is the one
                // case the DMS packages get a separate final pass for.
                if (id === "" || id === "dankSoftwareDepot")
                    continue;
                if (heldNames.has(id))
                    continue;
                const manifest = (PluginService.availablePlugins || {})[id] || {};
                const pkg = {
                    name: id,
                    repo: "dmsplugin",
                    fromVersion: manifest.version || plugin.version || "",
                    // The daemon names the two commits, not a version; the new
                    // version comes from the plugin.json upstream once
                    // plugin_notes.py has read it
                    diffUrl: plugin.diffUrl || "",
                    path: plugin.path || ""
                };
                const notes = store.pluginNotes[store.pluginNotesKey(pkg)] || null;
                const toVersion = plugin.latestVersion || plugin.newVersion || (notes && notes.toVersion !== pkg.fromVersion ? (notes.toVersion || "") : "");
                if (_justUpdated("plugin/" + id, toVersion))
                    continue;
                out.push({
                    name: id,
                    displayName: plugin.name || manifest.name || id,
                    repo: "dmsplugin",
                    fromVersion: pkg.fromVersion,
                    toVersion: toVersion,
                    diffUrl: pkg.diffUrl,
                    path: pkg.path,
                    // A plugin's manifest names a Material Symbols glyph rather
                    // than shipping an image, so its "icon" is a word. Ours says
                    // deployed_code_update; Quick Capture's says screenshot_region
                    icon: manifest.icon || plugin.icon || ""
                });
            }
            return out;
        }

        // ── This plugin's own update, as one of the updates ─────────────────
        // The window's check finds it (and never on a development install, or
        // for a release this shell cannot load). It travels with the run: a
        // tile like any other, installed once the run is written down, and the
        // shell restarted so no part of the old version keeps running.
        // Settings › "Update Dux Software Depot with the other updates" off
        // leaves it to the offer in the window, as before.
        readonly property bool selfUpdateWithRun: pluginData.selfUpdateWithRun !== false
        readonly property var selfUpdateItem: {
            if (!selfUpdateWithRun || engine.handlesSelfUpdate !== true)
                return null;
            const version = updaterWindow ? (updaterWindow.selfUpdateVersion || "") : "";
            if (version === "")
                return null;
            // The daemon's compare link, where it has one, gives the tile the
            // release notes the other plugins get
            let daemon = null;
            if (pluginUpdatesSupported)
                daemon = (DMSService.installedPlugins || []).find(p => (p.id || p.name) === "dankSoftwareDepot") || null;
            return {
                name: "dankSoftwareDepot",
                displayName: "Dux Software Depot",
                repo: "dmsplugin",
                fromVersion: updaterWindow.selfUpdateLocalVersion || "",
                toVersion: version,
                diffUrl: daemon ? (daemon.diffUrl || "") : "",
                path: daemon ? (daemon.path || "") : "",
                icon: "deployed_code_update",
                self: true
            };
        }

        function _startSelfUpdate() {
            // The version running now is the one the next start says what is
            // new since
            if (typeof updaterWindow.rememberSeenVersion === "function")
                updaterWindow.rememberSeenVersion();
            PluginService.savePluginData("dankSoftwareDepot", "reopenAfterShellRestart", updaterWindow.visible ? Date.now() : 0);
            // Detached, so it outlives the shell it restarts. A failure says
            // so, and the next check offers the update again.
            Qt.callLater(() => Quickshell.execDetached(["sh", "-c", "if dms plugins update dankSoftwareDepot; then dms restart; else dms notify -a 'Dux Software Depot' \"$1\" \"$2\"; fi", "self-update", Tr.t("The plugin was not updated"), Tr.t("It is offered again at the next check.")]));
        }

        function refreshPluginUpdates() {
            if (pluginUpdatesSupported)
                DMSService.listInstalled();
        }

        // Asked ahead of the popup, so the card can show the version it goes to;
        // a handful of plugins at most, and each answer is kept for a day. Also
        // from Component.onCompleted: after a reload the daemon's list is there
        // already, and a binding's first value emits no change.
        function _prefetchPluginNotes() {
            for (const plugin of pluginUpdates)
                store.fetchPluginNotes(plugin);
        }

        onPluginUpdatesChanged: _prefetchPluginNotes()

        // ── AppStream search index, warmed out of sight ─────────────────────────
        // The index is a cache keyed by the catalogs' fingerprint, and everything
        // that reads AppStream waits on it: the Install tab, and the details popup
        // for any app. Rebuilding it takes seconds, and it goes stale exactly when
        // appstream-data comes down with an update — so the bill would otherwise
        // arrive with the next popup, as a spinner. Warming it costs nothing when
        // it is still valid.
        Process {
            id: warmIndexProcess
            command: [Backend.python, Qt.resolvedUrl("scripts/enrich.py").toString().replace("file://", ""), "--warm-index"]
        }

        function _warmSearchIndex() {
            if (!warmIndexProcess.running)
                warmIndexProcess.running = true;
        }

        Timer {
            // Late enough that a shell start is not competing with XML parsing
            interval: 20000
            running: true
            repeat: false
            onTriggered: root._warmSearchIndex()
        }

        // ── End-of-life components (flatpak refs the remote stopped maintaining)
        property var eolRefs: []

        function refreshEol() {
            eolProcess.running = true;
        }

        Process {
            id: eolProcess
            command: [Backend.python, Qt.resolvedUrl("scripts/flatpak_helper.py").toString().replace("file://", ""), "eol"]

            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        root.eolRefs = JSON.parse(text);
                    } catch (e) {
                        root.eolRefs = [];
                    }
                }
            }
        }

        // ── Newer Fedora release available? (Bodhi, cached daily)
        property var distroUpgrade: null

        // …and going there: plan, background download, restart. Kept here, not
        // in the window, so a download outlives the window that started it.
        readonly property alias fedoraUpgrade: fedoraUpgradeState

        FedoraUpgradeJob {
            id: fedoraUpgradeState
            target: root.distroUpgrade && root.distroUpgrade.available === true ? (root.distroUpgrade.latest || 0) : 0
            // Three gigabytes take a while, and the window is likely closed by
            // the time they are in
            onDownloaded: releasever => root.notify(Tr.t("Fedora %1 is ready to install").arg(releasever), Tr.t("Restart from Dux Software Depot to upgrade."))
        }

        Process {
            id: distroProcess
            command: [Backend.python, Qt.resolvedUrl("scripts/enrich.py").toString().replace("file://", ""), "--distro-upgrade"]

            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        root.distroUpgrade = JSON.parse(text);
                    } catch (e) {
                    }
                }
            }
        }

        Timer {
            interval: 4000
            running: true
            onTriggered: {
                eolProcess.running = true;
                distroProcess.running = true;
                appimageCheckProcess.running = true;
                root.refreshCleanup();
            }
        }

        // How the window opens: "auto" (the compositor decides), "floating", "tiled"
        readonly property string windowMode: pluginData.windowMode || "auto"

        // ── Automatic updates: off | notify | auto (auto-install flatpaks) ──────
        // A fresh install starts at "notify": finding updates and saying nothing
        // is the one behaviour nobody asks for. An explicit "off" is stored and
        // kept.
        readonly property string autoUpdateMode: pluginData.autoUpdateMode || "notify"
        property int _lastNotifiedCount: 0

        // One desktop notification, from the two places that have something to
        // announce. Clicking the body (action "default") or the Open button opens
        // the window: dms notify --action waits and prints the chosen action, and
        // the detached shell turns that into the plugin's own IPC call. dms
        // notify rather than notify-send, which needs libnotify: the shell is
        // there by definition, and from 2.0 on it takes the same flags (#34).
        // ── Updated in place, shell not restarted yet
        //
        // The shell updates the plugin while it runs, and until it restarts,
        // only this file is new: the window, the engine, the stores and the
        // singletons are the versions it started with, while the helper scripts
        // are already the new ones. Mostly that goes unnoticed; sometimes new
        // code asks old code for something it does not have yet, and gets
        // undefined without a word. So say so, and offer the restart.
        //
        // Backend (a singleton, kept until the restart) holds the version the
        // session started with; plugin.json on disk holds the installed one.
        // Watched, because an update the shell does not reload the plugin for
        // still swaps the scripts. A Backend without sessionVersion is one from
        // before 1.8.3, so it is older than this file by definition.
        //
        // Mind the singletons in this file: in that mixed session they are the
        // old ones, so nothing here may depend on what they gained since.
        property string installedVersion: ""

        FileView {
            path: Qt.resolvedUrl("plugin.json")
            watchChanges: true
            onFileChanged: reload()

            onLoaded: {
                try {
                    root.installedVersion = JSON.parse(text()).version || "";
                } catch (e) {}
            }
        }

        readonly property bool shellRestartNeeded: {
            const session = Backend.sessionVersion;
            if (session === undefined)
                return true;
            return session !== "" && installedVersion !== "" && session !== installedVersion;
        }
        // A restart ends whatever runs inside the shell: an update run, or the
        // Fedora upgrade's download
        readonly property bool shellRestartBlocked: engine.phase !== "idle" || (fedoraUpgrade && fedoraUpgrade.phase === "downloading")
        property bool _shellRestartNotified: false

        function restartShell() {
            if (!shellRestartBlocked)
                Quickshell.execDetached(["dms", "restart"]);
        }

        function _announceShellRestart() {
            if (!shellRestartNeeded || _shellRestartNotified)
                return;
            _shellRestartNotified = true;
            notify(Tr.t("Restart the shell to finish the update"), Tr.t("Until then, part of the plugin still runs the previous version."), "restart");
        }

        // (also called from Component.onCompleted, further down)
        onShellRestartNeededChanged: _announceShellRestart()

        function notify(summary, body, onClick) {
            const iconFile = Qt.resolvedUrl("assets/icons/dux-software-depot-" + (Theme.isLightMode ? "light" : "dark") + ".svg").toString().replace("file://", "");
            // One action, not two: `default` is what a click on the body triggers,
            // and naming a second one only added a duplicate button next to it.
            // The body line is optional — an empty argument would draw an empty
            // line, so the two shapes are separate calls.
            // A click opens the window, or with onClick "restart", restarts the
            // shell
            const restart = onClick === "restart";
            Quickshell.execDetached(["sh", "-c", "if [ -n \"$4\" ]; then chosen=$(dms notify -a 'Dux Software Depot' -i \"$1\" -A default=\"$2\" \"$3\" \"$4\"); else chosen=$(dms notify -a 'Dux Software Depot' -i \"$1\" -A default=\"$2\" \"$3\"); fi; [ -n \"$chosen\" ] || exit 0; if [ \"$5\" = restart ]; then dms restart; else dms ipc call dankSoftwareDepot open; fi", "notify", iconFile, restart ? Tr.t("Restart shell") : Tr.t("Open"), summary, body || "", restart ? "restart" : ""]);
        }

        // A new version of the plugin deserves the same courtesy as new packages:
        // the banner is only seen by someone who happens to open the window.
        // Announced once per version — the check runs at every shell start, and a
        // notification repeated on every restart is a notification switched off.
        function notifyPluginUpdate(version, releases) {
            if (version === "" || autoUpdateMode === "off")
                return;
            if ((pluginData.selfUpdateNotifiedVersion || "") === version)
                return;
            PluginService.savePluginData("dankSoftwareDepot", "selfUpdateNotifiedVersion", version);
            // The notification already carries the app's name and icon above the
            // text; repeating it in the summary only spent the width the summary
            // has, and it has little
            notify(Tr.t("Version %1 is available").arg(version), releases > 1 ? Tr.t("%1 releases since yours").arg(releases) : "");
        }

        function _afterCheck() {
            // A check that lands while a run is still going, or in the seconds
            // after it, is looking at the list the run is in the middle of
            // emptying — including the packages it just installed. Announcing
            // those as new updates is how a finished run could end with "3 updates
            // available" and a list that is empty a moment later.
            //
            // Bounded by time rather than by the result panel: a failed run stays
            // on screen until someone dismisses it, and that must not be a reason
            // to stop reporting updates for the rest of the day.
            if (engine.running || engine.phase === "verifying" || SystemUpdateService.isUpgrading)
                return;
            if (Date.now() < _quietNotificationsUntil)
                return;
            const count = effectiveCount;
            if (count === 0) {
                _lastNotifiedCount = 0;
                return;
            }
            if (autoUpdateMode === "off")
                return;
            if (count !== _lastNotifiedCount) {
                _lastNotifiedCount = count;
                notify((count === 1 ? Tr.t("%1 update available") : Tr.t("%1 updates available")).arg(count));
            }
            if (autoUpdateMode === "auto" && !engine.running && !SystemUpdateService.isUpgrading) {
                const hasFlatpaks = root.pendingUpdates.some(pkg => pkg.repo === "flatpak");
                if (hasFlatpaks)
                    engine.start({
                        dnf: false,
                        firmware: false
                    });
            }
        }

        // The bootstrap installs — the package-manager bindings, the AppStream
        // catalog — go around the transaction helper by design, and so around
        // everything that would have logged them. This is where they land instead.
        Connections {
            target: Backend

            function onRequirementInstalled(pkg, ok, detail) {
                if (!actionLog)
                    return;
                const label = {
                    key: ok ? "Installed %1" : "Could not install %1",
                    args: [pkg]
                };
                actionLog.record(ok ? "install" : "install-failed", actionLog.titleOf({
                    label: label
                }), [
                    {
                        name: pkg,
                        id: pkg,
                        repo: "system",
                        from: "",
                        to: "",
                        source: "System",
                        status: ok ? "done" : "error",
                        reason: ok ? "" : detail,
                        error: ok ? "" : detail
                    }
                ], 0, label);
            }
        }

        // From a popout's dashboard: the window, on a story's detail sheet
        // ("" the dashboard itself). A window from before openRunStory just opens.
        function openRunStory(storyId) {
            updaterWindow.activate();
            if (typeof updaterWindow.openRunStory === "function")
                updaterWindow.openRunStory(storyId);
        }

        Connections {
            target: SystemUpdateService

            function onIsCheckingChanged() {
                // Piggy-back a firmware check on every daemon check
                if (!SystemUpdateService.isChecking && root.includeFirmware)
                    firmware.check();
                if (!SystemUpdateService.isChecking) {
                    appimageCheckProcess.running = true;
                    // And the plugins, for the same reason: one check answers for
                    // every kind of software this window reports on
                    root.refreshPluginUpdates();
                    // Brew's own index is refreshed at most every six hours; the
                    // helper decides, because `brew update` is a git fetch and a
                    // check is not the place to spend one
                    root.refreshBrew(true);
                    root.refreshSnaps();
                    Qt.callLater(() => root._afterCheck());
                }
            }
        }

        Ref {
            service: SystemUpdateService
        }

        MetadataStore {
            id: store
            persistedHeldMap: pluginData.heldPackages || ({})

            onEnriched: {
                // Persist the held map so held packages are known before the
                // async enrichment of the next check/session completes
                const current = store.currentHeldMap();
                if (JSON.stringify(current) !== JSON.stringify(pluginData.heldPackages || {}))
                    PluginService.savePluginData("dankSoftwareDepot", "heldPackages", current);
            }
        }

        readonly property int lastUpdateUnix: pluginData.lastUpdateUnix || 0

        // ── The run in the island ───────────────────────────────────────────────
        // DMS 2.2's island shows live activities from plugins. A run is one:
        // while it goes, its phase and progress; when it ends, how it went and,
        // when the run asks for it, the restart. It stays visible where the
        // popout cannot, such as behind the password prompt (#57).
        //
        // Looked up by name: a shell before 2.2 has no IslandActivityService,
        // and there this does nothing. Only the core publishes, so one run is
        // one activity however many bars show the widget (#58).
        readonly property string _islandSource: "dankSoftwareDepot"
        readonly property var _island: typeof IslandActivityService !== "undefined" ? IslandActivityService : null
        readonly property bool islandWanted: pluginData.islandActivity !== false
        readonly property bool _runActive: engine.running || engine.phase === "verifying"
        // "run" while the run is shown, "result" once its outcome is published
        property string _islandShows: ""
        readonly property int _islandResultMs: 15000

        // The island keeps the outcome as long as it likes: its countdown
        // pauses while a notification has the island. So it is asked, not timed.
        function _islandHasEntry() {
            return !!_island && (_island.entries || []).some(entry => entry.source === _islandSource && entry.id === "run");
        }

        function _islandRemove() {
            if (_island && _islandShows !== "")
                _island.remove(_islandSource, "run");
            _islandShows = "";
        }

        function _islandRunPayload() {
            const detail = engine.progressDetail || engine.currentItem || "";
            const fraction = Math.max(0, Math.min(1, engine.overallFraction || 0));
            return {
                title: engine.phaseLabel || Tr.t("Preparing update…"),
                subtitle: detail,
                value: Math.round(fraction * 100) + "%",
                progress: fraction,
                // What a shell without our renderer shows; ours draws the mark
                icon: "deployed_code_update",
                iconAnimation: "pulse",
                persistent: true,
                actions: [
                    {
                        id: "open",
                        label: Tr.t("Details")
                    }
                ]
            };
        }

        function _islandResultPayload() {
            const failed = engine.phase === "failed";
            const issues = failed || engine.failedCount > 0;
            let subtitle = engine.failedCount > 0 ? Tr.t("%1 updated · %2 failed").arg(engine.completedCount).arg(engine.failedCount) : Tr.t("%1 updated").arg(engine.completedCount);
            const actions = [];
            if (rebootRecommended && !rebootBlocked && engine.completedCount > 0) {
                subtitle += " · " + (Backend.snapshotNotice || Tr.t("Restart the computer to finish."));
                actions.push({
                    id: "restart",
                    label: confirmReboot ? Tr.t("Confirm restart?") : Tr.t("Restart now"),
                    role: "primary"
                });
            }
            actions.push({
                id: "open",
                label: Tr.t("Details")
            });
            return {
                title: engine.phaseLabel,
                subtitle: subtitle,
                icon: failed ? "error" : (issues ? "warning" : "check_circle"),
                severity: failed ? "error" : (issues ? "warning" : ""),
                duration: _islandResultMs,
                actions: actions
            };
        }

        function _islandUpdate() {
            if (!_island)
                return;
            if (!islandWanted) {
                _islandRemove();
                return;
            }
            if (_runActive) {
                _islandShows = "run";
                _island.publish(_islandSource, "run", _islandRunPayload());
                return;
            }
            const ended = engine.phase === "done" || engine.phase === "failed" || engine.phase === "cancelled";
            if (_islandShows === "run" && ended) {
                _islandShows = "result";
                _island.publish(_islandSource, "run", _islandResultPayload());
                return;
            }
            // The outcome changed while it is up: the restart became known, or
            // its button now asks to confirm
            if (_islandShows === "result" && ended && _islandHasEntry()) {
                // Only where it is still up: a screen that has already shown it
                // should not show it again for a changed button
                _island.publish(_islandSource, "run", Object.assign(_islandResultPayload(), {
                    announce: false
                }));
                return;
            }
            if (_islandShows === "run")
                _islandRemove();
        }

        function _islandSoon() {
            if (!islandPublish.running)
                islandPublish.start();
        }

        onIslandWantedChanged: _islandUpdate()
        onRebootRecommendedChanged: _islandSoon()
        onConfirmRebootChanged: {
            if (_islandShows === "result")
                _islandSoon();
        }

        // Progress changes many times a second; the island needs a few
        Timer {
            id: islandPublish
            interval: 400
            onTriggered: root._islandUpdate()
        }

        Connections {
            target: engine
            function onRunningChanged() {
                root._islandSoon();
            }
            function onPhaseChanged() {
                root._islandSoon();
            }
            function onOverallFractionChanged() {
                root._islandSoon();
            }
            function onCurrentItemChanged() {
                root._islandSoon();
            }
            function onProgressDetailChanged() {
                root._islandSoon();
            }
        }

        Connections {
            target: root._island
            ignoreUnknownSignals: true
            function onActionInvoked(source, id, action) {
                if (source !== root._islandSource || id !== "run")
                    return;
                if (action === "open") {
                    updaterWindow.activate();
                    updaterWindow.openTab(0);
                } else if (action === "restart") {
                    root.requestReboot();
                }
            }
        }

        // ── How the island draws it ─────────────────────────────────────────────
        // The island's own face, with two things of ours: the app's mark in
        // motion while the run goes, and the wavy progress line the Install tab
        // and the run dashboard use. The Loader that hosts each Component
        // carries the activity and the island's state; the item reaches it as
        // its parent.
        Component {
            id: islandIconComponent

            Item {
                id: islandIcon

                readonly property Item host: parent
                readonly property var activity: host ? host.activity : null
                readonly property bool running: !!activity && activity.progress >= 0

                anchors.fill: parent

                IslandMark {
                    anchors.centerIn: parent
                    visible: islandIcon.running
                    width: islandIcon.host ? islandIcon.host.iconSize : 20
                    height: width
                    moving: visible && !!islandIcon.host && islandIcon.host.motionEnabled
                }

                DIcon {
                    anchors.centerIn: parent
                    visible: !islandIcon.running
                    name: islandIcon.activity ? islandIcon.activity.icon : "check_circle"
                    size: islandIcon.host ? islandIcon.host.iconSize : 20
                    color: islandIcon.host ? islandIcon.host.foreground : Theme.surfaceText
                    filled: true
                }
            }
        }

        Component {
            id: islandExpandedComponent

            Item {
                id: face

                readonly property Item host: parent
                readonly property var activity: host ? host.activity : null
                readonly property color fg: host ? host.foreground : Theme.surfaceText
                readonly property real inset: host ? host.contentInset : Theme.spacingL
                readonly property bool running: !!activity && activity.progress >= 0

                implicitWidth: host && host.controller ? host.controller.mediaCompactMaxLength : 360
                implicitHeight: faceColumn.implicitHeight + inset * 2

                ColumnLayout {
                    id: faceColumn

                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: face.inset
                    spacing: Theme.spacingM

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingM

                        Item {
                            Layout.preferredWidth: Theme.iconSizeLarge
                            Layout.preferredHeight: Theme.iconSizeLarge

                            IslandMark {
                                anchors.centerIn: parent
                                visible: face.running
                                width: Theme.iconSizeLarge - Theme.spacingXS
                                height: width
                                moving: visible && !!face.host && face.host.motionEnabled
                            }

                            DIcon {
                                anchors.centerIn: parent
                                visible: !face.running
                                name: face.activity ? face.activity.icon : "check_circle"
                                size: Theme.iconSizeMedium
                                color: face.activity && face.activity.severity === "error" ? Theme.error : (face.activity && face.activity.severity === "warning" ? Theme.warning : face.fg)
                                filled: true
                            }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spacingXXS

                            StyledText {
                                Layout.fillWidth: true
                                text: face.activity ? face.activity.title : ""
                                textFormat: Text.PlainText
                                color: face.fg
                                font.pixelSize: Theme.fontSizeMedium
                                font.weight: Theme.fontWeightMedium
                                elide: Text.ElideRight
                            }

                            StyledText {
                                Layout.fillWidth: true
                                visible: text !== ""
                                text: face.activity ? face.activity.subtitle : ""
                                textFormat: Text.PlainText
                                color: face.fg
                                opacity: 0.75
                                font.pixelSize: Theme.fontSizeSmall
                                wrapMode: Text.Wrap
                                maximumLineCount: 2
                                elide: Text.ElideRight
                            }
                        }

                        DActionButton {
                            Layout.alignment: Qt.AlignVCenter
                            iconName: "close"
                            iconColor: face.fg
                            onClicked: {
                                if (face.host)
                                    face.host.close();
                            }
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        visible: face.running
                        spacing: Theme.spacingM

                        M3WaveProgress {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 18
                            value: face.activity ? Math.max(0, face.activity.progress) : 0
                            isPlaying: visible && !!face.host && face.host.motionEnabled
                            trackColor: Theme.withAlpha(face.fg, 0.2)
                        }

                        StyledText {
                            text: face.activity ? face.activity.value : ""
                            color: face.fg
                            font.pixelSize: Theme.fontSizeMedium
                            font.weight: Theme.fontWeightMedium
                        }
                    }

                    Flow {
                        id: faceActions

                        Layout.fillWidth: true
                        visible: !!face.activity && face.activity.actions.length > 0
                        spacing: Theme.spacingS

                        Repeater {
                            model: face.activity ? face.activity.actions : []

                            DButton {
                                required property var modelData

                                buttonHeight: face.host ? face.host.actionHeight : 32
                                enabled: modelData.enabled !== false && !modelData.pending
                                backgroundColor: modelData.role === "primary" ? Theme.primary : Theme.withAlpha(face.fg, 0.12)
                                textColor: modelData.role === "primary" ? Theme.onPrimary : face.fg
                                text: modelData.label
                                onClicked: {
                                    if (root._island && face.activity)
                                        root._island.invoke(face.activity.source, face.activity.id, modelData.id);
                                }
                            }
                        }
                    }
                }
            }
        }

        function _islandRegister() {
            if (_island && typeof _island.registerRenderer === "function")
                _island.registerRenderer(_islandSource, null, islandExpandedComponent, islandIconComponent);
        }

        // Only this core's own: after a reload the new core may have
        // registered already
        function _islandUnregister() {
            if (!_island || typeof _island.registerRenderer !== "function")
                return;
            const current = (_island.renderers || {})[_islandSource];
            if (current && current.expanded === islandExpandedComponent)
                _island.registerRenderer(_islandSource, null, null, null);
        }

        // ── Reboot recommendation ───────────────────────────────────────────────
        // Set when a run updated core system components (kernel/systemd/glibc/…)
        // or firmware; cleared automatically after a reboot (boot id changes).
        property string _bootId: ""
        // Set while the README's screenshots are made (ScreenshotDirector.qml):
        // this machine's own restart notice stays out of them, and the pill
        // opens the popout whatever a click on it is set to do
        property bool staged: false
        // The popout's content, while there is one, for those same screenshots
        property var popoutItem: null
        property string dismissedSnapshot: ""
        readonly property bool rebootRecommended: {
            if (staged)
                return false;
            if ((Backend.hasPendingSnapshot && dismissedSnapshot !== Backend.pendingSnapshot.default) || Backend.liveRebootNeeded)
                return true;
            const flag = pluginData.rebootFlag;
            return !!(flag && flag.recommended && _bootId !== "" && flag.bootId === _bootId);
        }
        // A snapshot can be ready before the Flatpak or firmware pass ends.
        // Guard the action itself as well as the buttons: the island can
        // still deliver an action from a previous run.
        readonly property bool rebootBlocked: _runActive || engine.deferred || engine.systemPassRunning || updaterWindow.packageMutationBusy
            || cleanupBusy !== "" || Backend.installingRequirement !== "" || Backend.replaying || staged
        property bool confirmReboot: false
        onRebootBlockedChanged: {
            if (rebootBlocked)
                confirmReboot = false;
            _islandSoon();
        }

        readonly property var _rebootPackagePattern: Backend.rebootPackagePattern

        Process {
            id: bootIdProcess
            command: ["cat", "/proc/sys/kernel/random/boot_id"]
            running: true

            stdout: StdioCollector {
                onStreamFinished: root._bootId = text.trim()
            }
        }

        function _evaluateReboot() {
            // An AppImage or a plugin has a name too, but neither is a
            // package the system runs on.
            let needed = false;
            for (const item of engine.runItems || []) {
                const state = engine.itemStates[item.key];
                if (!state || state.status !== "done")
                    continue;
                if (item.pkg.repo === "firmware") {
                    needed = true;
                } else if (item.key.startsWith("system/") && !state.nothingToDo && _rebootPackagePattern.test(store.stripArch(item.pkg.name))) {
                    needed = true;
                }
            }
            if (needed && _bootId !== "") {
                PluginService.savePluginData("dankSoftwareDepot", "rebootFlag", {
                    bootId: _bootId,
                    recommended: true
                });
            }
        }

        // A transaction that only exists in the next deployment. On an atomic
        // system that is every install and every removal, so the tabs say so
        // rather than each inventing its own way to explain it.
        function noteStagedChange() {
            Backend.refreshPending();
        }

        function dismissReboot() {
            dismissedSnapshot = Backend.pendingSnapshot.default || "";
            Backend.liveRebootNeeded = false;
            PluginService.savePluginData("dankSoftwareDepot", "rebootFlag", {});
            confirmReboot = false;
        }

        function requestReboot() {
            if (rebootBlocked)
                return;
            if (!confirmReboot) {
                confirmReboot = true;
                rebootConfirmTimer.restart();
                return;
            }
            Quickshell.execDetached(["systemctl", "reboot"]);
        }

        Timer {
            id: rebootConfirmTimer
            interval: 6000
            onTriggered: root.confirmReboot = false
        }

        // ── Check progress estimate ─────────────────────────────────────────────
        // The daemon reports no granular progress while refreshing, so we
        // estimate from the (cached, smoothed) duration of previous checks.
        readonly property int estCheckSecs: pluginData.checkDurationSecs || 45
        property real checkFraction: 0
        property int checkElapsedSecs: 0
        property double _checkStartMs: 0

        Timer {
            id: checkProgressTimer
            interval: 500
            repeat: true
            onTriggered: {
                const elapsed = (Date.now() - root._checkStartMs) / 1000;
                root.checkElapsedSecs = Math.floor(elapsed);
                root.checkFraction = Math.min(0.95, elapsed / Math.max(5, root.estCheckSecs));
            }
        }

        Connections {
            target: SystemUpdateService

            function onIsCheckingChanged() {
                if (SystemUpdateService.isChecking) {
                    root._checkStartMs = Date.now();
                    root.checkElapsedSecs = 0;
                    root.checkFraction = 0;
                    checkProgressTimer.start();
                } else {
                    checkProgressTimer.stop();
                    if (root._checkStartMs > 0) {
                        const duration = (Date.now() - root._checkStartMs) / 1000;
                        if (duration > 3)
                            PluginService.savePluginData("dankSoftwareDepot", "checkDurationSecs", Math.round(0.7 * root.estCheckSecs + 0.3 * duration));
                        root._checkStartMs = 0;
                    }
                    root.checkFraction = 0;
                }
            }
        }

        function formatAgo(unix) {
            if (!unix)
                return "";
            const delta = Math.max(0, Math.floor(Date.now() / 1000) - unix);
            if (delta < 90)
                return Tr.t("just now");
            if (delta < 3600)
                return Tr.t("%1m ago").arg(Math.round(delta / 60));
            if (delta < 86400)
                return Tr.t("%1h ago").arg(Math.round(delta / 3600));
            return Tr.t("%1d ago").arg(Math.round(delta / 86400));
        }

        ActionLog {
            id: actionLog
        }

        readonly property var actionLogger: actionLog

        // ── Shell-pass log survival ─────────────────────────────────────────────
        // Updating dms/quickshell could reload the shell before the run wrote its
        // log entry: older shells reload when their QML changes on disk, and a
        // shell restarted by hand mid-run does the same (the per-app dms route
        // has no completion hook at all). The restart this file does itself
        // waits for the entry; see _restartAfterShellPass.
        // Stash the planned entry beforehand; the next start verifies against
        // the rpm database what actually arrived and writes the swallowed entry
        // with its original timestamp.
        function _stashShellRunLog(shellPkgs, doneItems) {
            PluginService.savePluginData("dankSoftwareDepot", "pendingShellRunLog", {
                ts: Math.floor(Date.now() / 1000),
                items: doneItems || [],
                shell: shellPkgs.map(pkg => ({
                    base: store.stripArch(pkg.name),
                    name: store.displayName(pkg),
                    from: pkg.fromVersion || "",
                    to: pkg.toVersion || ""
                }))
            });
        }

        function _stashFromEngine() {
            const shellPkgs = [];
            const doneItems = [];
            for (const ri of engine.runItems || []) {
                const base = store.stripArch(ri.pkg.name);
                const isShell = ri.pkg.repo !== "flatpak" && ri.pkg.repo !== "firmware" && ri.pkg.repo !== "appimage" && engine.shellPackagePattern.test(base);
                if (isShell) {
                    shellPkgs.push(ri.pkg);
                    continue;
                }
                const st = engine.itemStates[ri.key] || {};
                const isSystem = ri.pkg.repo !== "flatpak" && ri.pkg.repo !== "firmware" && ri.pkg.repo !== "appimage";
                const item = {
                    name: store.displayName(ri.pkg),
                    // The id the package is known by, so the log can lead back to
                    // it: the name above is for reading, not for looking up
                    id: ri.pkg.name || "",
                    repo: ri.pkg.repo || "",
                    from: ri.pkg.fromVersion || "",
                    to: ri.pkg.toVersion || "",
                    source: Ui.sourceName(ri.pkg.repo),
                    status: st.status || "",
                    reason: st.status === "error" ? (st.detail || "") : "",
                    error: engine.runErrorDetails[ri.key] || ""
                };
                // The shell pass runs after this snapshot is taken; a system row
                // that failed before it may still arrive. Carry the package name
                // so the replay can ask the package database instead of
                // preserving a verdict that the rest of the run has outrun.
                if (isSystem)
                    item.base = base;
                doneItems.push(item);
            }
            if (shellPkgs.length > 0)
                _stashShellRunLog(shellPkgs, doneItems);
        }

        // ── Reclaimable space ───────────────────────────────────────────────────
        // {unneeded: {count, bytes, names}, cache: {bytes}} — null until scanned
        property var cleanup: null
        property string cleanupBusy: ""   // "" | packages | cache

        function refreshCleanup() {
            if (cleanupScanProcess.running)
                return;
            cleanupScanProcess.command = Backend.cleanupScanCommand();
            cleanupScanProcess.running = true;
        }

        Process {
            id: cleanupScanProcess

            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        root.cleanup = JSON.parse(text);
                    } catch (e) {
                        root.cleanup = null;
                    }
                    if (root._pendingCleanupLog === "")
                        return;
                    const freed = root._cleanupBefore - root._cleanupTotal();
                    const title = root._pendingCleanupLog;
                    const label = root._pendingCleanupLabel;
                    const items = root._pendingCleanupItems;
                    root._pendingCleanupLog = "";
                    root._pendingCleanupLabel = null;
                    root._pendingCleanupItems = [];
                    if (freed > 0) {
                        const sized = label ? Object.assign({}, label, {
                            suffix: engine.formatBytes(freed)
                        }) : null;
                        actionLog.record("uninstall", title + " · " + engine.formatBytes(freed), items, 0, sized);
                    }
                }
            }
        }

        // Cleanups are logged by what they freed, not by whether the command
        // exited cleanly: `dnf clean packages` returns 0 with nothing to clean,
        // and an action log that reports emptying an empty cache is lying.
        property real _cleanupBefore: 0
        property string _pendingCleanupLog: ""
        property var _pendingCleanupLabel: null
        property var _pendingCleanupItems: []

        function _cleanupTotal() {
            if (!cleanup)
                return 0;
            return (cleanup.unneeded.bytes || 0) + (cleanup.cache.bytes || 0);
        }

        function removeUnneeded() {
            const names = (cleanup && cleanup.unneeded) ? cleanup.unneeded.names : [];
            if (names.length === 0 || cleanupBusy !== "")
                return;
            cleanupBusy = "packages";
            _cleanupBefore = _cleanupTotal();
            _pendingCleanupLog = Tr.t("Removed %1 unneeded packages").arg(names.length);
            _pendingCleanupLabel = {
                key: "Removed %1 unneeded packages",
                args: [names.length]
            };
            _pendingCleanupItems = names.map(n => ({
                        name: n,
                        from: "",
                        to: "",
                        source: "System",
                        status: "done"
                    }));
            cleanupProcess._input = "";
            cleanupProcess.stdinEnabled = false;
            cleanupProcess.command = Backend.helperCommand("remove", names);
            cleanupProcess.running = true;
        }

        function cleanCache() {
            if (cleanupBusy !== "")
                return;
            cleanupBusy = "cache";
            _cleanupBefore = _cleanupTotal();
            _pendingCleanupLog = Tr.t("Emptied the package cache");
            _pendingCleanupLabel = {
                key: "Emptied the package cache",
                args: []
            };
            _pendingCleanupItems = [];
            cleanupProcess._input = Backend.cleanCacheInput();
            cleanupProcess.stdinEnabled = cleanupProcess._input !== "";
            cleanupProcess.command = Backend.cleanCacheCommand();
            cleanupProcess.running = true;
        }

        Process {
            id: cleanupProcess

            // Answers for a command that asks before it acts (see
            // Backend.cleanCacheInput)
            property string _input: ""

            onStarted: {
                if (_input !== "")
                    write(_input);
            }
            onExited: (exitCode, exitStatus) => {
                root.cleanupBusy = "";
                if (exitCode !== 0)
                    root._pendingCleanupLog = "";
                // The rescan decides what actually happened
                root.refreshCleanup();
            }
        }

        // ── How long this usually takes here ────────────────────────────────────
        // Seconds per package, measured on this machine. Package counts vary far
        // more than per-package cost does, so the rate is what generalises — and
        // the median ignores the one run that hit a slow mirror.
        readonly property var runHistory: (pluginData.runHistory || [])

        function _recordRun(seconds, items) {
            if (items <= 0 || seconds <= 0)
                return;
            const history = runHistory.slice();
            history.push({
                seconds: seconds,
                items: items
            });
            // Ten runs is enough to be representative and few enough to follow a
            // machine that got faster
            PluginService.savePluginData("dankSoftwareDepot", "runHistory", history.slice(-10));
        }

        // Estimated seconds for a run of `items` packages, -1 when this machine
        // has not shown us enough yet
        function estimateRunSeconds(items) {
            const rates = runHistory.filter(r => r.items > 0).map(r => r.seconds / r.items).sort((a, b) => a - b);
            if (rates.length < 2 || items <= 0)
                return -1;
            const median = rates.length % 2 ? rates[(rates.length - 1) / 2] : (rates[rates.length / 2 - 1] + rates[rates.length / 2]) / 2;
            return Math.round(median * items);
        }

        // ── Update severity ─────────────────────────────────────────────────────
        // name -> {type, severity, ids}. Without this every update looks equally
        // urgent, which is another way of saying none of them do.
        property var advisories: ({})

        readonly property int securityCount: {
            let count = 0;
            for (const pkg of pendingUpdates) {
                const adv = advisories[store.stripArch(pkg.name)];
                if (adv && adv.type === "security")
                    count++;
            }
            return count;
        }

        // Of those, the ones that will not be installed because they are being
        // held. A count of security fixes is reassuring in the wrong direction if
        // some of them are never going to run.
        readonly property int heldSecurityCount: {
            let count = 0;
            for (const pkg of pendingUpdates) {
                const adv = advisories[store.stripArch(pkg.name)];
                if (adv && adv.type === "security" && store.isHeld(pkg))
                    count++;
            }
            return count;
        }

        Timer {
            id: advisoryDebounce
            interval: 400
            onTriggered: root._refreshAdvisories()
        }

        function _refreshAdvisories() {
            if (!Backend.hasAdvisories)
                return;
            // The list changed while the last one was being read: read again
            // when that is done, or its answer is for the old list
            if (advisoryProcess.running) {
                advisoryProcess.again = true;
                return;
            }
            const names = [];
            for (const pkg of pendingUpdates) {
                if (pkg.repo !== "flatpak" && pkg.repo !== "firmware" && pkg.repo !== "appimage")
                    names.push(store.stripArch(pkg.name));
            }
            if (names.length === 0) {
                advisories = {};
                root._advisoriesFresh = true;
                return;
            }
            advisoryProcess.command = Backend.advisoryCommand(names);
            advisoryProcess.running = true;
        }

        Process {
            id: advisoryProcess
            property bool again: false
            onRunningChanged: {
                if (running)
                    return;
                if (again) {
                    again = false;
                    root._refreshAdvisories();
                    return;
                }
                root._advisoriesFresh = true;
            }

            stdout: SplitParser {
                onRead: line => {
                    let event;
                    try {
                        event = JSON.parse(line);
                    } catch (e) {
                        return;
                    }
                    if (event.event === "advisories")
                        root.advisories = event.packages || ({});
                }
            }
        }

        // ── Failure reasons outlive the run panel ───────────────────────────────
        // A package that failed is still a pending update, so it comes back in
        // the list — but the reason lived only in the engine, which the shell
        // reload after a dms pass throws away. Exactly the runs where knowing
        // why matters most. Persist the failures and hand them back to the
        // engine at the next start, so the card keeps carrying its own story.
        function _saveFailures() {
            const failures = [];
            for (const ri of engine.runItems || []) {
                const state = engine.itemStates[ri.key] || {};
                if (state.status !== "error")
                    continue;
                failures.push({
                    key: ri.key,
                    name: ri.pkg.name || "",
                    to: ri.pkg.toVersion || "",
                    detail: state.detail || "",
                    error: engine.runErrorDetails[ri.key] || ""
                });
            }
            PluginService.savePluginData("dankSoftwareDepot", "lastRunFailures", failures.length > 0 ? {
                ts: Math.floor(Date.now() / 1000),
                items: failures
            } : {});
        }

        property bool _restoredFailures: false
        // Keys restored from a previous run — pruned once the package stops
        // being a pending update, never touched while a run is live
        property var _restoredKeys: []
        // key -> target version the run failed on, "" when it named none
        property var _restoredTargets: ({})
        // When the run that failed them ended, in seconds
        property double _restoredAt: 0
        // The checks a run asks for itself — the forced one at its end, and the
        // retries for a list older than the run — land within minutes. A
        // restored reason has to outlive those, or it would be gone by the time
        // the shell is back from the reload it was saved for. A check this long
        // after the run is a new question, and it gets to answer it.
        readonly property int _failureOutlivesChecksSec: 3600

        function _restoreFailures() {
            if (_restoredFailures || Object.keys(pluginData || {}).length === 0)
                return;
            _restoredFailures = true;
            const saved = pluginData.lastRunFailures;
            const items = (saved && saved.items) || [];
            if (items.length === 0)
                return;
            const states = Object.assign({}, engine.itemStates);
            const details = Object.assign({}, engine.runErrorDetails);
            const keys = [];
            const targets = {};
            for (const item of items) {
                states[item.key] = {
                    status: "error",
                    fraction: 0,
                    detail: item.detail || ""
                };
                if (item.error)
                    details[item.key] = item.error;
                keys.push(item.key);
                targets[item.key] = item.to || "";
            }
            engine.itemStates = states;
            engine.runErrorDetails = details;
            _restoredKeys = keys;
            _restoredTargets = targets;
            _restoredAt = saved.ts || 0;
        }

        // A restored failure is only true until the package is updated by
        // something else; once it is no longer pending, drop the verdict. Nor
        // does it outlast the situation it described: "no newer build" from a
        // mirror that was behind, kept while the package stayed pending, turned
        // two-day-old rows red that a run would by then have updated fine. So
        // it also goes when the list offers a different version than the one
        // that failed, or when a successful check well after the run has
        // listed the package again.
        function _pruneRestoredFailures() {
            if (_restoredKeys.length === 0 || engine.running || !_serviceHasState)
                return;
            const noEpoch = v => String(v || "").replace(/^\d+:/, "");
            const offered = {};
            for (const pkg of pendingUpdates || [])
                offered[store.keyFor(pkg)] = noEpoch(pkg.toVersion);
            const rechecked = !SystemUpdateService.hasError
                && (SystemUpdateService.lastCheckUnix || 0) - _restoredAt > _failureOutlivesChecksSec;
            const changed = key => {
                const failed = noEpoch(_restoredTargets[key]);
                const now = offered[key];
                return failed !== "" && now !== "" && now !== "?" && failed !== now;
            };
            // Only system and flatpak keys are answerable from this list;
            // firmware and AppImages have their own sources
            const stale = _restoredKeys.filter(key => (key.startsWith("system/") || key.startsWith("flatpak/"))
                && (!(key in offered) || rechecked || changed(key)));
            if (stale.length === 0)
                return;
            const states = Object.assign({}, engine.itemStates);
            const details = Object.assign({}, engine.runErrorDetails);
            for (const key of stale) {
                delete states[key];
                delete details[key];
            }
            engine.itemStates = states;
            engine.runErrorDetails = details;
            _restoredKeys = _restoredKeys.filter(key => stale.indexOf(key) < 0);
            if (_restoredKeys.length === 0)
                PluginService.savePluginData("dankSoftwareDepot", "lastRunFailures", {});
        }

        property bool _replayedPendingLog: false
        // Set between a run finishing and its verification answering
        property bool _logAwaitingVerification: false
        // Set when a run ends: the daemon's own list takes a check or two to
        // catch up with what just happened, and until it has, it is not news
        property double _quietNotificationsUntil: 0

        onPluginDataChanged: {
            _replayPendingRunLog();
            _restoreFailures();
            _reopenAfterShellRestart();
        }

        // ── Restarting the shell after its own update ───────────────────────────
        // The shell used to pick up its new version by itself: Quickshell reloads
        // when its QML changes on disk. Since dms carries its QML inside the
        // binary and runs it from a read-only copy under /run, an update changes
        // nothing the running shell can see, so it stayed on the old version
        // until someone restarted it. A run that updated the shell restarts it
        // when it is done. That is quick and the apps keep running; only the
        // bar, the launcher and this window go away for a moment.
        //
        // Restarted only once the run is written down (log, edition, failures),
        // and the window comes back after the restart if it was open, so the
        // result is still there to read.
        property bool _reopenChecked: false

        function _shellArrivedThisRun() {
            if (Backend.stagedActivation)
                return false;
            for (const ri of engine.runItems || []) {
                const repo = ri.pkg.repo;
                if (repo === "flatpak" || repo === "firmware" || repo === "appimage" || repo === "aur")
                    continue;
                if (!engine.shellPackagePattern.test(store.stripArch(ri.pkg.name)))
                    continue;
                if ((engine.itemStates[ri.key] || {}).status === "done")
                    return true;
            }
            return false;
        }

        function _restartAfterShellPass() {
            if (Backend.replaying || root._runIsReplay)
                return;
            const selfDue = engine.selfUpdateDue === true;
            if (!selfDue && !_shellArrivedThisRun())
                return;
            // The Fedora upgrade's download runs inside the shell; ending it
            // halfway is not ours to do. Then the restart is offered instead.
            // This plugin's own update waits for a later run then: it is still
            // offered.
            if (fedoraUpgrade && fedoraUpgrade.phase === "downloading") {
                engine.selfUpdateDue = false;
                if (_shellArrivedThisRun())
                    notify(Tr.t("Restart the shell to finish the update"), Tr.t("The shell was updated and still runs its previous version."), "restart");
                return;
            }
            shellRestartTimer.restart();
        }

        Timer {
            id: shellRestartTimer
            // Long enough for the result to be seen and the settings to reach
            // the disk; short enough to read as part of the run
            interval: 3000
            onTriggered: {
                if (engine.running)
                    return;
                // This plugin's own update restarts the shell after it, which
                // covers a shell that was updated too
                if (engine.selfUpdateDue === true) {
                    engine.selfUpdateDue = false;
                    root._startSelfUpdate();
                    return;
                }
                PluginService.savePluginData("dankSoftwareDepot", "reopenAfterShellRestart", updaterWindow.visible ? Date.now() : 0);
                Qt.callLater(() => Quickshell.execDetached(["dms", "restart"]));
            }
        }

        function _reopenAfterShellRestart() {
            if (_reopenChecked || Object.keys(pluginData || {}).length === 0)
                return;
            _reopenChecked = true;
            const at = pluginData.reopenAfterShellRestart || 0;
            if (at === 0)
                return;
            PluginService.savePluginData("dankSoftwareDepot", "reopenAfterShellRestart", 0);
            // A restart takes seconds; a flag much older than that is from a
            // restart that never came back here, and opening the window at some
            // later login would be a surprise
            if (Date.now() - at < 60000) {
                updaterWindow.activate();
                updaterWindow.openTab(0);
            }
        }

        function _replayPendingRunLog() {
            // An empty object means the host hasn't delivered the settings yet
            if (_replayedPendingLog || Object.keys(pluginData || {}).length === 0)
                return;
            _replayedPendingLog = true;
            const stash = pluginData.pendingShellRunLog;
            if (!stash || !(stash.shell || []).length)
                return;
            // Ask about the shell packages and about every system row the run did
            // not see finish — the shell pass sits between the two moments and can
            // have changed the answer.
            //
            // Every row, not only the failed ones. The healing below was widened
            // to cover anything still pending and this list was not, so the
            // pending rows were healed against an answer nobody had asked for:
            // 34 packages that were on disk, in the log as unfinished, under a
            // title counting the three the run happened to witness.
            const names = [];
            const want = base => {
                if (base && names.indexOf(base) === -1)
                    names.push(base);
            };
            for (const s of stash.shell || [])
                want(s.base);
            for (const it of stash.items || []) {
                if (it.status !== "done")
                    want(it.base);
            }
            replayVerifyProcess.command = Backend.installedVersionsCommand(names);
            replayVerifyProcess.running = true;
        }

        Process {
            id: replayVerifyProcess

            stdout: StdioCollector {
                onStreamFinished: {
                    const stash = root.pluginData.pendingShellRunLog || {};
                    const installed = {};
                    for (const line of (text || "").split("\n")) {
                        const parts = line.split("\t");
                        if (parts.length === 2)
                            (installed[parts[0].trim()] = installed[parts[0].trim()] || []).push(parts[1].trim());
                    }
                    const noEpoch = v => (v || "").replace(/^\d+:/, "");
                    const arrived = (base, to) => {
                        const want = noEpoch(to);
                        return want !== "" && (installed[base] || []).some(evr => noEpoch(evr) === want);
                    };
                    // A row that failed before the shell pass but carries its
                    // target version now did arrive — the log records what the
                    // system says, not what the run last believed.
                    const items = (stash.items || []).map(it => {
                        // Any row the run did not see finish, not only the ones it
                        // saw fail. The stash is taken when the shell pass begins,
                        // so packages still in flight are recorded as pending —
                        // and they are exactly the ones the reload stops us from
                        // hearing about. The package database knows.
                        if (it.status === "done" || !it.base || !arrived(it.base, it.to))
                            return it;
                        const fixed = Object.assign({}, it, {
                            status: "done"
                        });
                        delete fixed.reason;
                        delete fixed.error;
                        return fixed;
                    });
                    for (const s of stash.shell || []) {
                        items.push({
                            name: s.name,
                            id: s.base || s.name,
                            repo: "system",
                            from: s.from,
                            to: s.to,
                            source: "System",
                            status: arrived(s.base, s.to) ? "done" : "error"
                        });
                    }
                    let done = 0;
                    let failed = 0;
                    for (const it of items) {
                        if (it.status === "done")
                            done++;
                        else if (it.status === "error")
                            failed++;
                    }
                    // The run's end never came — the reload took it — so what it
                    // installed is remembered here instead, under the keys the
                    // engine gives its rows: anything not of a kind of its own is
                    // a system package
                    const prefix = {
                        flatpak: "flatpak/",
                        appimage: "appimage/",
                        brew: "brew/",
                        snap: "snap/",
                        dmsplugin: "plugin/"
                    };
                    root._addSucceeded(items.filter(it => it.status === "done" && it.repo !== "firmware").map(it => ({
                        key: prefix[it.repo] ? prefix[it.repo] + (it.id || "") : "system/" + (it.base || store.stripArch(it.id || "")),
                        to: it.to || ""
                    })), (stash.ts || 0) * 1000);
                    // The tail of a torn-down run can carry nothing at all. The
                    // normal writer already refuses that case; this one wrote it,
                    // which is where the stray "0 packages updated" came from.
                    if (items.length === 0) {
                        PluginService.savePluginData("dankSoftwareDepot", "pendingShellRunLog", {});
                        return;
                    }
                    const type = failed > 0 ? "update-failed" : "update";
                    const key = failed > 0 ? "Update finished with issues (%1 failed)" : (done === 1 ? "Updated %1 package" : "Updated %1 packages");
                    const count = failed > 0 ? failed : done;
                    actionLog.record(type, Tr.t(key).arg(count), items, stash.ts || 0, {
                        key: key,
                        args: [count]
                    });
                    root._resumeEdition({
                        ts: stash.ts || 0,
                        items: items
                    });
                    if (done > 0 && (stash.ts || 0) > (root.pluginData.lastUpdateUnix || 0))
                        PluginService.savePluginData("dankSoftwareDepot", "lastUpdateUnix", stash.ts);
                    PluginService.savePluginData("dankSoftwareDepot", "pendingShellRunLog", {});
                }
            }
        }

        // ── Editions: what a run did, kept (scripts/edition.py) ─────────────────
        // Built when the run is written to the log, then filled in: what still
        // needs doing (a reboot, a service or app still on the old version), and
        // the notes the projects published, for the stories that have none. The
        // dashboard in the window shows the newest; the log tab the archive.
        readonly property string editionScript: Qt.resolvedUrl("scripts/edition.py").toString().replace("file://", "")
        property var latestEdition: null
        // The same, built when a run starts: what the dashboard ranks and
        // annotates while the run goes. Not saved.
        property var previewEdition: null
        // When the last run started (seconds): its edition is the one with this
        // start, and an older one on screen in the meantime would be the wrong run
        property int runStartUnix: 0
        Connections {
            target: engine
            function onRunningChanged() {
                if (engine.running)
                    root.runStartUnix = Math.floor(Date.now() / 1000);
            }
        }
        property var editionArchive: []
        property bool editionBusy: false
        // The edition step under way after a run (build, resume, after, notes)
        readonly property string editionStep: editionProcess.running ? editionProcess._step.trim().split(" ")[0] : ""
        // Notes from the projects themselves (GitHub). On unless switched off.
        readonly property bool fetchReleaseNotes: pluginData.fetchReleaseNotes !== false
        property var _editionSteps: []
        property string _editionInput: ""
        property bool _editionReplay: false

        function _editionPayload() {
            const timeline = engine.runTimeline || ({});
            const items = (engine.runItems || []).map(ri => {
                const st = engine.itemStates[ri.key] || {};
                const repo = ri.pkg.repo || "";
                const sys = repo === "" || repo === "system" || repo === "aur";
                return {
                    key: ri.key,
                    name: sys ? store.stripArch(ri.pkg.name || "") : (ri.pkg.name || ""),
                    base: sys ? store.stripArch(ri.pkg.name || "") : "",
                    label: store.displayName(ri.pkg),
                    repo: sys ? "system" : repo,
                    from: ri.pkg.fromVersion || "",
                    to: st.landed || ri.pkg.toVersion || "",
                    snapshot: st.snapshot,
                    status: st.status || "",
                    error: st.status === "error" ? (st.detail || "") : "",
                    bytes: (engine.packageSizes || {})[store.stripArch(ri.pkg.name || "")] || 0,
                    t: timeline[ri.key] || ({})
                };
            });
            if (items.length === 0)
                return "";
            const advisories = {};
            for (const it of items) {
                const adv = root.advisories[it.name];
                if (adv)
                    advisories[it.name] = adv;
            }
            const ended = Math.floor(Date.now() / 1000);
            const duration = engine.runElapsed !== undefined ? Math.round(engine.runElapsed) : 0;
            return JSON.stringify({
                ts: ended - duration,
                backend: Backend.backendId,
                duration: duration,
                phases: engine.runPhaseLog || [],
                rate: engine.runRate || [],
                rateStep: engine.runRateStep || 0.5,
                items: items,
                advisories: advisories,
                replay: Backend.replaying
            });
        }

        // ── Favourites ──
        // Projects the user marked, kept by story id ("system/<source package>",
        // "flatpak/<id>"). Until a list is saved, the shell and the compositor
        // it runs on: what a session cannot do without, and what the launcher
        // never counts because nobody opens them from it.
        readonly property string _compositor: (Quickshell.env("XDG_CURRENT_DESKTOP") || "").toLowerCase().split(":")[0]
        readonly property var favorites: Array.isArray(pluginData.favorites) ? pluginData.favorites : ["system/dms"].concat(_compositor ? ["system/" + _compositor] : [])

        function toggleFavorite(id) {
            const list = favorites.slice();
            const i = list.indexOf(id);
            if (i >= 0)
                list.splice(i, 1);
            else
                list.push(id);
            PluginService.savePluginData("dankSoftwareDepot", "favorites", list);
        }

        // A row of the update list is a package; a favourite is a project. The
        // pending reading knows which project each package belongs to.
        readonly property var _storyOfPackage: {
            const out = {};
            for (const st of (pendingEdition && pendingEdition.stories) || [])
                for (const p of st.packages || [])
                    out[p] = st.id;
            return out;
        }
        function isFavoritePackage(pkg) {
            if (!pkg)
                return false;
            const key = store.keyFor(pkg);
            const base = store.stripArch(pkg.name || "");
            return favorites.indexOf(_storyOfPackage[base] || key) >= 0 || favorites.indexOf(key) >= 0;
        }

        // ── What is ready to install ──
        // The same reading of the updates that are pending, for the dashboard
        // to show before a run: what they are, which matter, what they fix.
        // Not saved; rebuilt when the list changes.
        property var pendingEdition: null
        // The projects' notes are still being fetched for what is on screen
        // The reading of what is pending is being (re)built: the list changed
        // and the preview has not answered yet
        readonly property bool pendingEditionBusy: pendingDebounce.running || editionPendingProcess.running
        // The list, its advisories and its sizes each arrive on their own, and
        // the reading is rebuilt as each lands. Until they are all in, a count
        // or a verdict read off the stories is a half-count: the dashboard says
        // it is still reading rather than claiming something it contradicts a
        // second later. Where a distribution has no advisories at all, nothing
        // is outstanding and this is never true.
        // The notes pass is deliberately not in here: it goes to the network and
        // can take a while, but it only adds text to stories that are already
        // counted. Waiting for it would leave "reading" on screen long after the
        // figures stopped moving.
        readonly property bool pendingFactsSettling: pendingDebounce.running || (editionPendingProcess.running && !editionPendingProcess._withNotes) || advisoryDebounce.running || advisoryProcess.running || sizesDebounce.running || sizesProcess.running
        readonly property bool editionNotesLoading: root.fetchReleaseNotes && (editionPendingProcess.running || editionPreviewProcess.running)

        // How far the projects' notes are: edition.py asks them at the same
        // time and says on stderr which stories it asks for and what each got,
        // one line each. `ids` are the
        // stories still waiting for theirs; what came in is put on screen at
        // once, not when the last one is in.
        property var notesProgress: ({
                "active": false,
                "ids": [],
                "done": 0,
                "total": 0,
                "busy": []
            })

        function _notesStart(which) {
            notesProgress = {
                "active": true,
                "which": which,
                "ids": [],
                "done": 0,
                "total": 0,
                "busy": []
            };
        }

        function _notesEnd() {
            if (notesProgress.active)
                notesProgress = {
                    "active": false,
                    "ids": [],
                    "done": 0,
                    "total": 0,
                    "busy": []
                };
        }

        function _notesLine(line, which) {
            let msg;
            try {
                msg = JSON.parse(line);
            } catch (e) {
                return;
            }
            if (!msg || !msg.notes)
                return;
            const p = Object.assign({}, notesProgress, {
                "active": true,
                "which": which
            });
            if (msg.notes === "start") {
                p.started = true;
                p.ids = msg.ids || [];
                p.total = p.ids.length;
                p.done = 0;
                p.busy = [];
            } else if (msg.notes === "fetching") {
                // Several at once: each is asked for while the others are
                p.busy = (p.busy || []).filter(id => id !== msg.id).concat([msg.id || ""]);
                p.total = msg.total || p.total;
            } else if (msg.notes === "got") {
                p.done = msg.done || p.done;
                p.total = msg.total || p.total;
                p.busy = (p.busy || []).filter(id => id !== msg.id);
                p.ids = (p.ids || []).filter(id => id !== msg.id);
                const ed = which === "pending" ? pendingEdition : (which === "preview" ? previewEdition : latestEdition);
                if (ed && ed.stories && msg.story && (msg.story.notes || []).length > 0) {
                    const copy = Object.assign({}, ed);
                    copy.stories = ed.stories.map(st => st.id === msg.id ? Object.assign({}, st, msg.story) : st);
                    if (which === "pending")
                        pendingEdition = copy;
                    else if (which === "preview")
                        previewEdition = copy;
                    else
                        latestEdition = copy;
                }
            }
            notesProgress = p;
        }

        function _pendingPayload() {
            const items = [];
            for (const pkg of pendingUpdates) {
                if (store.isHeld(pkg))
                    continue;
                const repo = pkg.repo || "";
                const sys = repo !== "flatpak";
                const base = store.stripArch(pkg.name || "");
                items.push({
                    key: store.keyFor(pkg),
                    name: sys ? base : (pkg.name || ""),
                    base: sys ? base : "",
                    label: store.displayName(pkg),
                    repo: sys ? "system" : repo,
                    from: pkg.fromVersion || "",
                    to: pkg.toVersion || "",
                    status: "",
                    error: "",
                    bytes: ((updateSizes && updateSizes.rpmSizes) || {})[base] || 0,
                    t: {}
                });
            }
            // The rest of what the count above counts and a run installs: each
            // its own project, keyed as the run keys it, so the reading before
            // the run lists what the run will do and not only the packages
            const other = (repo, key, name, label, from, to, bytes) => items.push({
                    key: repo === "dmsplugin" ? "plugin/" + key : repo + "/" + key,
                    name: name,
                    base: "",
                    label: label || name,
                    repo: repo,
                    from: from || "",
                    to: to || "",
                    status: "",
                    error: "",
                    bytes: bytes || 0,
                    t: {}
                });
            for (const ai of appimageUpdates || [])
                other("appimage", ai.id, ai.id, ai.name, ai.current, ai.latest, ai.size);
            for (const s of snapUpdates || [])
                other("snap", s.name, s.name, s.displayName, s.fromVersion, s.toVersion, s.size);
            for (const b of brewUpdates || [])
                other("brew", b.name, b.name, b.displayName, b.fromVersion, b.toVersion, 0);
            for (const pl of pluginUpdates || [])
                other("dmsplugin", pl.name, pl.name, pl.displayName, pl.fromVersion, pl.toVersion, 0);
            if (includeFirmware)
                for (const fw of firmware.updates || [])
                    other("firmware", fw.name, fw.name, fw.name, fw.current, fw.next, 0);
            if (items.length === 0)
                return "";
            const advisories = {};
            for (const it of items) {
                const adv = root.advisories[it.name];
                if (adv)
                    advisories[it.name] = adv;
            }
            return JSON.stringify({
                ts: Math.floor(Date.now() / 1000),
                backend: Backend.backendId,
                items: items,
                advisories: advisories,
                replay: Backend.replaying || _runIsReplay
            });
        }

        function _buildPending() {
            // Built now it would be built again the moment the rest lands
            if (!_inputsReady && inputsFallback.running)
                return;
            const input = _pendingPayload();
            if (input === "") {
                pendingEdition = null;
                return;
            }
            if (editionPendingProcess.running || input === editionPendingProcess._input) {
                if (editionPendingProcess.running)
                    pendingDebounce.restart();
                return;
            }
            editionPendingProcess._input = input;
            editionPendingProcess._withNotes = false;
            editionPendingProcess.running = true;
        }

        Timer {
            id: pendingDebounce
            // A quiet period, not a delay: every arrival puts it back, so a
            // burst of them yields one reading instead of one each. The sizes
            // in particular land twice, and rebuilding on the second rewrote
            // the dashboard in front of whoever was reading it. Longer once a
            // reading exists: by then there is something on screen to protect,
            // and nothing left worth redrawing it for in a hurry.
            interval: root.pendingEdition ? 2500 : 1200
            onTriggered: root._buildPending()
        }
        // The list, its advisories and its sizes arrive one after another, and
        // each used to set off a reading of its own: the dashboard was built
        // three times over and rewrote itself in front of whoever was reading
        // it. It now waits until the two that follow the list are in. They take
        // about a second each and run at the same time, so the wait is short —
        // and if one never answers, the fallback builds with what there is.
        property bool _advisoriesFresh: false
        property bool _sizesFresh: false
        readonly property bool _inputsReady: (_advisoriesFresh || !Backend.hasAdvisories) && _sizesFresh
        // Counts every sign of life while a reading is being put together, so
        // what waits for it can tell "still working" from "stuck"
        property int factsTick: 0
        on_AdvisoriesFreshChanged: factsTick++
        on_SizesFreshChanged: factsTick++
        onPendingEditionChanged: factsTick++
        on_InputsReadyChanged: if (_inputsReady) {
            inputsFallback.stop();
            pendingDebounce.restart();
        }
        Timer {
            id: inputsFallback
            interval: 8000
            onTriggered: root._buildPending()
        }
        // The list, its advisories and its sizes each arrive on their own
        Connections {
            target: root
            function onPendingUpdatesChanged() {
                pendingDebounce.restart();
            }
            function onAdvisoriesChanged() {
                pendingDebounce.restart();
            }
            function onUpdateSizesChanged() {
                pendingDebounce.restart();
            }
            function onAppimageUpdatesChanged() {
                pendingDebounce.restart();
            }
            function onSnapUpdatesChanged() {
                pendingDebounce.restart();
            }
            function onBrewUpdatesChanged() {
                pendingDebounce.restart();
            }
            function onPluginUpdatesChanged() {
                pendingDebounce.restart();
            }
        }
        Connections {
            target: firmware
            function onUpdatesChanged() {
                if (root.includeFirmware)
                    pendingDebounce.restart();
            }
        }

        // Two passes: what the machine knows, at once; then, unless switched
        // off, what the projects wrote, which takes the network
        Process {
            id: editionPendingProcess

            property string _input: ""
            property bool _withNotes: false

            command: [Backend.python, root.editionScript, "preview"].concat(_withNotes ? ["notes"] : [])
            stdinEnabled: true
            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        const ed = JSON.parse(text || "null");
                        if (ed && ed.stories) {
                            // A rebuild (the advisories or the sizes came in)
                            // keeps the notes already on screen for the same
                            // versions, rather than taking them away and
                            // fetching them again
                            if (root.pendingEdition)
                                root._keepNotes(ed, root.pendingEdition);
                            root.pendingEdition = ed;
                        } else if (!editionPendingProcess._withNotes)
                            root.pendingEdition = null;
                    } catch (e) {
                        if (!editionPendingProcess._withNotes)
                            root.pendingEdition = null;
                    }
                }
            }
            stderr: SplitParser {
                onRead: data => {
                    if (editionPendingProcess._withNotes)
                        root._notesLine(data, "pending");
                }
            }
            onStarted: {
                if (_withNotes)
                    root._notesStart("pending");
                editionPendingProcess.write(editionPendingProcess._input + "\n");
            }
            onExited: {
                if (_withNotes)
                    root._notesEnd();
                if (!_withNotes && root.fetchReleaseNotes && root.pendingEdition) {
                    _withNotes = true;
                    running = true;
                }
            }
        }

        function _buildPreview() {
            const input = _editionPayload();
            if (input === "" || editionPreviewProcess.running)
                return;
            previewEdition = null;
            editionPreviewProcess._input = input;
            editionPreviewProcess._withNotes = false;
            editionPreviewProcess.running = true;
        }

        function _buildEdition(replay) {
            const input = _editionPayload();
            if (input === "")
                return;
            _editionInput = input;
            _editionReplay = replay;
            const steps = [["build"]];
            if (!replay)
                steps.push(["after", "latest"]);
            if (root.fetchReleaseNotes)
                steps.push(["notes", "latest", "cached"]);
            _editionSteps = steps;
            _nextEditionStep();
        }

        // The shell's own update reloads it before the run ends, and what the
        // engine measured goes with it. Kept on disk at the start of that pass;
        // the next start makes the edition from it, with the outcome the log
        // entry settled on.
        function _stashEdition() {
            const input = _editionPayload();
            if (input === "" || editionStashProcess.running)
                return;
            editionStashProcess._input = input;
            editionStashProcess.running = true;
        }

        function _resumeEdition(entry) {
            _editionInput = JSON.stringify(entry);
            _editionReplay = false;
            const steps = [["resume"], ["after", "latest"]];
            if (root.fetchReleaseNotes)
                steps.push(["notes", "latest", "cached"]);
            _editionSteps = steps;
            _nextEditionStep();
        }

        function _nextEditionStep() {
            if (_editionSteps.length === 0 || editionProcess.running) {
                editionBusy = editionProcess.running;
                if (!editionProcess.running && !_editionReplay)
                    loadEditionArchive();
                return;
            }
            const step = _editionSteps[0];
            _editionSteps = _editionSteps.slice(1);
            editionBusy = true;
            editionProcess._writeInput = step[0] === "build" || step[0] === "resume";
            editionProcess._step = step.length > 1 ? step.join(" ") : step[0] + " ";
            editionProcess.environment = _editionReplay ? ({
                    "DSD_DATA_DIR": Quickshell.env("HOME") + "/.cache/dankSoftwareDepot/replay"
                }) : ({});
            editionProcess.command = [Backend.python, editionScript].concat(step);
            editionProcess.running = true;
        }

        function _keepNotes(ed, from) {
            const byId = {};
            for (const st of from.stories || [])
                byId[st.id] = st;
            for (const st of ed.stories) {
                const old = byId[st.id];
                if (!old || (st.notes || []).length > 0 || (old.notes || []).length === 0 || old.to !== st.to)
                    continue;
                for (const k of ["notes", "noteLinks", "notesFrom", "notesUrl", "notesDate", "notesMore", "noteCves"])
                    if (old[k] !== undefined)
                        st[k] = old[k];
            }
        }

        function loadLatestEdition() {
            showEdition("latest");
        }

        // The dashboard shows the edition loaded last: the newest after a run,
        // or one picked in the log's archive
        function showEdition(ts) {
            if (editionProcess.running)
                return;
            _editionSteps = [["show", String(ts)]];
            _editionReplay = false;
            _nextEditionStep();
        }

        function loadEditionArchive() {
            if (!editionListProcess.running)
                editionListProcess.running = true;
        }

        Process {
            id: editionProcess

            property bool _writeInput: false
            property string _step: ""

            stdinEnabled: true
            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        const ed = JSON.parse(text || "null");
                        // The run's edition is built before its notes are
                        // fetched; the preview of the same run has them already,
                        // so they stay on screen instead of going and coming back
                        if (ed && ed.stories && editionProcess._step.trim() === "build" && root.previewEdition)
                            root._keepNotes(ed, root.previewEdition);
                        if (ed && ed.stories)
                            root.latestEdition = ed;
                        // The checks and notes after a resume are for that
                        // edition by its date, not for whatever is newest
                        if (ed && ed.stories && editionProcess._step.trim() === "resume")
                            root._editionSteps = root._editionSteps.map(st => st[1] === "latest" ? [st[0], String(ed.ts)].concat(st.slice(2)) : st);
                        // The newest run, built from the log because it left no
                        // edition: the checks and notes a run gets are still owed
                        if (ed && ed.stories && editionProcess._step === "show latest" && ed.after === null && !ed.replay && root._editionSteps.length === 0) {
                            const steps = [["after", String(ed.ts)]];
                            if (root.fetchReleaseNotes)
                                steps.push(["notes", String(ed.ts), "cached"]);
                            root._editionSteps = steps;
                        }
                    } catch (e) {
                        console.warn("dankSoftwareDepot: edition:", e);
                    }
                }
            }
            stderr: SplitParser {
                onRead: data => {
                    if (editionProcess._step.startsWith("notes"))
                        root._notesLine(data, "latest");
                }
            }
            onStarted: {
                // From the cache only, after a run: nothing to show going on
                if (editionProcess._step.startsWith("notes") && !editionProcess._step.endsWith(" cached"))
                    root._notesStart("latest");
                if (editionProcess._writeInput)
                    editionProcess.write(root._editionInput + "\n");
            }
            onExited: {
                if (editionProcess._step.startsWith("notes"))
                    root._notesEnd();
                Qt.callLater(root._nextEditionStep);
            }
        }

        Process {
            id: editionStashProcess

            property string _input: ""

            command: [Backend.python, root.editionScript, "stash"]
            stdinEnabled: true
            onStarted: editionStashProcess.write(editionStashProcess._input + "\n")
        }

        Process {
            id: editionPreviewProcess

            property string _input: ""
            property bool _withNotes: false

            command: [Backend.python, root.editionScript, "preview"].concat(_withNotes ? ["notes"] : [])
            stdinEnabled: true
            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        const ed = JSON.parse(text || "null");
                        if (ed && ed.stories)
                            root.previewEdition = ed;
                        else if (!editionPreviewProcess._withNotes)
                            root.previewEdition = null;
                    } catch (e) {
                        if (!editionPreviewProcess._withNotes)
                            root.previewEdition = null;
                    }
                }
            }
            stderr: SplitParser {
                onRead: data => {
                    if (editionPreviewProcess._withNotes)
                        root._notesLine(data, "preview");
                }
            }
            onStarted: {
                if (_withNotes)
                    root._notesStart("preview");
                editionPreviewProcess.write(editionPreviewProcess._input + "\n");
            }
            onExited: {
                if (_withNotes)
                    root._notesEnd();
                // The notes the pending view already fetched are in the cache,
                // so this pass is quick when the run follows that view
                if (!_withNotes && root.fetchReleaseNotes && root.previewEdition && engine.running) {
                    _withNotes = true;
                    running = true;
                }
            }
        }

        Process {
            id: editionListProcess

            command: [Backend.python, root.editionScript, "list"]
            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        root.editionArchive = JSON.parse(text || "[]") || [];
                    } catch (e) {
                        root.editionArchive = [];
                    }
                }
            }
        }

        function _logRun() {
            if (!engine.runItems || engine.runItems.length === 0)
                return;
            const items = engine.runItems.map(ri => {
                const st = engine.itemStates[ri.key] || {};
                // The plugin manager says which plugins have a newer build but
                // never which version that is, so a plugin row was recorded with
                // where it came from and a blank where it arrived. By the time a
                // run is written down the manifest on disk has been re-read, and
                // it knows: ask it, and take the answer only when it really is a
                // different version from the one this started at.
                // A devel row went to "the latest commit"; the verification
                // read which version that was.
                let landedAt = st.landed || ri.pkg.toVersion || "";
                if (landedAt === "" && ri.pkg.repo === "dmsplugin" && st.status === "done") {
                    const manifest = (PluginService.availablePlugins || {})[ri.pkg.name] || {};
                    if ((manifest.version || "") !== "" && manifest.version !== ri.pkg.fromVersion)
                        landedAt = manifest.version;
                }
                return {
                    name: store.displayName(ri.pkg),
                    // The id and the repo travel with the entry so the log can
                    // lead back to what it is about. Without them a line is a
                    // string: "Quick Capture" has a space in it, which is what
                    // the fallback heuristic uses to tell a display name from a
                    // package name, so the entry stopped being clickable.
                    id: ri.pkg.name || "",
                    repo: ri.pkg.repo || "",
                    from: ri.pkg.fromVersion || "",
                    to: landedAt,
                    snapshot: st.snapshot,
                    source: Ui.sourceName(ri.pkg.repo),
                    status: st.status || "",
                    // Short reason for reading, tool output for reporting
                    reason: st.status === "error" ? (st.detail || "") : "",
                    error: engine.runErrorDetails[ri.key] || ""
                };
            });
            // A run always has items; an empty list means this is the tail of a
            // torn-down run (the shell reload), whose real entry the replay
            // writes. Logging it would leave a stray "0 packages updated".
            if (items.length === 0)
                return;
            let type = "update";
            let label = {
                key: engine.completedCount === 1 ? "Updated %1 package" : "Updated %1 packages",
                args: [engine.completedCount]
            };
            if (engine.phase === "cancelled") {
                type = "update-cancelled";
                label = {
                    key: "Update cancelled (%1 of %2 done)",
                    args: [engine.completedCount, engine.plannedCount]
                };
            } else if (engine.failedCount > 0) {
                type = "update-failed";
                label = {
                    key: "Update finished with issues (%1 failed)",
                    args: [engine.failedCount]
                };
            }
            actionLog.record(type, actionLog.titleOf({
                label: label
            }), items, 0, label);
            root._buildEdition(false);
            // The run survived to its normal logging — the stashed entry for a
            // possible shell reload is not needed anymore
            PluginService.savePluginData("dankSoftwareDepot", "pendingShellRunLog", {});
        }

        Binding {
            target: engine
            property: "snapUpdates"
            value: root.snapUpdates
            when: engine.snapUpdates !== undefined
        }

        UpdateEngine {
            id: engine
            heldKeys: root.heldSystemKeys
            pendingUpdates: root.pendingUpdates
            packageSizes: (root.updateSizes && root.updateSizes.rpmSizes) || ({})
            firmwareService: root.includeFirmware ? firmware : null
            appimageUpdates: root.appimageUpdates
            pluginUpdates: root.pluginUpdates
            brewUpdates: root.brewUpdates
            // snapUpdates is handed over by the Binding below rather than here:
            // after an update in place this file runs on the engine the session
            // started with, and assigning a property that engine does not have
            // yet would stop the whole widget from loading

            // The dms pass is about to reload the shell — stash the log entry
            // and the failure reasons it would otherwise swallow
            onPhaseChanged: {
                if (Backend.replaying || root._runIsReplay)
                    return;
                if (phase === "dms") {
                    root._stashFromEngine();
                    root._stashEdition();
                    root._saveFailures();
                }
            }

            onRunningChanged: {
                // Whether this run is a replay is decided when it starts. Asked
                // at its end instead, switching the recorder back to record
                // during a replay made the replay's end look like a real run's:
                // logged, archived, and the "last updated" time moved.
                if (running) {
                    root._runIsReplay = Backend.replaying;
                    Qt.callLater(root._buildPreview);
                }
            }

            onRunMeasured: (seconds, items) => {
                // A replay's duration is the recording's duration, possibly
                // divided by a playback speed. Letting it into the estimate would
                // teach the window that updates take four seconds.
                if (!Backend.replaying && !root._runIsReplay)
                    root._recordRun(seconds, items);
            }

            onFinished: ok => {
                root.confirmArmed = false;
                // Nothing a simulation does happened. It must not reach the
                // action log, the reboot notice, the failure list that survives a
                // restart, or the "last updated" time — every one of those is a
                // record of the machine, and the machine did not do this.
                if (Backend.replaying || root._runIsReplay) {
                    // A replay gets an edition too, for the dashboard to show,
                    // but one kept apart from the archive of this machine
                    root._buildEdition(true);
                    return;
                }
                // The verification pass is part of the run and part of the
                // recording, so a run that ends into it is not finished being
                // recorded yet — the same reason the log entry waits.
                if (engine.phase !== "verifying")
                    Backend.finishRecording();
                root._quietNotificationsUntil = Date.now() + 30000;
                if (root.useOwnCheck)
                    ownCheck.restart();
                root._saveFailures();
                // A run that finishes into verification has every system and
                // Flatpak row sitting at "confirming" — that is what verification
                // is: done, pending confirmation. Writing the log here recorded
                // that moment as the outcome, which is a grey clock next to a
                // package that installed perfectly. It waits for the answer now,
                // which is also what makes "still offered as an update after the
                // run" reach the log as the failure it is.
                root._logAwaitingVerification = engine.phase === "verifying";
                if (!root._logAwaitingVerification) {
                    root._logRun();
                    root._rememberSucceeded();
                }
                eolProcess.running = true;
                // A run is the one thing that changes the AppStream catalogs, so
                // this is where the index is most likely to have just gone stale
                root._warmSearchIndex();
                if (engine.completedCount > 0) {
                    PluginService.savePluginData("dankSoftwareDepot", "lastUpdateUnix", Math.floor(Date.now() / 1000));
                    // The reboot notice reads the per-package states, and a run
                    // that ends in verification has not settled them yet: every
                    // row still says "verifying" and none says "done", so nothing
                    // ever matched the kernel pattern and the notice was never
                    // raised. The log already waits for that answer; this has to
                    // wait for the same one. Left eager, it silently stopped
                    // working the day the log learned to wait.
                    if (!root._logAwaitingVerification)
                        root._evaluateReboot();
                }
                if (!root._logAwaitingVerification)
                    root._restartAfterShellPass();
            }

            // The answer the log entry was waiting for. A package the check still
            // finds pending failed after the run believed it had finished, so the
            // persisted failures need saying again — otherwise the reason is gone
            // at the next shell reload — and the entry is written now, with that
            // failure in it rather than a row saying "confirming".
            onVerified: stuck => {
                if (Backend.replaying || root._runIsReplay)
                    return;
                Backend.finishRecording();
                root._rememberSucceeded();
                if (stuck > 0)
                    root._saveFailures();
                if (!root._logAwaitingVerification)
                    return;
                root._logAwaitingVerification = false;
                root._logRun();
                // Now the rows say what they are, so the kernel in them can be
                // seen. This is the same moment the log is written, for the same
                // reason.
                if (engine.completedCount > 0)
                    root._evaluateReboot();
                root._restartAfterShellPass();
            }
        }

        // Not a handler on the engine itself: after an update in place this
        // file runs on the engine from before, and naming a signal that one
        // does not have would keep the whole widget from loading
        Connections {
            target: engine
            ignoreUnknownSignals: true

            function onUpdatedWhileOpen(name) {
                root.notify(Tr.t("Restart %1 to use the new version").arg(name), "");
            }
        }

        UpdaterWindow {
            id: updaterWindow
            store: store
            engine: engine
            widgetRoot: root
            firmware: root.includeFirmware ? firmware : null
            showRuntimes: root.showRuntimes
            lastUpdateUnix: root.lastUpdateUnix
            checkFraction: root.checkFraction
            checkElapsedSecs: root.checkElapsedSecs
            estCheckSecs: root.estCheckSecs
        }

        // The IPC targets register one event-loop tick late. A reload (the
        // shell updating the plugin, or `dms ipc call plugins reload`) builds
        // this widget before the previous one is destroyed, and Quickshell then
        // keeps the old instance's handler and ignores this one ("Handler was
        // registered but will not be used"), so every `dms ipc call
        // dankSoftwareDepot …` went to a widget that was on its way out.
        property bool _ipcReady: false

        Timer {
            interval: 0
            running: true
            onTriggered: root._ipcReady = true
        }

        IpcHandler {
            target: "dankSoftwareDepot"
            enabled: root._ipcReady

            function open(): void {
                // Always land on the Updates tab — also when the window was
                // already open on another tab (notification click)
                updaterWindow.activate();
                updaterWindow.openTab(0);
            }

            function close(): void {
                updaterWindow.visible = false;
            }

            function toggle(): void {
                updaterWindow.toggle();
            }

            // The bar popout, as a click on the pill opens it (for a keybinding)
            function popout(): void {
                if (root.owner)
                    root.owner.triggerPopout();
            }

            function tab(index: int): void {
                updaterWindow.activate();
                updaterWindow.openTab(index);
            }

            // Sent by the desktop entry when an .appimage file is opened with
            // this app — see scripts/open.sh
            function openAppimage(path: string): void {
                updaterWindow.openAppimageFile(path);
            }

            // A list of apps: a file or an https link
            function openList(where: string): void {
                updaterWindow.openAppList(where);
            }

            function updateFlatpakOne(appid: string): void {
                engine.start({
                    dnf: false,
                    flatpak: true,
                    flatpakIds: [appid]
                });
            }

            function updateAll(): void {
                engine.start({});
            }

            function check(): void {
                store.refresh(SystemUpdateService.availableUpdates);
                SystemUpdateService.checkForUpdates();
                if (root.includeFirmware)
                    firmware.check();
            }
        }

        // ── Development entry points ────────────────────────────────────────────
        // Recording and replaying a run is a tool for working on this plugin, not
        // a feature of it, so it is not offered to people who installed it. The
        // settings panel already hides its section; this hides the other half,
        // which would otherwise be listed for everyone by `dms ipc show`. A
        // separate target rather than a guard inside each function: an `enabled`
        // that is false registers nothing at all, so there is nothing to find.
        IpcHandler {
            target: "dankSoftwareDepotDev"
            enabled: root._ipcReady && Backend.developmentInstall

            // Play a recorded run through the real interface. Here rather than
            // only behind the gear because the loop this exists for is: change
            // the QML, reload the plugin, watch the run again — and a loop with
            // a mouse click in it is a slower loop. An empty name stops.
            function simulate(name: string): string {
                if (name === "" || name === "off" || name === "stop") {
                    PluginService.savePluginData("dankSoftwareDepot", "simMode", "");
                    return "simulation off";
                }
                if (engine.running)
                    return "a run is already going";
                PluginService.savePluginData("dankSoftwareDepot", "simRecording", name);
                PluginService.savePluginData("dankSoftwareDepot", "simMode", "replay");
                updaterWindow.activate();
                updaterWindow.openTab(0);
                updaterWindow.startSimulation();
                return "playing " + name;
            }

            // Arm the recorder: the next update run is written to recordings/.
            function record(on: string): string {
                const wanted = on !== "off" && on !== "false" && on !== "0";
                PluginService.savePluginData("dankSoftwareDepot", "simMode", wanted ? "record" : "");
                return wanted ? "the next run will be recorded" : "recording off";
            }

            // What the simulation layer thinks is going on. Every part of it is
            // asynchronous — the mode is stored, the package list is read back
            // from disk, the run is started once that arrives — so when a replay
            // does not appear, this says which of those three stalled.
            function simstatus(): string {
                return "mode=" + (Backend.simMode || "off")
                    + " recording=" + (Backend.simRecording || "-")
                    + " active=" + (Backend.activeRecording || "-")
                    + " packages=" + ((Backend.simPackages || []).length)
                    + " speed=" + Backend.simSpeed
                    + " running=" + engine.running
                    + " phase=" + engine.phase
                    + " root=" + Backend.recordingsRoot
                    + " | " + Backend.simDebug();
            }

            // What is pending, as the list and as the dashboard's reading of it:
            // when the two disagree on a count, this says which rows went where
            function pending(): string {
                return JSON.stringify({
                    updates: root.pendingUpdates.map(p => (p.repo || "") + " " + (p.name || "") + " " + (p.fromVersion || "") + " -> " + (p.toVersion || "")),
                    other: {
                        appimageRaw: (root._appimageFound || []).map(u => u.id + " " + u.current + "->" + u.latest),
                        checking: SystemUpdateService.isChecking,
                        count: root.effectiveCount,
                        firmware: root.includeFirmware ? (firmware.updates || []).length : 0,
                        appimage: (root.appimageUpdates || []).map(u => JSON.stringify(u).slice(0, 300)),
                        plugin: (root.pluginUpdates || []).map(u => JSON.stringify(u).slice(0, 300)),
                        brew: (root.brewUpdates || []).length,
                        snap: (root.snapUpdates || []).length
                    },
                    stories: ((root.pendingEdition && root.pendingEdition.stories) || []).map(st => st.id + ": " + (st.packages || []).join(",") + " notes=" + (st.notes || []).length)
                });
            }

            // Scroll a list down at a fixed speed and time every frame:
            // `bench installed 1500` (px/s), then `benchresult` once it has run.
            function bench(name: string, speed: int): string {
                return Ui.bench(name, speed);
            }

            function benchresult(): string {
                return Ui.benchResult;
            }

            // The README screenshots, in English, over a recording built from the
            // action log. scripts/screenshots.py is what calls this — it builds
            // those recordings, sizes the window and frames the result; the JSON
            // is ScreenshotDirector.start's options.
            function shots(options: string): string {
                if (!screenshotLoader.item)
                    return "screenshots are only available on a working copy";
                let opts;
                try {
                    opts = JSON.parse(options);
                } catch (e) {
                    return "options must be JSON: " + e;
                }
                return screenshotLoader.item.start(opts);
            }

            function shotstatus(): string {
                const item = screenshotLoader.item;
                return item ? (item.running ? "running " : "") + item.status + (item.running ? "" : " | " + item.written.join(" ")) : "unavailable";
            }

            function recordings(): string {
                Backend.refreshRecordings();
                const rows = (Backend.recordings || []).map(r => r.name + " (" + r.packages + " packages, " + r.seconds + "s, " + (r.tags || []).join("+") + ")");
                return rows.length > 0 ? rows.join("\n") : "nothing recorded yet in " + Backend.recordingsRoot;
            }
        }

        Loader {
            id: screenshotLoader
            active: Backend.developmentInstall
            // By path, not by type name: the type is newer than 1.0, and a name
            // is resolved when this file is compiled, active or not — which, in
            // a shell that started on an older version, fails the whole widget.
            // See scripts/test_hot_update.py.
            source: Qt.resolvedUrl("ScreenshotDirector.qml")
            onLoaded: item.window = updaterWindow
        }

        // Persist the current list (only when it comes from real daemon state)
        // so it can be shown right away after the next restart. Triggered on
        // both signals because the service assigns availableUpdates before
        // lastCheckUnix — either alone can fire while the other is still stale.
        function _saveUpdatesSnapshot() {
            if (SystemUpdateService.lastCheckUnix <= 0)
                return;
            PluginService.savePluginData("dankSoftwareDepot", "updatesSnapshot", {
                ts: Math.floor(Date.now() / 1000),
                packages: (SystemUpdateService.availableUpdates || []).slice(0, 500)
            });
        }

        Connections {
            target: SystemUpdateService

            function onAvailableUpdatesChanged() {
                root._pruneSucceeded(new Set((SystemUpdateService.availableUpdates || []).map(pkg => store.keyFor(pkg))));
                store.refresh(SystemUpdateService.availableUpdates);
                sizesDebounce.restart();
                root._saveUpdatesSnapshot();
            }

            function onIsCheckingChanged() {
                if (!SystemUpdateService.isChecking)
                    Backend.refreshPending();
                if (root.useOwnCheck && !SystemUpdateService.isChecking)
                    ownCheck.restart();
            }

            function onLastCheckUnixChanged() {
                if (root.useOwnCheck)
                    ownCheck.restart();
                root._saveUpdatesSnapshot();
                root._pruneRestoredFailures();
            }
        }

        Component.onCompleted: {
            _islandRegister();
            _announceShellRestart();
            if (pendingUpdates.length > 0)
                store.refresh(pendingUpdates);
            _prefetchPluginNotes();
        }

        // pluginData (and with it the persisted snapshot) loads after component
        // completion, so run enrichment (names, icons) whenever the restored
        // list actually lands — otherwise snapshot rows show generic icons.
        onPendingUpdatesChanged: {
            if (!_serviceHasState && pendingUpdates.length > 0) {
                store.refresh(pendingUpdates);
                _reconcileSnapshot();
            }
            _pruneRestoredFailures();
            advisoryDebounce.restart();
            // A new list: what followed the old one no longer describes it
            _advisoriesFresh = false;
            _sizesFresh = false;
            if (pendingUpdates.length > 0)
                inputsFallback.restart();
        }

        // A restored snapshot can contain updates installed in the last moments
        // before a shell reload (the DMS pass updates the daemon itself, so no
        // post-run save could happen). Drop every rpm whose target version is
        // already installed.
        function _reconcileSnapshot() {
            const pkgs = (pluginData.updatesSnapshot || {}).packages || [];
            const names = [];
            for (const pkg of pkgs) {
                if (pkg.repo !== "flatpak")
                    names.push(store.stripArch(pkg.name));
            }
            if (names.length === 0)
                return;
            snapshotPruneProcess.command = ["rpm", "-q", "--qf", "%{NAME}\\t%{EVR}\\n"].concat(names);
            snapshotPruneProcess.running = true;
        }

        Process {
            id: snapshotPruneProcess

            stdout: StdioCollector {
                onStreamFinished: {
                    const installed = {};
                    for (const line of text.split("\n")) {
                        const parts = line.split("\t");
                        if (parts.length === 2)
                            installed[parts[0].trim()] = parts[1].trim();
                    }
                    const noEpoch = v => String(v || "").replace(/^\d+:/, "");
                    const snap = root.pluginData.updatesSnapshot || {};
                    const pkgs = snap.packages || [];
                    const keep = pkgs.filter(pkg => {
                        if (pkg.repo === "flatpak")
                            return true;
                        const evr = installed[store.stripArch(pkg.name)];
                        return !evr || noEpoch(evr) !== noEpoch(pkg.toVersion);
                    });
                    if (keep.length !== pkgs.length)
                        PluginService.savePluginData("dankSoftwareDepot", "updatesSnapshot", {
                            ts: snap.ts || 0,
                            packages: keep
                        });
                }
            }
        }

        // And rebuild real daemon state without user action: when it comes up
        // empty (it forgets its list on restart), trigger a check ourselves.
        Timer {
            interval: 8000
            running: true

            onTriggered: {
                if (!root._serviceHasState && !SystemUpdateService.isChecking)
                    SystemUpdateService.checkForUpdates();
            }
        }

        // The daemon already knows the update list but only pushes state on
        // changes; ask for it explicitly so the pill is correct right after a
        // shell (re)start instead of showing 0 until the next check.
        Timer {
            id: initialStateTimer
            interval: 2000
            running: true
            repeat: false
            onTriggered: {
                SystemUpdateService.requestState();
                // Without a refresh: this is only asking what brew already knows,
                // so the section is there from the start rather than after the
                // first check. On a machine without brew it is one process that
                // says no and never runs again until the next check.
                root.refreshBrew(false);
                root.refreshSnaps();
            }
        }

        Connections {
            target: SystemUpdateService

            function onSysupdateAvailableChanged() {
                if (SystemUpdateService.sysupdateAvailable)
                    SystemUpdateService.requestState();
            }
        }

        function requestUpdateAll() {
            if (engine.running)
                return;
            if (confirmBeforeUpdate && !confirmArmed) {
                confirmArmed = true;
                confirmTimer.restart();
                return;
            }
            confirmArmed = false;
            engine.start({});
        }

        Timer {
            id: confirmTimer
            interval: 5000
            onTriggered: root.confirmArmed = false
        }

        // ── Bar pills ────────────────────────────────────────────────────────────
        readonly property bool _busy: SystemUpdateService.isChecking || engine.running
        // Rows through so far. completedCount takes a system pass in one go at
        // its end, so the pill stood at 0/125 while the packages went in one
        // by one; the rows say so as it happens, as the dashboard's tiles do.
        readonly property int _rowsThrough: {
            const states = engine.itemStates || {};
            let count = 0;
            for (const key in states) {
                const status = states[key] ? states[key].status : "";
                if (status === "done" || status === "confirming")
                    count++;
            }
            return count;
        }
        readonly property string _pillText: {
            if (engine.running)
                return engine.plannedCount > 0 ? Math.min(engine.plannedCount, Math.max(engine.completedCount, _rowsThrough)) + "/" + engine.plannedCount : "";
            if (SystemUpdateService.isChecking)
                return "";
            return root.effectiveCount.toString();
        }
        readonly property color _pillColor: {
            if (engine.running)
                return Theme.primary;
            if (root.rebootRecommended)
                return Theme.warning;
            if (SystemUpdateService.hasError)
                return Theme.error;
            return root.effectiveCount > 0 ? Theme.primary : Theme.surfaceVariantText;
        }
        readonly property string _pillIcon: {
            if (engine.running)
                return "downloading";
            if (SystemUpdateService.isChecking)
                return "refresh";
            if (root.rebootRecommended)
                return "restart_alt";
            if (SystemUpdateService.hasError)
                return "release_alert";
            return root.effectiveCount > 0 ? "deployed_code_update" : "check_circle";
        }

        // Whether the bar pill should be on screen at all. "Hide when up to date"
        // means exactly this and nothing else: a pill that has nothing to report
        // stays out of the bar until it has.
        readonly property bool pillWanted: !hideWhenUpToDate || root.rebootRecommended || root.effectiveCount > 0 || engine.running || SystemUpdateService.isChecking

        // Popout list: run snapshot while running, otherwise pending minus held
        readonly property var popoutModel: {
            if (engine.phase !== "idle" && (engine.runItems || []).length > 0)
                return engine.runItems.map(item => item.pkg);
            const rows = pendingUpdates.filter(pkg => !store.isHeld(pkg));
            if (includeFirmware) {
                for (const fw of firmware.updates || []) {
                    rows.push({
                        name: fw.name,
                        repo: "firmware",
                        fromVersion: fw.current,
                        toVersion: fw.next
                    });
                }
            }
            for (const ai of appimageUpdates || []) {
                rows.push({
                    name: ai.id,
                    displayName: ai.name,
                    repo: "appimage",
                    fromVersion: ai.current,
                    toVersion: ai.latest
                });
            }
            // Counted in the header and the pill all along, but never listed:
            // with only a plugin update pending, the popout said "1 update
            // ready" above "Your system is up to date!"
            for (const plugin of pluginUpdates || [])
                rows.push(plugin);
            for (const formula of brewUpdates || [])
                rows.push(formula);
            for (const snap of snapUpdates || [])
                rows.push(snap);
            return rows;
        }
        readonly property int heldCount: heldSystemKeys.length
    }

    horizontalBarPill: root.core && !root.coreHost ? horizontalPill : null

    Component {
        id: horizontalPill

        Row {
            spacing: Theme.spacingXS

            DIcon {
                id: hPillIcon
                // Spins during a check: distance-field rendering survives
                // rotation, the default pixel-grid hinting does not. Only
                // while spinning, as DMS does it: at rest the native glyph
                // is the sharper of the two
                smoothTransform: SystemUpdateService.isChecking && Ui.busyMotion
                name: core._pillIcon
                color: core._pillColor
                size: root.iconSize
                anchors.verticalCenter: parent.verticalCenter

                RotationAnimator on rotation {
                    from: 0
                    to: 360
                    duration: Ui.busyCycle
                    loops: Animation.Infinite
                    running: SystemUpdateService.isChecking && Ui.busyMotion

                    onRunningChanged: {
                        if (!running)
                            hPillIcon.rotation = 0;
                    }
                }
            }

            StyledText {
                anchors.verticalCenter: parent.verticalCenter
                text: core._pillText
                color: core._pillColor
                font.pixelSize: Theme.fontSizeMedium
                visible: core._pillText !== "0" && core._pillText !== ""
            }
        }
    }

    verticalBarPill: root.core && !root.coreHost ? verticalPill : null

    Component {
        id: verticalPill

        Column {
            spacing: 2

            DIcon {
                id: vPillIcon
                // Spins during a check: distance-field rendering survives
                // rotation, the default pixel-grid hinting does not. Only
                // while spinning, as DMS does it: at rest the native glyph
                // is the sharper of the two
                smoothTransform: SystemUpdateService.isChecking && Ui.busyMotion
                name: core._pillIcon
                color: core._pillColor
                size: root.iconSize
                anchors.horizontalCenter: parent.horizontalCenter

                RotationAnimator on rotation {
                    from: 0
                    to: 360
                    duration: Ui.busyCycle
                    loops: Animation.Infinite
                    running: SystemUpdateService.isChecking && Ui.busyMotion

                    onRunningChanged: {
                        if (!running)
                            vPillIcon.rotation = 0;
                    }
                }
            }

            StyledText {
                anchors.horizontalCenter: parent.horizontalCenter
                text: core._pillText
                color: core._pillColor
                font.pixelSize: Theme.fontSizeSmall
                visible: core._pillText !== "0" && core._pillText !== ""
            }
        }
    }

    // ── Compact popout ───────────────────────────────────────────────────────
    popoutContent: root.core && !root.coreHost ? popoutComponent : null

    Component {
        id: popoutComponent

        PopoutComponent {
            id: popoutContainer
            headerText: ""
            detailsText: ""
            showCloseButton: false

            Column {
                id: mainCol
                Component.onCompleted: core.popoutItem = mainCol
                width: parent.width
                spacing: Theme.spacingM
                topPadding: 0
                bottomPadding: 2

                // --- Header Card ---
                StyledRect {
                    width: parent.width
                    height: 68
                    radius: Theme.cornerRadius
                    color: Theme.withAlpha(Ui.chipSurface, 0.45)
                    border.width: 0

                    RowLayout {
                        anchors.fill: parent
                        anchors.margins: Theme.spacingM
                        spacing: Theme.spacingM

                        Rectangle {
                            width: 38
                            height: 38
                            radius: width / 2
                            color: Theme.withAlpha(Theme.primary, 0.2)
                            Layout.alignment: Qt.AlignVCenter

                            Image {
                                id: popoutHeaderLogo
                                anchors.centerIn: parent
                                width: 24
                                height: 24
                                source: core.appIconSource
                                sourceSize.width: 48
                                sourceSize.height: 48
                                fillMode: Image.PreserveAspectFit
                                asynchronous: true
                                visible: status === Image.Ready
                            }

                            DIcon {
                                anchors.centerIn: parent
                                visible: !popoutHeaderLogo.visible
                                name: "system_update"
                                size: 20
                                color: Theme.primary
                            }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.alignment: Qt.AlignVCenter
                            spacing: 0

                            StyledText {
                                text: "Dux Software Depot"
                                font.bold: true
                                font.pixelSize: Theme.fontSizeLarge
                                color: Theme.surfaceText
                            }

                            Item {
                                Layout.fillWidth: true
                                height: popoutStatusText.implicitHeight
                                clip: true

                                StyledText {
                                    id: popoutStatusText
                                    font.pixelSize: Theme.fontSizeSmall - 1
                                    color: SystemUpdateService.hasError ? Ui.failColor : Theme.primary
                                    opacity: 0.85

                                    property string targetText: {
                                        if (engine.running)
                                            return engine.phaseLabel;
                                        if (SystemUpdateService.isChecking)
                                            return Tr.t("Checking…");
                                        if (SystemUpdateService.hasError)
                                            return Tr.t("Check failed");
                                        const count = core.effectiveCount;
                                        if (count === 0 && Backend.hasPendingSnapshot)
                                            return Tr.t("A restart is needed");
                                        return count === 0 ? Tr.t("Up to date") : (count === 1 ? Tr.t("%1 update ready") : Tr.t("%1 updates ready")).arg(count);
                                    }

                                    Component.onCompleted: text = targetText
                                    onTargetTextChanged: {
                                        if (text !== targetText)
                                            flipAnim.restart();
                                    }

                                    SequentialAnimation {
                                        id: flipAnim

                                        ParallelAnimation {
                                            NumberAnimation { target: popoutStatusText; property: "opacity"; to: 0; duration: Theme.shortDuration }
                                            NumberAnimation { target: popoutStatusText; property: "y"; to: 8; duration: Theme.shortDuration; easing.type: Easing.InQuad }
                                        }
                                        PropertyAction { target: popoutStatusText; property: "text"; value: popoutStatusText.targetText }
                                        ParallelAnimation {
                                            NumberAnimation { target: popoutStatusText; property: "opacity"; to: 0.85; duration: Theme.shortDuration }
                                            NumberAnimation { target: popoutStatusText; property: "y"; to: 0; duration: Theme.shortDuration; easing.type: Easing.OutQuad }
                                        }
                                    }
                                }
                            }
                        }

                        // Header actions: two standard icon buttons, side by side
                        // rather than joined — they are separate actions (#28)
                        Row {
                            Layout.alignment: Qt.AlignVCenter
                            spacing: Theme.spacingXS

                            // Refresh: switched on while a check or run is going
                            Rectangle {
                                id: headerRefreshBtn
                                property bool isHovered: refreshMa.containsMouse
                                property bool isBusy: SystemUpdateService.isChecking || engine.running

                                width: 38
                                height: 38

                                readonly property string kind: isBusy ? "iconSelected" : "icon"
                                color: Ui.buttonFill(kind, isHovered)

                                radius: refreshMa.pressed || isBusy ? (height / 2) : Theme.cornerRadius
                                Behavior on radius { NumberAnimation { duration: Theme.extraLongDuration; easing.type: Easing.OutExpo } }
                                Behavior on color { ColorAnimation { duration: Theme.mediumDuration } }

                                scale: refreshMa.pressed ? 0.92 : 1.0
                                Behavior on scale { NumberAnimation { duration: Theme.mediumDuration; easing.type: Easing.OutBack } }

                                DRipple { id: refreshRip; anchors.fill: parent; cornerRadius: parent.radius; rippleColor: Ui.buttonInk(headerRefreshBtn.kind) }

                                DIcon {
                                    id: refreshBtnIcon
                                    name: "refresh"
                                    size: 20
                                    color: Ui.buttonInk(headerRefreshBtn.kind)
                                    anchors.centerIn: parent
                                    // Distance-field only while turned: sharp at rest,
                                    // and not jagged mid-turn
                                    smoothTransform: headerRefreshBtn.isBusy || rotation !== 0
                                    rotation: (headerRefreshBtn.isBusy) ? 0 : (headerRefreshBtn.isHovered ? 180 : 0)

                                    Behavior on rotation {
                                        NumberAnimation { duration: Theme.popoutAnimationDuration; easing.type: Easing.OutBack }
                                    }

                                    RotationAnimation on rotation {
                                        from: 0; to: 360; duration: Ui.busyCycle; loops: Animation.Infinite
                                        running: headerRefreshBtn.isBusy && Ui.busyMotion
                                    }
                                }

                                MouseArea {
                                    id: refreshMa
                                    anchors.fill: parent
                                    hoverEnabled: !headerRefreshBtn.isBusy
                                    cursorShape: headerRefreshBtn.isBusy ? Qt.ArrowCursor : Qt.PointingHandCursor
                                    onPressed: (m) => refreshRip.trigger(m.x, m.y)
                                    onClicked: {
                                        if (!headerRefreshBtn.isBusy)
                                            SystemUpdateService.checkForUpdates();
                                    }
                                }
                            }

                            // Open the window
                            Rectangle {
                                id: headerOpenBtn
                                property bool isHovered: openMa.containsMouse

                                width: 38
                                height: 38

                                color: Ui.buttonFill("icon", isHovered)

                                radius: openMa.pressed ? (height / 2) : Theme.cornerRadius
                                Behavior on radius { NumberAnimation { duration: Theme.extraLongDuration; easing.type: Easing.OutExpo } }
                                Behavior on color { ColorAnimation { duration: Theme.mediumDuration } }

                                scale: openMa.pressed ? 0.92 : 1.0
                                Behavior on scale { NumberAnimation { duration: Theme.mediumDuration; easing.type: Easing.OutBack } }

                                DRipple { id: openRip; anchors.fill: parent; cornerRadius: parent.radius; rippleColor: Ui.buttonInk("icon") }

                                DIcon {
                                    id: openBtnIcon
                                    name: "open_in_new"
                                    size: 20
                                    color: Ui.buttonInk("icon")
                                    anchors.centerIn: parent
                                    smoothTransform: true
                                    rotation: headerOpenBtn.isHovered ? 45 : 0
                                    Behavior on rotation {
                                        NumberAnimation { duration: Theme.popoutAnimationDuration; easing.type: Easing.OutBack }
                                    }
                                }

                                MouseArea {
                                    id: openMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onPressed: (m) => openRip.trigger(m.x, m.y)
                                    onClicked: {
                                        root.closePopout();
                                        updaterWindow.activate();
                                    }
                                }
                            }
                        }
                    }
                }

                // Updated in place: the shell needs a restart to catch up
                StyledRect {
                    width: parent.width
                    visible: core.shellRestartNeeded
                    height: visible ? 40 : 0
                    radius: Theme.cornerRadius
                    color: Theme.withAlpha(Theme.primary, 0.14)

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: Theme.spacingS
                        anchors.rightMargin: Theme.spacingXS
                        spacing: Theme.spacingS

                        DIcon { name: "refresh"; size: 17; color: Theme.primary }
                        StyledText { Layout.fillWidth: true; text: Tr.t("Restart the shell to finish the update"); font.pixelSize: Theme.fontSizeSmall; color: Theme.surfaceText; elide: Text.ElideRight }
                        DButton {
                            buttonHeight: 26
                            horizontalPadding: Theme.spacingM
                            enabled: !core.shellRestartBlocked
                            text: Tr.t("Restart shell")
                            backgroundColor: Theme.buttonBg
                            textColor: Theme.buttonText
                            onClicked: core.restartShell()
                        }
                    }
                }

                // Reboot recommendation banner
                StyledRect {
                    id: popoutRebootBanner
                    width: parent.width
                    visible: core.rebootRecommended
                    height: visible ? 40 : 0
                    radius: Theme.cornerRadius
                    color: Theme.withAlpha(Theme.warning, 0.14)

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: Theme.spacingS
                        anchors.rightMargin: Theme.spacingXS
                        spacing: Theme.spacingS

                        DIcon { name: "restart_alt"; size: 17; color: Theme.warning }
                        StyledText { Layout.fillWidth: true; text: Backend.snapshotNotice || Tr.t("Computer restart recommended"); font.pixelSize: Theme.fontSizeSmall; color: Theme.surfaceText; elide: Text.ElideRight }
                        DButton {
                            buttonHeight: 26
                            horizontalPadding: Theme.spacingM
                            enabled: !core.rebootBlocked
                            text: core.confirmReboot ? Tr.t("Confirm?") : Tr.t("Restart")
                            backgroundColor: core.confirmReboot ? Theme.error : Theme.buttonBg
                            textColor: core.confirmReboot ? Ui.onColor(Theme.error) : Theme.buttonText
                            onClicked: core.requestReboot()
                        }
                    }
                }

                // The run dashboard, small (PopoutDashboard.qml): by path, so
                // a shell that updated the plugin in place and cannot find the
                // file keeps the list below until it restarts. Off with the
                // window's dashboard (Settings › Update dashboard).
                Loader {
                    id: popoutDash
                    width: parent.width
                    height: shown ? item.implicitHeight : 0
                    active: root.pluginData.dashboardView !== false
                    source: active ? Qt.resolvedUrl("PopoutDashboard.qml") : ""
                    visible: shown
                    readonly property bool shown: status === Loader.Ready && item !== null && item.hasContent === true
                    onLoaded: {
                        item.widgetRoot = core;
                        item.engine = engine;
                        item.openRequested.connect(id => root.openRunStory(id));
                    }
                }

                // Progress block while running
                StyledRect {
                    id: popoutProgress
                    width: parent.width
                    visible: engine.phase !== "idle" && !popoutDash.shown
                    height: visible ? progressContent.implicitHeight + Theme.spacingM * 2 : 0
                    radius: Theme.cornerRadius
                    color: Ui.cardSurface
                    border.width: 0

                    Column {
                        id: progressContent
                        anchors.fill: parent
                        anchors.margins: Theme.spacingM
                        spacing: Theme.spacingXS

                        PhaseIndicator {
                            anchors.horizontalCenter: parent.horizontalCenter
                            step: engine.phaseStep
                            running: engine.running || engine.phase === "verifying"
                            failed: engine.failedCount > 0
                            compact: true
                        }

                        StyledText {
                            width: parent.width
                            text: {
                                if (engine.running) {
                                    const current = engine.currentItem ? " · " + store.prettyId(engine.currentItem) : "";
                                    return engine.phaseLabel + current;
                                }
                                if (engine.phase === "done")
                                    return Tr.t("%1 updated").arg(engine.completedCount) + (engine.failedCount > 0 ? ", " + Tr.t("%1 failed").arg(engine.failedCount) : "");
                                return engine.phaseLabel;
                            }
                            font.pixelSize: Theme.fontSizeSmall - 1
                            color: Theme.surfaceVariantText
                            elide: Text.ElideMiddle
                            horizontalAlignment: Text.AlignHCenter
                        }

                        StyledText {
                            width: parent.width
                            visible: engine.running && engine.progressDetail !== ""
                            text: engine.progressDetail
                            font.pixelSize: Theme.fontSizeSmall - 1
                            color: Theme.surfaceVariantText
                            elide: Text.ElideRight
                            horizontalAlignment: Text.AlignHCenter
                        }
                    }
                }

                // --- Updates List Section Container ---
                StyledRect {
                    id: updatesListContainer
                    width: parent.width
                    visible: core.popoutModel.length > 0 && !popoutDash.shown
                    height: Math.min(300, 34 + (core.popoutModel.length * 44) + Theme.spacingM * 2)
                    radius: Theme.cornerRadius
                    // The rows it holds are containers already; a box around
                    // them is a tonal level the popout cannot afford at this
                    // size. The header card above it still has one.
                    color: "transparent"
                    border.width: 0

                    Column {
                        id: compactContentCol
                        anchors.fill: parent
                        anchors.margins: Theme.spacingM
                        spacing: Theme.spacingS

                        // Section Header
                        RowLayout {
                            width: parent.width
                            spacing: Theme.spacingXS

                            DIcon { name: "system_update"; size: 14; color: Theme.surfaceText }
                            StyledText { text: Tr.t("Available Updates"); font.pixelSize: Theme.fontSizeSmall; font.weight: Font.Bold; color: Theme.surfaceText; Layout.fillWidth: true }
                            Rectangle {
                                visible: core.effectiveCount > 0
                                Layout.preferredHeight: 18
                                Layout.preferredWidth: updateBadgeText.implicitWidth + 12
                                radius: 9
                                color: Theme.withAlpha(Theme.primary, 0.2)
                                StyledText { id: updateBadgeText; anchors.centerIn: parent; text: String(core.effectiveCount); font.pixelSize: Theme.fontSizeSmall - 2; font.weight: Font.Bold; color: Theme.primary }
                            }
                        }

                        DListView {
                            id: compactList
                            Component.onCompleted: Ui.softenScrollbar(compactList)
                            width: parent.width
                            height: Math.max(0, parent.height - 30)
                            clip: true
                            spacing: 2
                            model: core.popoutModel

                            delegate: Item {
                                id: compactRow

                                required property var modelData
                                required property int index

                                readonly property var info: store.infoFor(modelData)
                                readonly property var itemState: engine.stateFor(modelData)
                                readonly property string displayName: store.displayName(modelData)
                                readonly property int totalCount: core.popoutModel.length
                                readonly property bool isFirst: index === 0
                                readonly property bool isLast: index === totalCount - 1
                                readonly property bool isActive: !!(updaterWindow && updaterWindow.updatesDialog && updaterWindow.updatesDialog.showing && updaterWindow.updatesDialog.rowData && updaterWindow.updatesDialog.rowData.pkg && updaterWindow.updatesDialog.rowData.pkg.name === modelData.name)

                                width: compactList.width
                                height: 42

                                Rectangle {
                                    id: dlBg
                                    anchors.fill: parent

                                    property real innerRadius: 6
                                    property real outerRadius: 12
                                    // Hover is a state layer and nothing more; the shape answers a press, and
                                    // stays changed while the row is selected (M3 Expressive, as DMS does it, #22)
                                    property bool hovered: rowMa.containsMouse || compactRow.isActive
                                    property bool morphed: rowMa.pressed || compactRow.isActive

                                    property real tlr: morphed ? 21 : (isFirst ? outerRadius : innerRadius)
                                    property real trr: morphed ? 21 : (isFirst ? outerRadius : innerRadius)
                                    property real blr: morphed ? 21 : (isLast ? outerRadius : innerRadius)
                                    property real brr: morphed ? 21 : (isLast ? outerRadius : innerRadius)

                                    topLeftRadius: tlr
                                    topRightRadius: trr
                                    bottomLeftRadius: blr
                                    bottomRightRadius: brr

                                    Behavior on topLeftRadius { NumberAnimation { duration: Theme.mediumDuration; easing.type: Easing.OutQuad } }
                                    Behavior on topRightRadius { NumberAnimation { duration: Theme.mediumDuration; easing.type: Easing.OutQuad } }
                                    Behavior on bottomLeftRadius { NumberAnimation { duration: Theme.mediumDuration; easing.type: Easing.OutQuad } }
                                    Behavior on bottomRightRadius { NumberAnimation { duration: Theme.mediumDuration; easing.type: Easing.OutQuad } }

                                    // The active row takes the accent in its fill, not an
                                    // outline (#28)
                                    color: Ui.rowFill(hovered, compactRow.isActive)

                                    Behavior on color { ColorAnimation { duration: Theme.popoutAnimationDuration } }
                                }

                                DRipple {
                                    id: dlRip
                                    anchors.fill: parent
                                    cornerRadius: dlBg.topLeftRadius
                                    rippleColor: Theme.primary
                                }

                                MouseArea {
                                    id: rowMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onPressed: (m) => dlRip.trigger(m.x, m.y)
                                    onClicked: {
                                        root.closePopout();
                                        updaterWindow.activate();
                                        updaterWindow.openUpdateDetails({ pkg: compactRow.modelData }, compactRow.info);
                                    }
                                }

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: Theme.spacingM
                                    anchors.rightMargin: Theme.spacingM
                                    spacing: Theme.spacingS

                                    Item {
                                        id: rowThumb
                                        width: 28
                                        height: 28
                                        Layout.alignment: Qt.AlignVCenter

                                        Rectangle {
                                            anchors.fill: parent
                                            color: Ui.cardSurface
                                            radius: height / 2
                                        }

                                        Image {
                                            id: rowLogo
                                            anchors.fill: parent
                                            source: (compactRow.info && compactRow.info.icon) ? "file://" + compactRow.info.icon : ""
                                            // Rendered at the size it is shown: left to its own, an SVG
                                            // logo is drawn at hundreds of pixels and shrunk unfiltered
                                            sourceSize.width: width
                                            sourceSize.height: height
                                            layer.enabled: Ui.tintAppIcons
                                            layer.effect: TintedIconEffect {}
                                        }

                                        DIcon {
                                            anchors.centerIn: parent
                                            visible: rowLogo.status !== Image.Ready
                                            name: compactRow.modelData.repo === "dmsplugin" ? (compactRow.modelData.icon || "extension") : (compactRow.modelData.repo === "flatpak" ? "apps" : Ui.sourceIcon(compactRow.modelData.repo))
                                            size: 16
                                            color: rowMa.containsMouse ? Theme.primary : (Ui.tintAppIcons ? Theme.primary : Theme.surfaceVariantText)
                                            Behavior on color { ColorAnimation { duration: Theme.mediumDuration } }
                                        }
                                    }

                                    StyledText {
                                        Layout.fillWidth: true
                                        Layout.alignment: Qt.AlignVCenter
                                        text: compactRow.displayName
                                        font.pixelSize: Theme.fontSizeSmall
                                        color: rowMa.containsMouse ? Theme.surfaceText : Theme.surfaceVariantText
                                        elide: Text.ElideRight
                                        maximumLineCount: 1
                                        Behavior on color { ColorAnimation { duration: Theme.mediumDuration } }
                                    }

                                    Item {
                                        id: statusIndicator
                                        width: 90
                                        height: 20
                                        Layout.alignment: Qt.AlignVCenter

                                        StyledText {
                                            anchors.right: parent.right
                                            anchors.verticalCenter: parent.verticalCenter
                                            visible: !compactRow.itemState || compactRow.itemState.status === "pending"
                                            text: Ui.versionLabel(compactRow.modelData.toVersion) || (compactRow.info && compactRow.info.releases && compactRow.info.releases.length > 0 && compactRow.info.releases[0].newer ? compactRow.info.releases[0].version : "")
                                            font.pixelSize: Theme.fontSizeSmall - 1
                                            color: Theme.primary
                                            elide: Text.ElideMiddle
                                            width: parent.width
                                            horizontalAlignment: Text.AlignRight
                                        }

                                        StyledText {
                                            anchors.right: parent.right
                                            anchors.verticalCenter: parent.verticalCenter
                                            visible: compactRow.itemState && compactRow.itemState.status === "active"
                                            text: compactRow.itemState ? Math.round((compactRow.itemState.fraction || 0) * 100) + "%" : ""
                                            font.pixelSize: Theme.fontSizeSmall - 1
                                            font.weight: Font.Medium
                                            color: Theme.primary
                                        }

                                        DIcon {
                                            anchors.right: parent.right
                                            anchors.verticalCenter: parent.verticalCenter
                                            visible: compactRow.itemState && compactRow.itemState.status === "done"
                                            name: compactRow.itemState && compactRow.itemState.staged ? "restart_alt" : "check_circle"
                                            size: 16
                                            color: compactRow.itemState && compactRow.itemState.staged ? Theme.warning : Theme.success
                                        }

                                        DIcon {
                                            anchors.right: parent.right
                                            anchors.verticalCenter: parent.verticalCenter
                                            visible: compactRow.itemState && compactRow.itemState.status === "error"
                                            name: "error"
                                            size: 16
                                            color: Ui.failColor
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // Empty state
                StyledRect {
                    id: popoutEmptyContainer
                    width: parent.width
                    height: 240
                    visible: core.popoutModel.length === 0 && !popoutDash.shown
                    radius: Theme.cornerRadius
                    color: Theme.withAlpha(Ui.chipSurface, 0.45)
                    border.width: 0

                    MouseArea {
                        id: emptyStateArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: SystemUpdateService.isChecking ? Qt.ArrowCursor : Qt.PointingHandCursor
                        onClicked: {
                            if (!SystemUpdateService.isChecking && !engine.running)
                                SystemUpdateService.checkForUpdates();
                        }
                    }

                    Column {
                        anchors.centerIn: parent
                        spacing: Theme.spacingS

                        Item {
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: Math.round(48 * 1.87)
                            height: Math.round(48 * 1.87)

                            Rectangle {
                                anchors.centerIn: parent
                                width: 48
                                height: 48
                                radius: width / 2
                                color: {
                                    if (Theme.isLightMode)
                                        return emptyStateArea.containsMouse && !SystemUpdateService.isChecking ? Qt.darker(Theme.primary, 1.15) : Theme.primary;
                                    return emptyStateArea.containsMouse && !SystemUpdateService.isChecking ? Theme.withAlpha(Theme.primary, 0.12) : "transparent";
                                }

                                Behavior on color { ColorAnimation { duration: Theme.shortDuration } }
                            }

                            PulseRings {
                                id: popoutPulse
                                anchors.fill: parent
                                running: SystemUpdateService.isChecking
                            }

                            Image {
                                id: popoutLogoImage
                                anchors.centerIn: parent
                                width: 34
                                height: 34
                                source: core.dankLogoPath !== "" ? "file://" + core.dankLogoPath : ""
                                sourceSize.width: 68
                                sourceSize.height: 68
                                fillMode: Image.PreserveAspectFit
                                asynchronous: true
                                scale: popoutPulse.breath
                                visible: status === Image.Ready && (SystemUpdateService.isChecking || !emptyStateArea.containsMouse)
                            }

                            DIcon {
                                id: popoutEmptyIcon
                                anchors.centerIn: parent
                                visible: !popoutLogoImage.visible
                                scale: popoutPulse.breath
                                name: (SystemUpdateService.isChecking || emptyStateArea.containsMouse) ? "refresh" : SystemUpdateService.hasError ? "error" : "task_alt"
                                size: 40
                                color: {
                                    if (Theme.isLightMode)
                                        return "white";
                                    if (SystemUpdateService.isChecking || emptyStateArea.containsMouse)
                                        return Theme.primary;
                                    return SystemUpdateService.hasError ? Ui.failColor : Theme.success;
                                }
                            }
                        }

                        StyledText {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: {
                                if (SystemUpdateService.isChecking)
                                    return Tr.t("Checking for updates…");
                                if (emptyStateArea.containsMouse)
                                    return Tr.t("Check for updates");
                                if (SystemUpdateService.hasError)
                                    return Tr.t("Check failed");
                                return Backend.hasPendingSnapshot ? Tr.t("A restart is needed") : Tr.t("Your system is up to date!");
                            }
                            font.pixelSize: Theme.fontSizeMedium
                            color: SystemUpdateService.hasError && !SystemUpdateService.isChecking && !emptyStateArea.containsMouse ? Ui.failColor : Theme.surfaceText
                        }

                        StyledText {
                            anchors.horizontalCenter: parent.horizontalCenter
                            visible: emptyStateArea.containsMouse && !SystemUpdateService.isChecking && core.lastUpdateUnix > 0
                            text: Tr.t("Updated %1").arg(core.formatAgo(core.lastUpdateUnix))
                            font.pixelSize: Theme.fontSizeSmall
                            color: Theme.surfaceVariantText
                        }
                    }
                }

                // Footer actions: Update All is the popout's one filled button,
                // Details sits beside it as a tonal one (#28)
                Row {
                    id: popoutButtons
                    width: parent.width
                    height: 42
                    spacing: Theme.spacingS
                    visible: (core.canRunUpdates && core.effectiveCount > 0 && !(engine.phase !== "idle" && !engine.running && SystemUpdateService.isChecking)) || engine.running

                    // Update All / Cancel / Confirm
                    Rectangle {
                        id: updateAllBtn
                        property bool isHovered: updateAllMa.containsMouse
                        readonly property bool busyRun: engine.running || engine.deferred
                        readonly property string btnText: {
                            if (busyRun)
                                return Tr.t("Cancel");
                            if (core.confirmArmed)
                                return Tr.t("Confirm?");
                            return Tr.t("Update All") + (core.updateSizeText !== "" ? " · " + core.updateSizeText : "");
                        }
                        readonly property string btnIcon: busyRun ? "close" : (core.confirmArmed ? "help" : "download")
                        // Cancelling a run stays tonal (red ink): a filled red
                        // button for the whole of a run would shout
                        readonly property string kind: busyRun ? "dangerTonal" : (core.confirmArmed ? "warning" : "filled")
                        readonly property color btnBaseColor: Ui.buttonInk(kind)

                        width: (parent.width - parent.spacing) / 2
                        height: parent.height

                        color: Ui.buttonFill(kind, isHovered)

                        radius: updateAllMa.pressed ? (height / 2) : Theme.cornerRadius
                        Behavior on radius { NumberAnimation { duration: Theme.extraLongDuration; easing.type: Easing.OutExpo } }
                        Behavior on color { ColorAnimation { duration: Theme.mediumDuration } }

                        scale: updateAllMa.pressed ? 0.94 : 1.0
                        Behavior on scale { NumberAnimation { duration: Theme.mediumDuration; easing.type: Easing.OutBack } }

                        DRipple { id: updateAllRip; anchors.fill: parent; cornerRadius: parent.radius; rippleColor: updateAllBtn.btnBaseColor }

                        MouseArea {
                            id: updateAllMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onPressed: (m) => updateAllRip.trigger(m.x, m.y)
                            onClicked: {
                                if (updateAllBtn.busyRun) {
                                    engine.cancel();
                                } else {
                                    core.requestUpdateAll();
                                }
                            }
                        }

                        RowLayout {
                            anchors.centerIn: parent
                            spacing: Theme.spacingXS

                            DIcon {
                                name: updateAllBtn.btnIcon
                                size: 18
                                color: updateAllBtn.btnBaseColor
                                Layout.alignment: Qt.AlignVCenter
                            }

                            StyledText {
                                text: updateAllBtn.btnText
                                font.pixelSize: Theme.fontSizeSmall
                                font.weight: Font.DemiBold
                                color: updateAllBtn.btnBaseColor
                                Layout.alignment: Qt.AlignVCenter
                            }
                        }
                    }

                    // Details
                    Rectangle {
                        id: detailsBtn
                        property bool isHovered: detailsMa.containsMouse

                        width: (parent.width - parent.spacing) / 2
                        height: parent.height

                        color: Ui.buttonFill("tonal", isHovered)

                        radius: detailsMa.pressed ? (height / 2) : Theme.cornerRadius
                        Behavior on radius { NumberAnimation { duration: Theme.extraLongDuration; easing.type: Easing.OutExpo } }
                        Behavior on color { ColorAnimation { duration: Theme.mediumDuration } }

                        scale: detailsMa.pressed ? 0.94 : 1.0
                        Behavior on scale { NumberAnimation { duration: Theme.mediumDuration; easing.type: Easing.OutBack } }

                        DRipple { id: detailsRip; anchors.fill: parent; cornerRadius: parent.radius; rippleColor: Ui.buttonInk("tonal") }

                        MouseArea {
                            id: detailsMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onPressed: (m) => detailsRip.trigger(m.x, m.y)
                            onClicked: {
                                root.closePopout();
                                updaterWindow.activate();
                            }
                        }

                        RowLayout {
                            anchors.centerIn: parent
                            spacing: Theme.spacingXS

                            DIcon {
                                name: "open_in_new"
                                size: 18
                                color: Ui.buttonInk("tonal")
                                Layout.alignment: Qt.AlignVCenter
                                rotation: detailsBtn.isHovered ? 45 : 0
                                Behavior on rotation { NumberAnimation { duration: Theme.popoutAnimationDuration; easing.type: Easing.OutBack } }
                                Behavior on color { ColorAnimation { duration: Theme.mediumDuration } }
                            }

                            StyledText {
                                text: Tr.t("Details")
                                font.pixelSize: Theme.fontSizeSmall
                                font.weight: Font.DemiBold
                                color: Ui.buttonInk("tonal")
                                Layout.alignment: Qt.AlignVCenter
                                Behavior on color { ColorAnimation { duration: Theme.mediumDuration } }
                            }
                        }
                    }
                }
            }
        }
    }
}
