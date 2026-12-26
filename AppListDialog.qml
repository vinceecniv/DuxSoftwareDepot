import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Common
import qs.Modals.FileBrowser
import qs.DCommon.Widgets
import qs.Widgets

// Lists of apps: what was picked in the Install tab, what is on this computer,
// or what someone shared. All three are the same page with other buttons.
//
// The reading, writing and comparing is scripts/app_list.py's; an app here is
// one of its entries. The entries themselves are never changed, because the
// list view would start over from the top: what is picked, noted or switched
// is kept beside them, by key.
Item {
    id: dialog

    property bool showing: false
    property string page: "start"      // start | list
    property string mode: "basket"     // basket | installed | opened
    property bool loading: false
    property string message: ""
    property bool messageIsError: false
    property int skipped: 0
    property string sharedName: ""
    property string sharedAbout: ""

    property var apps: []
    property var picked: ({})
    property var chosen: ({})          // key → index in choices
    property var notes: ({})
    property var withOptions: ({})
    property string noteKey: ""        // whose note is being written
    property bool packagesOpen: false

    // Set by the Install tab
    property var basket: []
    property var runner: null
    property bool busyElsewhere: false

    signal installRequested(var apps)
    signal basketRemoved(string key)
    signal basketCleared()

    readonly property bool installing: runner !== null && runner.running
    readonly property var pickedApps: apps.filter(app => picked[keyOf(app.source)] === true)

    // ── Finding something in a long list ─────────────────────────────────
    property string query: ""
    property string only: ""           // a source's label, or "picked"
    // Taken when the filter is chosen: a row unticked there by mistake has to
    // stay in reach, and rows that move under the pointer are hard to use
    property var pickedThen: ({})
    readonly property bool searchable: apps.length > 8
    readonly property bool filtering: query.trim() !== "" || only !== ""
    readonly property var shown: {
        if (!filtering)
            return apps;
        const words = query.trim().toLowerCase().split(/\s+/);
        return apps.filter(app => {
            if (only === "picked" ? pickedThen[keyOf(app.source)] !== true : only !== "" && sourceLabel(app.source) !== only)
                return false;
            const text = [app.name, app.summary, app.source.ref, app.source.project].join(" ").toLowerCase();
            return words.every(word => text.indexOf(word) !== -1);
        });
    }
    readonly property var sourceCounts: {
        const counts = {};
        for (const app of apps)
            counts[sourceLabel(app.source)] = (counts[sourceLabel(app.source)] || 0) + 1;
        return Object.keys(counts).sort((a, b) => counts[b] - counts[a]).map(label => ({ label: label, count: counts[label] }));
    }

    function filterBy(what) {
        if (what === "picked")
            pickedThen = picked;
        only = what;
    }

    function clearFilter() {
        searchBox.text = "";
        only = "";
    }

    readonly property int packageCount: shown.filter(app => app.group === "package").length
    // What a search finds is not left behind a closed heading
    readonly property bool packagesShown: packagesOpen || filtering
    readonly property var rows: {
        const out = shown.filter(app => app.group !== "package");
        if (packageCount === 0)
            return out;
        out.push({ heading: true });
        return packagesShown ? out.concat(shown.filter(app => app.group === "package")) : out;
    }

    readonly property string scriptPath: Qt.resolvedUrl("scripts/app_list.py").toString().replace("file://", "")

    // As key_of in app_list.py
    function keyOf(source) {
        return source.kind + "|" + (source.project || "") + "|" + (source.ref || "").toLowerCase();
    }

    function sourceOf(app) {
        const index = chosen[keyOf(app.source)];
        return index === undefined ? app.source : app.choices[index];
    }

    function sourceLabel(source) {
        switch (source.kind) {
        case "flatpak": {
            const remote = source.source || "flathub";
            return remote.charAt(0).toUpperCase() + remote.slice(1);
        }
        case "copr":
            return "Copr";
        case "appimage":
            return "AppImage";
        case "brew":
            return "Homebrew";
        case "snap":
            return "Snap";
        }
        const here = Backend.ostree ? "dnf" : Backend.backendId;
        const family = source.family || here;
        return family === here ? Backend.systemRepoLabel : ({ dnf: "Fedora", apt: "Debian", pacman: "Arch", zypper: "openSUSE" })[family];
    }

    // What there is to say about an app under its name, and how loudly
    function remark(app) {
        const own = sourceLabel(app.source);
        switch (app.status + ":" + (app.reason || "")) {
        case "installed:":
            return mode === "opened" ? Tr.t("You already have this one") : "";
        case "other:":
            return Tr.t("Installs from %1 on this computer").arg(sourceLabel(sourceOf(app)));
        case "other:samename":
            return Tr.t("Found here by name only: check that it is the right one");
        case "extra:copr":
            return Tr.t("Adds a software source made by an individual: %1").arg(app.source.project);
        case "extra:classic":
            return Tr.t("Runs without a sandbox, with full access to your files");
        case "missing:notfound":
            return app.source.repo ? Tr.t("Not available here. It came from %1.").arg(app.source.repo) : Tr.t("%1 does not have it").arg(own);
        case "missing:remote":
            return Tr.t("The source %1 is not set up on this computer").arg(own);
        case "missing:nobrew":
        case "missing:nosnap":
            return Tr.t("Needs %1, which is not on this computer").arg(own);
        case "missing:family":
        case "missing:nocopr":
            return Tr.t("Not available for this system");
        case "noshare:nosource":
            return Tr.t("Cannot be shared: where it comes from is not known");
        case "noshare:aur":
            return Tr.t("Packages from the AUR cannot be shared yet");
        case "noshare:norepo":
            return Tr.t("Cannot be shared: it is not in any software source");
        }
        return "";
    }

    function canPick(app) {
        return app.status !== "missing" && app.status !== "noshare" && !(mode === "opened" && app.status === "installed");
    }

    function setIn(name, key, value) {
        const next = Object.assign({}, dialog[name]);
        next[key] = value;
        dialog[name] = next;
    }

    function pick(app, on) {
        if (canPick(app) && !installing)
            setIn("picked", keyOf(app.source), on);
    }

    // What "Select all" ticks: not what adds a source or drops the sandbox,
    // and nothing that is out of sight
    readonly property var tickable: shown.filter(app => canPick(app) && app.status !== "extra" && (app.group !== "package" || packagesShown))
    // In a filtered list, one tick among many is no reason to offer "none"
    readonly property bool offersNone: filtering ? tickable.every(app => picked[keyOf(app.source)] === true) : pickedApps.length > 0

    function pickAll(on) {
        const next = Object.assign({}, picked);
        for (const app of on ? tickable : shown)
            next[keyOf(app.source)] = on;
        picked = next;
    }

    // As it goes to the installer or into a file
    function finalOf(app) {
        const key = keyOf(app.source);
        return Object.assign({}, app, {
            key: key,
            source: sourceOf(app),
            note: notes[key] !== undefined ? notes[key] : (app.note || ""),
            options: withOptions[key] === true ? app.options : ""
        });
    }

    function show(list, newMode) {
        mode = newMode;
        picked = {};
        chosen = {};
        notes = {};
        withOptions = {};
        noteKey = "";
        message = "";
        packagesOpen = false;
        clearFilter();
        // How an earlier list went says nothing about this one
        if (runner && !runner.running)
            runner.outcomes = {};
        apps = list;
        const on = {};
        for (const app of list)
            on[keyOf(app.source)] = canPick(app) && app.status !== "extra" && app.group !== "package";
        picked = on;
        page = "list";
    }

    // The + in the search results is what fills the selection; with nothing
    // in it there is a choice to make first
    function open() {
        showing = true;
        if (installing) {
            page = "list";
        } else if (basket.length > 0) {
            nameField.text = "";
            aboutField.text = "";
            skipped = 0;
            show(basket, "basket");
        } else {
            openStart();
        }
        forceActiveFocus();
    }

    function openStart() {
        page = "start";
        message = "";
        linkField.text = "";
    }

    function close() {
        showing = false;
    }

    function openList(where) {
        // The list being installed stays in view until it is done
        if (installing) {
            open();
            return;
        }
        showing = true;
        page = "start";
        ask(["open", where], "");
    }

    function openText(text) {
        const value = text.trim();
        if (value === "" || loading)
            return;
        if (/^(https?:\/\/|\/|~\/)\S+$/.test(value))
            ask(["open", value], "");
        else
            ask(["open", "-"], value);
    }

    function ask(args, input) {
        if (helperProcess.running)
            return;
        message = "";
        loading = true;
        helperProcess.input = input;
        helperProcess.command = [Backend.python, scriptPath].concat(args);
        helperProcess.stdinEnabled = true;
        helperProcess.running = true;
    }

    function content() {
        return JSON.stringify({
            name: nameField.text.trim(),
            description: aboutField.text.trim(),
            apps: pickedApps.map(finalOf)
        });
    }

    function say(text, isError) {
        message = text;
        messageIsError = isError === true;
    }

    function answered(result) {
        const asked = helperProcess.command[2];
        if (!result) {
            say(Tr.t("Could not be opened: %1").arg("app_list.py"), true);
        } else if (!result.ok) {
            say(result.code === "damaged" ? Tr.t("This list is damaged or incomplete. Copy all of the text.")
                : result.code === "newer" ? Tr.t("This list needs a newer version of this app.")
                : result.code === "http" ? Tr.t("Only links that start with https:// can be opened.")
                : result.code === "nolist" ? Tr.t("That is not a list of apps.")
                : asked === "save" ? Tr.t("Could not save the list: %1").arg(result.error)
                : Tr.t("Could not be opened: %1").arg(result.error), true);
        } else if (asked === "text") {
            Quickshell.execDetached(["dms", "cl", "copy", "--", result.text]);
            say(Tr.t("Copied. Paste it in a chat or on a forum."));
        } else if (asked === "save") {
            say(Tr.t("Saved to %1").arg(result.path));
        } else {
            sharedName = result.name || "";
            sharedAbout = result.description || "";
            nameField.text = "";
            aboutField.text = "";
            skipped = result.skipped || 0;
            show(result.apps, asked === "open" ? "opened" : "installed");
        }
    }

    // The installer's results stay on the rows; what is done need not be
    // installed a second time
    Connections {
        target: dialog.runner

        function onFinished(done, failed) {
            const next = Object.assign({}, dialog.picked);
            for (const app of done)
                next[app.key] = false;
            dialog.picked = next;
        }
    }

    Process {
        id: helperProcess

        property string input: ""

        onStarted: {
            write(input);
            stdinEnabled = false;
        }

        stdout: StdioCollector {
            onStreamFinished: {
                dialog.loading = false;
                let result = null;
                try {
                    result = JSON.parse(text);
                } catch (e) {
                }
                dialog.answered(result);
            }
        }
    }

    Loader {
        id: openPicker
        active: false
        sourceComponent: Component {
            FileBrowserModal {
                browserTitle: Tr.t("Open a list")
                fileExtensions: ["*.json", "*.txt"]
                onFileSelected: path => dialog.ask(["open", path], "")
            }
        }
    }

    Loader {
        id: savePicker
        active: false
        sourceComponent: Component {
            FileBrowserModal {
                browserTitle: Tr.t("Save the list")
                saveMode: true
                fileExtensions: ["*.json"]
                onFileSelected: path => dialog.ask(["save", /\.json$/i.test(path) ? path : path + ".json"], dialog.content())
            }
        }
    }

    function browse(loader, name) {
        loader.active = true;
        if (!loader.item)
            return;
        if (name)
            loader.item.defaultFileName = name;
        loader.item.open();
    }

    anchors.fill: parent
    visible: showing
    z: 100

    Keys.onEscapePressed: close()

    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, 0.45)

        MouseArea {
            anchors.fill: parent
            onClicked: dialog.close()
            onWheel: wheel => wheel.accepted = true
        }
    }

    Rectangle {
        id: card

        anchors.centerIn: parent
        width: Math.min(640, dialog.width - Theme.spacingL * 2)
        height: dialog.page === "start" ? startColumn.implicitHeight + header.implicitHeight + Theme.spacingL * 3 : Math.min(760, dialog.height - Theme.spacingL * 2, Math.max(360, header.height + listColumn.implicitHeight + (dialog.searchable ? 760 : appList.contentHeight) + Theme.spacingL * 3))
        radius: Theme.cornerRadius + 4
        color: Ui.cardSurface

        MouseArea {
            anchors.fill: parent
            onWheel: wheel => wheel.accepted = true
        }

        RowLayout {
            id: header
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Theme.spacingL
            spacing: Theme.spacingM

            DActionButton {
                visible: dialog.page === "list" && !dialog.installing
                buttonSize: 32
                iconName: "arrow_back"
                iconSize: 18
                iconColor: Theme.surfaceText
                onClicked: dialog.openStart()
            }

            StyledText {
                Layout.fillWidth: true
                text: dialog.page === "start" ? Tr.t("Lists of apps")
                    : dialog.mode === "basket" ? Tr.t("Your selection")
                    : dialog.mode === "installed" ? Tr.t("Apps on this computer")
                    : (dialog.sharedName || Tr.t("Shared list"))
                textFormat: Text.PlainText
                font.pixelSize: Theme.fontSizeLarge
                font.weight: Font.Bold
                color: Theme.surfaceText
                elide: Text.ElideRight
            }

            DSpinner {
                visible: dialog.loading
                size: 18
            }

            DActionButton {
                buttonSize: 28
                iconName: "close"
                iconSize: 16
                iconColor: Theme.surfaceVariantText
                onClicked: dialog.close()
            }
        }

        // ── Where to begin ───────────────────────────────────────────────────
        ColumnLayout {
            id: startColumn
            visible: dialog.page === "start"
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: header.bottom
            anchors.margins: Theme.spacingL
            spacing: Theme.spacingM

            StyledText {
                Layout.fillWidth: true
                text: Tr.t("One list can hold Flatpaks, system packages, AppImages and more, and also works on another distribution.")
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceVariantText
                wrapMode: Text.WordWrap
            }

            Repeater {
                model: [
                    {
                        icon: "add_shopping_cart",
                        title: Tr.t("Install several apps"),
                        text: Tr.t("Search as usual and press + for every app you want. Then install them together."),
                        run: () => dialog.close()
                    },
                    {
                        icon: "ios_share",
                        title: Tr.t("Share your apps"),
                        text: Tr.t("Make a list of the apps on this computer, for yourself or for someone else."),
                        run: () => dialog.ask(["installed"], "")
                    },
                    {
                        icon: "file_open",
                        title: Tr.t("Open a list"),
                        text: Tr.t("Choose a file. You see what is in it before anything is installed."),
                        run: () => dialog.browse(openPicker)
                    }
                ]

                delegate: Rectangle {
                    required property var modelData

                    Layout.fillWidth: true
                    implicitHeight: choiceRow.implicitHeight + Theme.spacingM * 2
                    radius: 12
                    color: Ui.rowFill(choiceMa.containsMouse, false)

                    RowLayout {
                        id: choiceRow
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.margins: Theme.spacingM
                        spacing: Theme.spacingM

                        DIcon {
                            name: modelData.icon
                            size: 24
                            color: Theme.primary
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2

                            StyledText {
                                text: modelData.title
                                font.pixelSize: Theme.fontSizeMedium
                                font.weight: Font.Medium
                                color: Theme.surfaceText
                            }

                            StyledText {
                                Layout.fillWidth: true
                                text: modelData.text
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.surfaceVariantText
                                wrapMode: Text.WordWrap
                            }
                        }
                    }

                    MouseArea {
                        id: choiceMa
                        anchors.fill: parent
                        hoverEnabled: true
                        enabled: !dialog.loading
                        cursorShape: Qt.PointingHandCursor
                        onClicked: modelData.run()
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacingS

                DTextField {
                    id: linkField
                    Layout.fillWidth: true
                    placeholderText: Tr.t("Or paste a link or a shared text here")
                    FieldPlaceholder {
                        text: Tr.t("Or paste a link or a shared text here")
                    }
                    onAccepted: dialog.openText(text)
                }

                DButton {
                    buttonHeight: 34
                    text: Tr.t("Open")
                    backgroundColor: Theme.buttonBg
                    textColor: Theme.buttonText
                    enabled: linkField.text.trim() !== "" && !dialog.loading
                    onClicked: dialog.openText(linkField.text)
                }
            }

            StyledText {
                Layout.fillWidth: true
                visible: dialog.message !== ""
                text: dialog.message
                textFormat: Text.PlainText
                font.pixelSize: Theme.fontSizeSmall
                color: dialog.messageIsError ? Theme.error : Theme.success
                wrapMode: Text.WordWrap
            }
        }

        // ── The list ─────────────────────────────────────────────────────────
        ColumnLayout {
            id: listColumn
            visible: dialog.page === "list"
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: header.bottom
            anchors.bottom: parent.bottom
            anchors.margins: Theme.spacingL
            anchors.topMargin: Theme.spacingM
            spacing: Theme.spacingS

            // A shared list's own words, or a place to write yours
            StyledText {
                Layout.fillWidth: true
                visible: dialog.mode === "opened" && dialog.sharedAbout !== ""
                text: dialog.sharedAbout
                textFormat: Text.PlainText
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceVariantText
                wrapMode: Text.WordWrap
                maximumLineCount: 4
                elide: Text.ElideRight
            }

            RowLayout {
                Layout.fillWidth: true
                visible: dialog.mode !== "opened" && !dialog.installing
                spacing: Theme.spacingS

                DTextField {
                    id: nameField
                    Layout.preferredWidth: 200
                    placeholderText: Tr.t("Name of the list")
                    FieldPlaceholder {
                        text: Tr.t("Name of the list")
                    }
                }

                DTextField {
                    id: aboutField
                    Layout.fillWidth: true
                    placeholderText: Tr.t("Description (optional)")
                    FieldPlaceholder {
                        text: Tr.t("Description (optional)")
                    }
                }
            }

            SearchField {
                id: searchBox
                Layout.fillWidth: true
                visible: dialog.searchable && !dialog.installing
                leftIconName: "search"
                showClearButton: true
                placeholderText: Tr.t("Search in this list…")
                FieldPlaceholder {
                    text: Tr.t("Search in this list…")
                }
                onTextChanged: dialog.query = text
                Keys.onEscapePressed: event => {
                    if (text !== "")
                        clear();
                    else
                        event.accepted = false;
                }
            }

            Flow {
                Layout.fillWidth: true
                visible: searchBox.visible
                spacing: Theme.spacingXS

                Repeater {
                    model: [{ key: "", text: Tr.t("All") }].concat(dialog.sourceCounts.length > 1 ? dialog.sourceCounts.map(s => ({ key: s.label, text: s.label + " · " + s.count })) : [], [{ key: "picked", text: Tr.t("Selected") }])

                    Rectangle {
                        id: chip
                        required property var modelData
                        readonly property bool current: dialog.only === modelData.key

                        implicitWidth: chipText.implicitWidth + 24
                        implicitHeight: 28
                        radius: 14
                        color: current ? Theme.buttonBg : Theme.withAlpha(Theme.surfaceVariantText, filterMa.containsMouse ? 0.22 : 0.12)

                        StyledText {
                            id: chipText
                            anchors.centerIn: parent
                            text: chip.modelData.text
                            textFormat: Text.PlainText
                            font.pixelSize: Theme.fontSizeSmall
                            color: chip.current ? Theme.buttonText : Theme.surfaceText
                        }

                        MouseArea {
                            id: filterMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: dialog.filterBy(chip.modelData.key)
                        }
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacingS

                StyledText {
                    Layout.fillWidth: true
                    text: Tr.t("%1 of %2 selected").arg(dialog.pickedApps.length).arg(dialog.apps.length)
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.surfaceVariantText
                }

                DButton {
                    visible: !dialog.installing
                    buttonHeight: 26
                    variant: "text"
                    enabled: dialog.tickable.length > 0 || dialog.offersNone
                    text: dialog.offersNone && enabled ? Tr.t("Select none") : Tr.t("Select all")
                    onClicked: dialog.pickAll(!dialog.offersNone)
                }
            }

            DListView {
                id: appList
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                spacing: 2
                model: dialog.rows
                Component.onCompleted: Ui.softenScrollbar(appList)

                StyledText {
                    anchors.centerIn: parent
                    width: parent.width - Theme.spacingL * 2
                    visible: dialog.filtering && dialog.rows.length === 0
                    text: dialog.query.trim() !== "" ? Tr.t("No results for \"%1\"").arg(dialog.query.trim()) : Tr.t("Nothing selected yet")
                    textFormat: Text.PlainText
                    font.pixelSize: Theme.fontSizeMedium
                    color: Theme.surfaceVariantText
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                }

                delegate: Loader {
                    required property var modelData
                    required property int index

                    width: appList.width
                    sourceComponent: modelData.heading ? packagesHeading : appRow
                }
            }

            StyledText {
                Layout.fillWidth: true
                visible: dialog.skipped > 0 && dialog.mode === "opened"
                text: Tr.t("Left out because they could not be read: %1").arg(dialog.skipped)
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.warning
                wrapMode: Text.WordWrap
            }

            StyledText {
                Layout.fillWidth: true
                visible: dialog.message !== ""
                text: dialog.message
                textFormat: Text.PlainText
                font.pixelSize: Theme.fontSizeSmall
                color: dialog.messageIsError ? Theme.error : Theme.success
                wrapMode: Text.WordWrap
            }

            // What the run is doing
            ColumnLayout {
                Layout.fillWidth: true
                visible: dialog.installing
                spacing: Theme.spacingXS

                StyledText {
                    Layout.fillWidth: true
                    text: dialog.installing ? Tr.t("%1 of %2 done").arg(dialog.runner.finishedCount).arg(dialog.runner.total)
                        + (dialog.runner.currentName !== "" ? " · " + dialog.runner.currentName : "") : ""
                    textFormat: Text.PlainText
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.surfaceText
                    elide: Text.ElideRight
                }

                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: 4
                    radius: 2
                    color: Theme.withAlpha(Theme.primary, 0.2)

                    Rectangle {
                        height: parent.height
                        radius: 2
                        color: Theme.primary
                        width: dialog.installing ? parent.width * Math.min(1, (dialog.runner.finishedCount + dialog.runner.fraction * Object.values(dialog.runner.outcomes).filter(s => s.status === "active").length) / Math.max(1, dialog.runner.total)) : 0
                        Behavior on width { NumberAnimation { duration: Theme.longDuration } }
                    }
                }
            }

            Flow {
                Layout.fillWidth: true
                layoutDirection: Qt.RightToLeft
                spacing: Theme.spacingS

                DButton {
                    visible: dialog.mode !== "installed" && !dialog.installing
                    buttonHeight: 34
                    iconName: "download"
                    iconSize: 16
                    text: Tr.t("Install") + " (" + dialog.pickedApps.length + ")"
                    backgroundColor: Theme.buttonBg
                    textColor: Theme.buttonText
                    enabled: dialog.pickedApps.length > 0 && !dialog.busyElsewhere && dialog.pickedApps.every(app => Backend.canInstallSource(dialog.sourceOf(app)))
                    onClicked: {
                        dialog.message = "";
                        dialog.installRequested(dialog.pickedApps.map(dialog.finalOf));
                    }
                }

                DButton {
                    visible: dialog.installing
                    buttonHeight: 34
                    variant: "tonal"
                    text: Tr.t("Stop after this one")
                    enabled: dialog.installing && !dialog.runner.stopping
                    onClicked: dialog.runner.stop()
                }

                DButton {
                    visible: dialog.mode !== "opened" && !dialog.installing
                    buttonHeight: 34
                    variant: dialog.mode === "installed" ? "filled" : "tonal"
                    iconName: "content_copy"
                    iconSize: 16
                    text: Tr.t("Copy as text")
                    enabled: dialog.pickedApps.length > 0 && !dialog.loading
                    onClicked: dialog.ask(["text"], dialog.content())
                }

                DButton {
                    visible: dialog.mode !== "opened" && !dialog.installing
                    buttonHeight: 34
                    variant: "tonal"
                    iconName: "save"
                    iconSize: 16
                    text: Tr.t("Save as file")
                    enabled: dialog.pickedApps.length > 0 && !dialog.loading
                    onClicked: dialog.browse(savePicker, (nameField.text.trim().replace(/[\/\s]+/g, "-") || "apps") + ".json")
                }

                DButton {
                    visible: dialog.mode === "basket" && !dialog.installing
                    buttonHeight: 34
                    variant: "text"
                    text: Tr.t("Clear")
                    onClicked: {
                        dialog.basketCleared();
                        dialog.close();
                    }
                }
            }
        }
    }

    Component {
        id: packagesHeading

        Item {
            implicitHeight: 40

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: Theme.spacingS
                spacing: Theme.spacingS

                DIcon {
                    name: dialog.packagesShown ? "expand_less" : "expand_more"
                    size: 18
                    color: Theme.primary
                }

                StyledText {
                    Layout.fillWidth: true
                    text: Tr.t("Other packages") + " · " + dialog.packageCount
                    font.pixelSize: Theme.fontSizeSmall
                    font.weight: Font.DemiBold
                    color: Theme.primary
                }
            }

            MouseArea {
                anchors.fill: parent
                enabled: !dialog.filtering
                cursorShape: Qt.PointingHandCursor
                onClicked: dialog.packagesOpen = !dialog.packagesOpen
            }
        }
    }

    Component {
        id: appRow

        Rectangle {
            id: row

            readonly property var app: parent ? parent.modelData : ({ source: {} })
            readonly property string key: dialog.keyOf(app.source || {})
            readonly property bool usable: dialog.canPick(app)
            readonly property bool on: dialog.picked[key] === true
            readonly property var state_: dialog.runner && dialog.runner.outcomes[key] || null
            readonly property string note: dialog.notes[key] !== undefined ? dialog.notes[key] : (app.note || "")
            readonly property bool writing: dialog.noteKey === key

            implicitHeight: rowColumn.implicitHeight + Theme.spacingS * 2
            radius: 8
            color: Ui.rowFill(rowMa.containsMouse && usable, false)

            MouseArea {
                id: rowMa
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: row.usable && !dialog.installing ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: dialog.pick(row.app, !row.on)
            }

            ColumnLayout {
                id: rowColumn
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: Theme.spacingS
                anchors.rightMargin: Theme.spacingS
                spacing: Theme.spacingXS

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingM

                    DIcon {
                        name: !row.usable ? (row.app.status === "installed" ? "check" : "block") : row.on ? "check_box" : "check_box_outline_blank"
                        size: 20
                        color: row.on ? Theme.primary : Theme.surfaceVariantText
                    }

                    Item {
                        Layout.preferredWidth: 28
                        Layout.preferredHeight: 28
                        opacity: row.usable ? 1 : 0.5

                        Image {
                            id: logo
                            anchors.fill: parent
                            source: row.app.icon ? (row.app.icon.indexOf("http") === 0 ? row.app.icon : "file://" + row.app.icon) : ""
                            sourceSize.width: width
                            sourceSize.height: height
                            layer.enabled: Ui.tintAppIcons
                            layer.effect: TintedIconEffect {}
                        }

                        DIcon {
                            anchors.centerIn: parent
                            visible: logo.status !== Image.Ready
                            name: row.app.group === "package" ? "package_2" : "apps"
                            size: 18
                            color: Theme.surfaceVariantText
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0

                        StyledText {
                            Layout.fillWidth: true
                            text: row.app.name || ""
                            textFormat: Text.PlainText
                            font.pixelSize: Theme.fontSizeMedium
                            color: row.usable ? Theme.surfaceText : Theme.surfaceVariantText
                            elide: Text.ElideRight
                        }

                        StyledText {
                            readonly property string remark: row.state_ && row.state_.staged ? Tr.t("takes effect after reboot") : dialog.remark(row.app)
                            readonly property bool failed: row.state_ !== null && row.state_.status === "error"

                            Layout.fillWidth: true
                            visible: text !== ""
                            text: failed ? row.state_.reason : (remark !== "" ? remark : (row.app.summary || ""))
                            textFormat: Text.PlainText
                            font.pixelSize: Theme.fontSizeSmall - 1
                            color: failed ? Theme.error : (row.app.status === "extra" ? Theme.warning : Theme.surfaceVariantText)
                            wrapMode: failed || remark !== "" ? Text.WordWrap : Text.NoWrap
                            maximumLineCount: failed ? 4 : 2
                            elide: Text.ElideRight
                        }

                        StyledText {
                            Layout.fillWidth: true
                            visible: row.note !== "" && !row.writing
                            text: "“" + row.note + "”"
                            textFormat: Text.PlainText
                            font.pixelSize: Theme.fontSizeSmall - 1
                            font.italic: true
                            color: Theme.surfaceText
                            wrapMode: Text.WordWrap
                        }
                    }

                    // How it went, or where it comes from
                    DSpinner {
                        visible: row.state_ !== null && row.state_.status === "active"
                        size: 18
                    }

                    DIcon {
                        visible: row.state_ !== null && (row.state_.status === "done" || row.state_.status === "error")
                        name: row.state_ && row.state_.staged ? "restart_alt" : (row.state_ && row.state_.status === "done" ? "check_circle" : "error")
                        size: 18
                        color: row.state_ && row.state_.staged ? Theme.warning : (row.state_ && row.state_.status === "done" ? Theme.success : Theme.error)
                    }

                    DActionButton {
                        visible: dialog.mode !== "opened" && !dialog.installing && row.usable && row.on
                        buttonSize: 28
                        iconName: "edit_note"
                        iconSize: 16
                        iconColor: row.note !== "" ? Theme.primary : Theme.surfaceVariantText
                        tooltipText: Tr.t("Add a note")
                        onClicked: dialog.noteKey = row.writing ? "" : row.key
                    }

                    Rectangle {
                        readonly property var choices: row.app.choices || []
                        readonly property bool switches: choices.length > 1 && row.usable && !dialog.installing

                        implicitWidth: chipRow.implicitWidth + 16
                        implicitHeight: 22
                        radius: 11
                        color: Theme.withAlpha(switches ? Theme.primary : Theme.surfaceVariantText, chipMa.containsMouse && switches ? 0.25 : 0.12)

                        RowLayout {
                            id: chipRow
                            anchors.centerIn: parent
                            spacing: 2

                            StyledText {
                                text: dialog.sourceLabel(dialog.sourceOf(row.app))
                                textFormat: Text.PlainText
                                font.pixelSize: Theme.fontSizeSmall - 2
                                color: parent.parent.switches ? Theme.primary : Theme.surfaceVariantText
                            }

                            DIcon {
                                visible: parent.parent.switches
                                name: "swap_horiz"
                                size: 12
                                color: Theme.primary
                            }
                        }

                        MouseArea {
                            id: chipMa
                            anchors.fill: parent
                            enabled: parent.switches
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                const at = dialog.chosen[row.key] !== undefined ? dialog.chosen[row.key]
                                    : parent.choices.findIndex(s => dialog.keyOf(s) === dialog.keyOf(row.app.source));
                                dialog.setIn("chosen", row.key, (at + 1) % parent.choices.length);
                            }
                        }
                    }

                    DActionButton {
                        visible: dialog.mode === "basket" && !dialog.installing
                        buttonSize: 28
                        iconName: "close"
                        iconSize: 14
                        iconColor: Theme.surfaceVariantText
                        tooltipText: Tr.t("Remove from the selection")
                        onClicked: dialog.basketRemoved(row.key)
                    }
                }

                DTextField {
                    Layout.fillWidth: true
                    Layout.leftMargin: 32
                    visible: row.writing
                    text: row.writing ? row.note : ""
                    placeholderText: Tr.t("What it is good for, or what to set up")
                    FieldPlaceholder {
                        text: Tr.t("What it is good for, or what to set up")
                    }
                    onVisibleChanged: if (visible) forceActiveFocus()
                    onTextEdited: dialog.setIn("notes", row.key, text)
                    onAccepted: dialog.noteKey = ""
                }

                // Only on request, both ways: they can hold something
                // personal, and someone else's can change what an app does
                RowLayout {
                    Layout.fillWidth: true
                    Layout.leftMargin: 32
                    visible: !!row.app.options && row.usable && row.on
                    spacing: Theme.spacingS

                    StyledText {
                        Layout.fillWidth: true
                        text: Tr.t("Include the start options: %1").arg(row.app.options || "")
                        textFormat: Text.PlainText
                        font.pixelSize: Theme.fontSizeSmall - 1
                        color: Theme.surfaceVariantText
                        wrapMode: Text.WrapAnywhere
                    }

                    DToggle {
                        hideText: true
                        enabled: !dialog.installing
                        checked: dialog.withOptions[row.key] === true
                        onToggled: checked => dialog.setIn("withOptions", row.key, checked)
                    }
                }
            }
        }
    }
}
