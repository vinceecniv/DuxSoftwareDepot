import QtQuick
import qs.Common
import qs.DCommon.Widgets

// The run dashboard's ring as the shell draws it, as the battery popout does:
// a thin track, the fill apart from it by a gap, and a fill that waves while
// something is under way (the battery's does while it charges). How far it is
// when that is known; turning when it is not yet.
//
// DCircularWavyProgress first ships with Dux Shell 2.1. RunDashboard loads
// this file by name, so on an older shell only this load fails, and
// SimpleRing.qml draws the ring instead.
DCircularWavyProgress {
    // The ring Item in RunDashboard, which says what to show
    property Item ring: null

    progress: ring ? ring.frac : 0
    indeterminate: !!ring && ring.busy && ring.frac <= 0.01
    // The shell's ring has no switch for its wave in any release: it waves as
    // far as amplitudeFunction says, so a still ring gets a function that is
    // flat everywhere
    indeterminateAmplitude: ring && ring.waving ? 1 : 0
    // The battery's wave rests near either end, where it would read as noise;
    // a run or a check is under way the whole time, and its estimate stops
    // short at 95%
    amplitudeFunction: ring && ring.waving ? (p => p > 0.02 && p < 0.999 ? 1 : 0) : (p => 0)
    waveSpeed: ring && ring.shown ? wavelength : 0
    gapSize: Theme.spacingS
    strokeWidth: Theme.spacingXS
    trackStrokeWidth: Theme.spacingXS
    color: ring ? ring.arc : Theme.primary
    trackColor: ring && ring.inviting ? ring.invitingTrack : Theme.secondaryContainer
}
