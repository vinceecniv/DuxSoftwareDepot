import QtQuick
import Quickshell.Io

// Installs a list of apps from any mix of sources, one after the other.
//
// System packages go first and together: one transaction, one password. What
// the package manager would refuse is found beforehand by planning it, which
// needs no password, so one bad name does not take the others down with it.
// Everything else goes app by app, and a failure moves on to the next.
Item {
    id: run

    property bool running: false
    property bool stopping: false      // no further app is started
    // key → {status: "waiting"|"active"|"done"|"error", reason, staged}
    property var outcomes: ({})
    property string currentName: ""
    property real fraction: 0          // of what is being installed now
    property int total: 0
    // The system pass goes first. Its result has to survive a later
    // Flatpak's "done", but the Flatpak itself is ready to use.
    property bool staged: false
    readonly property int finishedCount: Object.values(outcomes).filter(s => s.status === "done" || s.status === "error").length

    signal finished(var done, var failed)

    property var _apps: []
    property var _steps: []            // [{kind, apps}]
    property var _step: null
    property string _error: ""
    property real _bytes: 0
    property var _toPlan: []           // groups of system apps still to plan
    property var _good: []
    property var _bad: []              // [{app, reason}]
    property var _newCopr: []
    property bool _retried: false

    function helper(name) {
        return Qt.resolvedUrl("scripts/" + name).toString().replace("file://", "");
    }

    function isSystem(app) {
        return app.source.kind === "dnf" || app.source.kind === "copr";
    }

    // [{key, name, icon, source, options}]
    function start(apps) {
        if (running || apps.length === 0)
            return;
        _apps = apps;
        total = apps.length;
        stopping = false;
        staged = false;
        const waiting = {};
        for (const app of apps)
            waiting[app.key] = { status: "waiting", reason: "" };
        outcomes = waiting;
        const system = apps.filter(isSystem);
        const steps = apps.filter(app => !isSystem(app)).map(app => ({ kind: app.source.kind, apps: [app] }));
        if (system.length > 0)
            steps.unshift({ kind: "system", apps: system });
        // What a Copr has can only be planned once it is on, which is part
        // of installing it
        _newCopr = system.filter(app => app.source.kind === "copr" && app.source.enabled !== true);
        const known = system.filter(app => _newCopr.indexOf(app) < 0);
        _retried = false;
        _good = [];
        _bad = [];
        _toPlan = known.length > 1 ? [known] : [];
        if (known.length <= 1)
            _good = known;
        else
            steps.unshift({ kind: "plan", apps: [] });
        _steps = steps;
        running = true;
        _next();
    }

    function stop() {
        stopping = true;
    }

    function _mark(apps, status, reason) {
        const next = Object.assign({}, outcomes);
        for (const app of apps)
            next[app.key] = { status: status, reason: reason || "", staged: staged && status === "done" && isSystem(app) };
        outcomes = next;
    }

    function _next() {
        if (stopping || _steps.length === 0) {
            const done = _apps.filter(app => outcomes[app.key].status === "done");
            const failed = _apps.filter(app => outcomes[app.key].status === "error").map(app => Object.assign({ reason: outcomes[app.key].reason }, app));
            const left = {};
            for (const key in outcomes)
                if (outcomes[key].status !== "waiting")
                    left[key] = outcomes[key];
            outcomes = left;
            running = false;
            currentName = "";
            finished(done, failed);
            return;
        }
        _step = _steps[0];
        _steps = _steps.slice(1);
        _error = "";
        _bytes = 0;
        fraction = 0;
        if (_step.kind === "plan") {
            _plan();
            return;
        }
        let apps = _step.apps;
        if (_step.kind === "system") {
            apps = _good.concat(_newCopr);
            // One that cannot go in says so on its own row; the rest carry on
            for (const app of apps.filter(app => !Backend.canInstallSource(app.source)))
                _mark([app], "error", Backend.pendingChange(app.source.ref) ? Tr.t("takes effect after reboot") : Tr.t("Not available for this system"));
            apps = apps.filter(app => Backend.canInstallSource(app.source));
            if (apps.length === 0) {
                _next();
                return;
            }
        }
        _step.apps = apps;
        _mark(apps, "active");
        currentName = apps.map(app => app.name).join(", ");
        proc.command = _command(_step);
        proc.running = true;
    }

    function _command(step) {
        const app = step.apps[0];
        const source = app.source;
        switch (step.kind) {
        case "system": {
            const projects = Array.from(new Set(step.apps.filter(a => _newCopr.indexOf(a) >= 0).map(a => a.source.project)));
            return Backend.listInstallCommand(projects, step.apps.map(a => a.source.ref));
        }
        case "flatpak":
            return [Backend.python, helper("flatpak_helper.py"), "install", source.source, source.ref];
        case "appimage":
            return [Backend.python, helper("appimage.py"), "--install-source", app.name, JSON.stringify({
                repo: source.repo,
                pattern: source.pattern || "",
                prerelease: source.prerelease === true,
                file: source.file || "",
                options: app.options || ""
            })];
        case "brew":
            return [Backend.python, helper("brew_helper.py"), "--install", source.ref];
        default:
            return [Backend.python, helper("snap_helper.py"), "--install", source.ref].concat(source.classic === true ? ["--classic"] : []);
        }
    }

    // Halves what cannot be planned until the culprits are alone. When that
    // leaves nothing, planning itself is what does not work here, and the
    // package manager gets to say so.
    function _plan() {
        if (_toPlan.length === 0) {
            if (_good.length === 0 && !_retried)
                _good = _bad.map(b => b.app);
            else
                for (const b of _bad)
                    _mark([b.app], "error", b.reason);
            _next();
            return;
        }
        _error = "";
        proc.command = Backend.planCommand("install", _toPlan[0].map(app => app.source.ref));
        proc.running = true;
    }

    function _planned(ok) {
        const group = _toPlan[0];
        const rest = _toPlan.slice(1);
        if (ok)
            _good = _good.concat(group);
        else if (group.length === 1)
            _bad = _bad.concat([{ app: group[0], reason: _error }]);
        else
            rest.unshift(group.slice(0, group.length >> 1), group.slice(group.length >> 1));
        _toPlan = rest;
        _plan();
    }

    function _event(event) {
        switch (event.event) {
        case "plan":
            _bytes = event.totalDownloadBytes || 0;
            break;
        case "error":
        case "op-error":
            _error = event.message || _error;
            break;
        case "op-start":
            if (event.phase === "install" && event.total > 0)
                fraction = Math.max(fraction, 0.6 + 0.4 * Math.max(0, event.index - 1) / event.total);
            break;
        case "op-progress":
            fraction = Math.max(fraction, Math.min(1, event.fraction || 0));
            break;
        case "progress":
            if (_step.kind === "system") {
                if (event.totalTransferred !== undefined && _bytes > 0)
                    fraction = Math.max(fraction, 0.6 * Math.min(1, event.totalTransferred / _bytes));
            } else {
                fraction = Math.max(fraction, Math.min(1, (event.percent || 0) / 100));
            }
            break;
        case "transaction":
            fraction = Math.max(fraction, (event.percent || 0) / 100);
            break;
        case "done":
            if (_step.kind === "system")
                Backend.noteNativeResult(event);
            if (event.staged === true)
                staged = true;
            break;
        }
    }

    Process {
        id: proc

        stdout: SplitParser {
            onRead: line => {
                if (line[0] !== "{")
                    return;
                try {
                    run._event(JSON.parse(line));
                } catch (e) {
                }
            }
        }

        onExited: (exitCode, exitStatus) => {
            if (run._step.kind === "plan") {
                Qt.callLater(run._planned, exitCode === 0);
                return;
            }
            // brew reports a failure without an exit code; the system's
            // helper has one, and also calls "already installed" an error
            const ok = exitCode === 0 && (run._error === "" || run._step.kind === "system");
            const refused = (exitCode === 126 || exitCode === 127) && run._error === "";
            // What a new Copr has was not known when this was planned, and one
            // name it lacks fails the lot. The Copr is on now, so plan again
            // and go on without the culprit.
            if (!ok && !refused && run._step.kind === "system" && run._newCopr.length > 0 && run._step.apps.length > 1 && !run._retried) {
                run._retried = true;
                run._newCopr = [];
                run._good = [];
                run._bad = [];
                run._toPlan = [run._step.apps];
                run._steps = [{ kind: "plan", apps: [] }, { kind: "system", apps: run._step.apps }].concat(run._steps);
                Qt.callLater(run._next);
                return;
            }
            run._mark(run._step.apps, ok ? "done" : "error", ok ? "" : refused ? Tr.t("the authorisation was refused") : (run._error || Tr.t("exit %1").arg(exitCode)));
            // Not from within the exit of the process about to be reused
            Qt.callLater(run._next);
        }
    }
}
