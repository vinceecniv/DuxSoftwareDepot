import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.Common
import qs.Services
import qs.DCommon.Widgets
import qs.Widgets

// The run dashboard, small enough for the bar popout: one sentence on what
// is going on, every update as a tile that fills while a run goes, and the
// story of the tile under the pointer. A click opens the window on that
// story. The words and symbols are the run dashboard's own (StoryFacts.qml).
//
// Loaded by path from the widget's popout, which keeps its list as the
// fallback: a shell that updated the plugin in place cannot find a file the
// update added, and shows the list until it restarts (scripts/test_hot_update.py).
ColumnLayout {
    id: pd

    property var widgetRoot: null
    property var engine: null
    // Every story opens the window on its own detail sheet; "" the dashboard
    signal openRequested(string storyId)

    spacing: Theme.spacingM

    readonly property bool live: engine !== null && (engine.running || engine.phase === "verifying")
    // A run that has ended and is still on screen, before the next check
    readonly property bool settling: engine !== null && !live && engine.phase !== "idle"
    readonly property int pendingCount: widgetRoot && widgetRoot.effectiveCount !== undefined ? widgetRoot.effectiveCount : 0
    readonly property bool idle: engine !== null && !live && !settling
    readonly property bool pending: idle && pendingCount > 0 && widgetRoot !== null && !!widgetRoot.pendingEdition
    readonly property bool resting: idle && pendingCount === 0
    readonly property bool checking: SystemUpdateService.isChecking === true

    readonly property var edition: {
        if (!widgetRoot)
            return null;
        if (live || settling)
            return widgetRoot.previewEdition || null;
        if (pending)
            return widgetRoot.pendingEdition || null;
        if (resting)
            return widgetRoot.latestEdition || null;
        return null;
    }
    readonly property var stories: facts.sortStories(edition && edition.stories ? edition.stories : [], widgetRoot && widgetRoot.favorites ? widgetRoot.favorites : [])
    // Nothing to show: the popout keeps its list, or its empty state
    readonly property bool hasContent: stories.length > 0

    StoryFacts {
        id: facts
        engine: pd.engine
        widgetRoot: pd.widgetRoot
        pending: pd.pending
        live: pd.live
        settling: pd.settling
        edition: pd.edition
    }

    readonly property var others: facts.predictions(stories).filter(p => p.kind !== "calm")
    readonly property bool factsSettling: pending && widgetRoot !== null && widgetRoot.pendingFactsSettling === true
    readonly property int doneCount: live ? stories.filter(st => facts.storyState(st) === "done").length : 0
    readonly property int failedCount: settling ? stories.filter(st => facts.storyState(st) === "error").length : 0
    // The one being worked on, for the line under the tiles
    readonly property var current: live ? (stories.find(st => facts.storyState(st) === "active") || null) : null
    // The worst severity among what is pending, for the band's colour
    readonly property string worstSeverity: {
        let worst = "", rank = 0;
        for (const st of stories) {
            const adv = (st.facts || {}).advisory;
            if (facts.cvesOf(st) >= 0 && adv && facts.severityRank(adv.severity) > rank) {
                rank = facts.severityRank(adv.severity);
                worst = adv.severity;
            }
        }
        return worst;
    }
    readonly property bool hasSecurity: stories.some(st => facts.cvesOf(st) >= 0)

    readonly property string bandTitle: {
        if (live)
            return engine.phaseLabel.replace(/…$/, "") + " · " + Tr.t("%1 of %2").arg(doneCount).arg(stories.length);
        if (settling)
            return failedCount > 0 ? Tr.t("Finished, but not everything was installed: %1.").arg(stories.filter(st => facts.storyState(st) === "error").map(st => st.name).join(", ")) : Tr.t("Finished without errors.");
        if (pending)
            return factsSettling ? Tr.t("Reading the updates…") : facts.urgency(stories);
        if (checking)
            return Tr.t("Checking for updates…");
        return facts.snapshot ? Tr.t("A restart is needed") : Tr.t("Your system is up to date!");
    }
    readonly property string bandSub: {
        if (live)
            return engine.progressDetail || "";
        if (resting && facts.snapshot)
            return facts.systemLabel;
        if (resting)
            return widgetRoot && widgetRoot.lastUpdateUnix > 0 ? Tr.t("Updated %1").arg(widgetRoot.formatAgo(widgetRoot.lastUpdateUnix)) : "";
        return others.length ? others.map(p => p.text).join(" · ") : Tr.t("Nothing to do afterwards.");
    }
    readonly property color bandDot: pending && hasSecurity ? facts.severityColor(worstSeverity) : (resting ? Theme.surfaceVariantText : (failedCount > 0 ? Ui.failColor : Theme.primary))

    property string hoverId: ""
    readonly property var hovered: hoverId !== "" ? (stories.find(st => st.id === hoverId) || null) : null
    // The line under the tiles: the one pointed at, else the one being
    // worked on, else the one that matters most
    readonly property var told: hovered || current || (stories.length ? stories[0] : null)

    // Nine across fit the popout; past three rows the rest is one tile
    readonly property int columns: 9
    readonly property int maxTiles: columns * 3
    readonly property var shown: stories.length > maxTiles ? stories.slice(0, maxTiles - 1) : stories
    readonly property int hiddenCount: stories.length - shown.length

    // ── The band ──
    StyledRect {
        Layout.fillWidth: true
        implicitHeight: bandCol.implicitHeight + Theme.spacingM * 2
        radius: Theme.cornerRadius
        color: Theme.withAlpha(Ui.chipSurface, 0.45)

        ColumnLayout {
            id: bandCol
            anchors.fill: parent
            anchors.margins: Theme.spacingM
            spacing: 4

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacingS

                Rectangle {
                    Layout.alignment: Qt.AlignTop
                    Layout.topMargin: 6
                    Layout.preferredWidth: 8
                    Layout.preferredHeight: 8
                    radius: 4
                    color: pd.bandDot
                }
                StyledText {
                    Layout.fillWidth: true
                    text: pd.bandTitle
                    font.pixelSize: Theme.fontSizeMedium
                    font.weight: Font.DemiBold
                    color: Theme.surfaceText
                    wrapMode: Text.WordWrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                }
            }
            StyledText {
                Layout.fillWidth: true
                Layout.leftMargin: 8 + Theme.spacingS
                visible: text !== ""
                text: pd.bandSub
                font.pixelSize: Theme.fontSizeSmall - 1
                color: Theme.surfaceVariantText
                wrapMode: Text.WordWrap
                maximumLineCount: 2
                elide: Text.ElideRight
            }
            Rectangle {
                Layout.fillWidth: true
                Layout.leftMargin: 8 + Theme.spacingS
                Layout.topMargin: 4
                visible: pd.live
                Layout.preferredHeight: 6
                radius: 3
                color: Theme.withAlpha(Theme.surfaceText, 0.08)

                Rectangle {
                    height: parent.height
                    radius: 3
                    width: parent.width * Math.max(0, Math.min(1, pd.engine ? pd.engine.overallFraction || 0 : 0))
                    color: Theme.primary
                    Behavior on width {
                        NumberAnimation {
                            duration: Theme.mediumDuration
                            easing.type: Easing.OutCubic
                        }
                    }
                }
            }
        }
    }

    // ── The tiles ──
    StyledRect {
        Layout.fillWidth: true
        visible: !pd.settling
        implicitHeight: tilesCol.implicitHeight + Theme.spacingM * 2
        radius: Theme.cornerRadius
        color: Theme.withAlpha(Ui.chipSurface, 0.45)

        ColumnLayout {
            id: tilesCol
            anchors.fill: parent
            anchors.margins: Theme.spacingM
            spacing: Theme.spacingS

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacingXS

                StyledText {
                    Layout.fillWidth: true
                    text: pd.resting ? Tr.t("Last update run") : Tr.t("Updates")
                    font.pixelSize: Theme.fontSizeSmall
                    font.weight: Font.Bold
                    color: Theme.surfaceText
                }
                Rectangle {
                    Layout.preferredHeight: 18
                    Layout.preferredWidth: countText.implicitWidth + 12
                    radius: 9
                    color: Theme.withAlpha(Theme.primary, 0.2)
                    StyledText {
                        id: countText
                        anchors.centerIn: parent
                        text: String(pd.stories.length)
                        font.pixelSize: Theme.fontSizeSmall - 2
                        font.weight: Font.Bold
                        color: Theme.primary
                    }
                }
            }

            Grid {
                id: tileGrid
                Layout.fillWidth: true
                columns: pd.columns
                spacing: 6
                readonly property real cell: Math.floor((width - spacing * (columns - 1)) / columns)

                Repeater {
                    model: pd.shown
                    delegate: PopoutTile {
                        required property var modelData
                        st: modelData
                        width: tileGrid.cell
                        height: tileGrid.cell
                    }
                }

                // The rest, in the window
                Rectangle {
                    visible: pd.hiddenCount > 0
                    width: tileGrid.cell
                    height: tileGrid.cell
                    radius: Theme.cornerRadius / 2
                    color: moreHover.hovered ? Theme.withAlpha(Theme.surfaceText, 0.07) : "transparent"
                    border.width: 1
                    border.color: Theme.withAlpha(Theme.surfaceText, 0.18)

                    StyledText {
                        anchors.centerIn: parent
                        text: "+" + pd.hiddenCount
                        font.pixelSize: Theme.fontSizeSmall - 1
                        font.weight: Font.DemiBold
                        color: Theme.surfaceVariantText
                    }
                    HoverHandler {
                        id: moreHover
                        cursorShape: Qt.PointingHandCursor
                    }
                    TapHandler {
                        onTapped: pd.openRequested("")
                    }
                }
            }

            // The story of the tile under the pointer
            Rectangle {
                Layout.fillWidth: true
                Layout.topMargin: 2
                Layout.preferredHeight: 1
                color: Theme.withAlpha(Theme.surfaceText, 0.08)
            }
            ColumnLayout {
                Layout.fillWidth: true
                Layout.minimumHeight: 34
                spacing: 1
                visible: pd.told !== null

                StyledText {
                    Layout.fillWidth: true
                    text: pd.told ? facts.headline(pd.told) : ""
                    font.pixelSize: Theme.fontSizeSmall
                    font.weight: Font.DemiBold
                    color: Theme.surfaceText
                    elide: Text.ElideRight
                }
                StyledText {
                    Layout.fillWidth: true
                    visible: text !== ""
                    text: pd.told ? facts.kicker(pd.told) : ""
                    font.pixelSize: Theme.fontSizeSmall - 1
                    color: Theme.surfaceVariantText
                    elide: Text.ElideRight
                }
            }
        }
    }

    // ── After a run: what it did, most important first ──
    StyledRect {
        Layout.fillWidth: true
        visible: pd.settling
        implicitHeight: retroCol.implicitHeight + Theme.spacingM * 2
        radius: Theme.cornerRadius
        color: Theme.withAlpha(Ui.chipSurface, 0.45)

        ColumnLayout {
            id: retroCol
            anchors.fill: parent
            anchors.margins: Theme.spacingM
            spacing: Theme.spacingS

            StyledText {
                text: Tr.t("Last update run")
                font.pixelSize: Theme.fontSizeSmall
                font.weight: Font.Bold
                color: Theme.surfaceText
            }
            Repeater {
                model: pd.stories.slice(0, 3)
                delegate: RowLayout {
                    id: retroRow
                    required property var modelData
                    readonly property var mark: facts.marks(modelData)[0] || null
                    Layout.fillWidth: true
                    spacing: Theme.spacingS

                    Rectangle {
                        Layout.preferredWidth: 28
                        Layout.preferredHeight: 28
                        radius: Theme.cornerRadius / 2
                        color: Theme.withAlpha(Theme.surfaceText, 0.06)
                        DIcon {
                            anchors.centerIn: parent
                            name: facts.storyState(retroRow.modelData) === "error" ? "error" : (retroRow.mark ? retroRow.mark.icon : "check")
                            size: 16
                            color: facts.storyState(retroRow.modelData) === "error" ? Ui.failColor : (retroRow.mark ? retroRow.mark.color : Theme.primary)
                        }
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: facts.headline(retroRow.modelData)
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceText
                        elide: Text.ElideRight
                    }
                    HoverHandler {
                        cursorShape: Qt.PointingHandCursor
                    }
                    TapHandler {
                        onTapped: pd.openRequested(retroRow.modelData.id)
                    }
                }
            }
            StyledText {
                visible: pd.stories.length > 3
                text: Tr.t("and %1 more").arg(pd.stories.length - 3)
                font.pixelSize: Theme.fontSizeSmall - 1
                color: Theme.surfaceVariantText
            }
        }
    }

    // One update, as small as the popout needs it: its icon (or the symbol
    // for its kind), the first of its marks in the corner, and while a run
    // goes, a fill from the bottom as far as its packages have got
    component PopoutTile: Rectangle {
        id: tile
        property var st: null
        readonly property string state_: st ? facts.storyState(st) : ""
        readonly property var mark: st ? (facts.marks(st)[0] || null) : null
        readonly property string iconSource: st ? facts.iconFor(st) : ""
        readonly property bool failed: state_ === "error"
        readonly property real fill: failed ? 1 : (st ? facts.storyFill(st) : 0)

        radius: Theme.cornerRadius / 2
        clip: true
        color: tileHover.hovered ? Theme.withAlpha(Theme.surfaceText, 0.09) : Theme.withAlpha(Theme.surfaceText, 0.045)
        border.width: tileHover.hovered ? 1 : 0
        border.color: Theme.withAlpha(Theme.primary, 0.6)
        opacity: pd.live && state_ === "pending" ? 0.45 : 1
        Behavior on opacity {
            NumberAnimation {
                duration: Theme.mediumDuration
            }
        }

        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            visible: pd.live || tile.failed
            height: parent.height * tile.fill
            color: tile.failed ? Theme.withAlpha(Ui.failColor, 0.18) : (tile.state_ === "done" ? Theme.withAlpha(Theme.primary, 0.16) : Theme.withAlpha(Theme.primary, 0.28))
            Behavior on height {
                NumberAnimation {
                    duration: Theme.mediumDuration
                    easing.type: Easing.OutCubic
                }
            }
        }

        Image {
            id: tileIcon
            anchors.centerIn: parent
            width: Math.round(parent.width * 0.52)
            height: width
            source: tile.iconSource
            sourceSize.width: width * 2
            sourceSize.height: height * 2
            fillMode: Image.PreserveAspectFit
            asynchronous: true
            visible: status === Image.Ready
            layer.enabled: Ui.tintAppIcons && facts.tintable(tile.st)
            layer.effect: TintedIconEffect {}
        }
        DIcon {
            anchors.centerIn: parent
            visible: !tileIcon.visible
            name: tile.mark ? tile.mark.icon : "deployed_code"
            size: Math.round(tile.width * 0.42)
            color: tile.mark ? tile.mark.color : Theme.surfaceVariantText
        }
        // The kind, beside its own icon
        DIcon {
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 2
            visible: tileIcon.visible && tile.mark !== null
            name: tile.mark ? tile.mark.icon : ""
            size: 11
            filled: true
            color: tile.mark ? tile.mark.color : "transparent"
        }
        DIcon {
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: 2
            visible: !pd.pending && (tile.state_ === "done" || tile.failed) && !pd.resting
            name: tile.failed ? "error" : "check_circle"
            size: 11
            filled: true
            color: tile.failed ? Ui.failColor : Theme.primary
        }

        HoverHandler {
            id: tileHover
            cursorShape: Qt.PointingHandCursor
            onHoveredChanged: {
                if (hovered && tile.st)
                    pd.hoverId = tile.st.id;
                else if (!hovered && tile.st && pd.hoverId === tile.st.id)
                    pd.hoverId = "";
            }
        }
        TapHandler {
            onTapped: if (tile.st) pd.openRequested(tile.st.id)
        }
    }
}
