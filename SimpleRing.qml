import QtQuick
import qs.Common

// The run dashboard's own ring, for shells without DCircularWavyProgress
// (before Dux Shell 2.1): a round-capped arc for how far it is, and a comet
// circling the ring while a run or a check goes. RunDashboard uses it only
// when WavyRing.qml cannot load.
Item {
    id: root
    // The ring Item in RunDashboard, which says what to show
    property Item ring: null

    Canvas {
        id: arcs
        anchors.fill: parent
        readonly property real frac: root.ring ? root.ring.frac : 0
        readonly property color arc: root.ring ? root.ring.arc : Theme.primary
        readonly property color track: root.ring && root.ring.inviting ? root.ring.invitingTrack : Theme.withAlpha(Theme.surfaceText, 0.1)
        onFracChanged: requestPaint()
        onArcChanged: requestPaint()
        onTrackChanged: requestPaint()
        onPaint: {
            const ctx = getContext("2d");
            ctx.reset();
            const r = width / 2 - 6;
            ctx.lineWidth = 7;
            ctx.lineCap = "round";
            ctx.strokeStyle = track;
            ctx.beginPath();
            ctx.arc(width / 2, height / 2, r, 0, Math.PI * 2);
            ctx.stroke();
            if (frac <= 0)
                return;
            ctx.strokeStyle = arc;
            ctx.beginPath();
            ctx.arc(width / 2, height / 2, r, -Math.PI / 2, -Math.PI / 2 + Math.PI * 2 * Math.max(0.001, frac));
            ctx.stroke();
        }
    }

    // Activity: a comet circling the ring while the run or check goes, the
    // ring itself saying how far it is. Turned by the render thread, so it
    // keeps going smoothly even when the window is busy.
    Canvas {
        id: orbit
        anchors.fill: parent
        visible: !!root.ring && root.ring.busy
        readonly property color tint: Qt.lighter(Theme.primary, Theme.isLightMode ? 1.25 : 1.45)
        onTintChanged: requestPaint()
        onPaint: {
            const ctx = getContext("2d");
            ctx.reset();
            // On the ring itself: a lighter sheen that runs over the fill and
            // the empty track alike
            const r = width / 2 - 6, cx = width / 2, cy = height / 2;
            ctx.lineWidth = 7;
            ctx.lineCap = "butt";
            const parts = 24, length = Math.PI * 0.8;
            for (let i = 0; i < parts; i++) {
                const k = (i + 1) / parts;
                ctx.strokeStyle = root.ring ? root.ring.withAlpha(String(tint), k * k * 0.75) : tint;
                ctx.beginPath();
                ctx.arc(cx, cy, r, -Math.PI / 2 + length * i / parts, -Math.PI / 2 + length * (i + 1) / parts);
                ctx.stroke();
            }
        }
        RotationAnimator on rotation {
            running: orbit.visible && root.ring.shown && root.ring.waving
            from: 0
            to: 360
            duration: 1600
            loops: Animation.Infinite
        }
    }
}
