import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.I3
import Quickshell.Io
import Quickshell.Wayland
import qs.Services

// Asks the compositor to float or tile the window, so nobody has to write a
// window rule for it. Done once each time the window opens and when the choice
// changes: after that the window is the user's to move, and a shortcut that
// floats or tiles it keeps working.
Item {
    id: placement

    // "auto" leaves it to the compositor and its rules
    property string mode: "auto"
    property string title: ""
    property bool open: false
    property size size: Qt.size(0, 0)  // of the window when it floats

    readonly property string _titleMatch: "^" + title + "$"

    onOpenChanged: _begin()
    onModeChanged: _begin()
    Component.onCompleted: _begin()

    function _begin() {
        if (open && (mode === "floating" || mode === "tiled"))
            wait.restart();
        else
            wait.stop();
    }

    // The compositor knows the window a moment after it is shown. Give up
    // after three seconds rather than act on a window that is long in use.
    Timer {
        id: wait
        property int tries: 0
        interval: 30
        repeat: true
        triggeredOnStart: true
        onRunningChanged: tries = 0
        onTriggered: {
            if (placement._apply() || ++tries > 100)
                stop();
        }
    }

    // Whether the request is out, or was not needed
    function _apply() {
        const floating = mode === "floating";
        if (CompositorService.isNiri) {
            const found = (NiriService.windows || []).find(w => w.title === title);
            if (!found)
                return false;
            if (found.is_floating !== floating)
                Quickshell.execDetached(["niri", "msg", "action", floating ? "move-window-to-floating" : "move-window-to-tiling", "--id", String(found.id)]);
            return true;
        }
        if (CompositorService.isMango) {
            // Mango can only toggle, so its own word on the state is needed
            const client = (MangoService.windows || []).find(c => c.title === title);
            if (!client || client.is_floating === undefined)
                return false;
            if (client.is_floating !== floating)
                MangoService.dispatch("togglefloating client," + client.id);
            return true;
        }
        if (!Array.from(ToplevelManager.toplevels.values).some(t => t.title === title))
            return false;
        if (CompositorService.isHyprland) {
            hyprClients.running = true;
        } else if (CompositorService.isSway || CompositorService.isScroll || CompositorService.isMiracle) {
            I3.dispatch('[title="' + _titleMatch + '"] floating ' + (floating ? "enable" : "disable"));
        }
        return true;
    }

    // Hyprland floats a tiled window at the size of the whole screen, over the
    // bar, so it also gets the size it asks for elsewhere. Only then: one that
    // floats already has the size and place its own rules gave it.
    Process {
        id: hyprClients
        command: ["hyprctl", "-j", "clients"]

        stdout: StdioCollector {
            onStreamFinished: {
                let found = null;
                try {
                    found = JSON.parse(text).find(c => c.title === placement.title);
                } catch (e) {
                }
                const floating = placement.mode === "floating";
                if (!found || placement.mode === "auto" || found.floating === floating)
                    return;
                const selector = "title:" + placement._titleMatch;
                const w = placement.size.width;
                const h = placement.size.height;
                let steps;
                if (Hyprland.usingLua === true || HyprlandService.luaConfigActive === true) {
                    const target = 'window = "' + selector + '"';
                    steps = ['hl.dsp.window.float({ action = "' + (floating ? "enable" : "disable") + '", ' + target + " })"];
                    if (floating)
                        steps.push("hl.dsp.window.resize({ x = " + w + ", y = " + h + ", " + target + " })", "hl.dsp.window.center({ " + target + " })");
                } else {
                    steps = [(floating ? "setfloating " : "settiled ") + selector];
                    if (floating)
                        steps.push("resizewindowpixel exact " + w + " " + h + "," + selector, "centerwindow");
                }
                Quickshell.execDetached(["sh", "-c", 'for step; do hyprctl dispatch "$step"; done', "sh"].concat(steps));
            }
        }
    }
}
