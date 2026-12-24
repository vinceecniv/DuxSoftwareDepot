import QtQuick
import qs.Common

Loader {
    id: sticky

    property ListView view: null
    property var rows: []
    property var headingOf: row => (row && row.sectionLabel) || ""
    property real barHeight: 48
    // How far a heading row scrolls before its text is where the bar puts it:
    // a row with space above its heading would otherwise pin too early, and
    // show the heading twice.
    property var leadOf: row => 0
    property Component content: null

    readonly property int headingIndex: {
        if (view === null || rows.length === 0)
            return -1;
        // indexAt() and itemAtIndex() notify nothing: without a property that
        // moves when the delegates are made, this and `needed` are worked out
        // once against a list that has no items yet — no own item, so the bar
        // counts as needed and stays up until the first scroll.
        void view.contentHeight;
        let top = view.indexAt(view.width / 2, view.contentY + 2);
        // Between two rows there is no item, and the bar blinked every time
        // the edge passed through that gap (#72)
        if (top < 0)
            top = view.indexAt(view.width / 2, view.contentY + 2 + view.spacing);
        if (top < 0)
            return -1;
        let coming = -1;
        for (let i = Math.min(top, rows.length - 1); i >= 0; i--) {
            if (headingOf(rows[i]) === "")
                continue;
            // Not up at the bar yet: the heading before it still holds
            const item = view.itemAtIndex(i);
            if (item && item.y + leadOf(rows[i]) >= view.contentY - 0.5) {
                coming = i;
                continue;
            }
            return i;
        }
        return coming;
    }

    readonly property var heading: headingIndex >= 0 ? headingOf(rows[headingIndex]) : ""

    // In a categorized card layout, each delegate item contains the entire category card.
    // The sticky header should appear as soon as the heading in it scrolls past the top.
    readonly property bool needed: {
        if (headingIndex < 0 || view === null)
            return false;
        void view.contentHeight;
        const own = view.itemAtIndex(headingIndex);
        return !own || own.y + leadOf(rows[headingIndex]) < view.contentY - 0.5;
    }

    // When the next category card approaches, it pushes the sticky header up.
    readonly property real offset: {
        if (headingIndex < 0 || view === null)
            return 0;
        for (let i = headingIndex + 1; i < rows.length; i++) {
            if (headingOf(rows[i]) === "")
                continue;
            const item = view.itemAtIndex(i);
            if (!item)
                return 0;
            return Math.min(0, item.y + leadOf(rows[i]) - view.contentY - barHeight);
        }
        return 0;
    }

    // Re-parent out of flickable's contentItem onto view itself so it stays fixed at top
    Component.onCompleted: parent = view

    x: 0
    y: offset
    z: 20
    width: view ? view.width : 0
    height: barHeight
    active: needed && content !== null
    visible: active

    sourceComponent: Component {
        Item {
            // The rows scroll underneath it, so it needs the window's own
            // surface behind it — which a heading sitting in the list can do
            // without. Dropped, it stopped being a lid and became a window:
            // content was visible travelling past through the strip the
            // heading's own card does not cover.
            Rectangle {
                anchors.fill: parent
                color: Theme.floatingWindowSurface !== undefined ? Theme.floatingWindowSurface : Ui.cardSurface
            }

            Loader {
                anchors.fill: parent
                sourceComponent: sticky.content
            }
        }
    }
}
