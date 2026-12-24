import QtQuick
import QtQuick.Layouts
import Quickshell.Io
import qs.Common
import qs.Modals.FileBrowser
import qs.DCommon.Widgets
import qs.Widgets

// The setting for where AppImages are kept, in the window's settings and on
// the plugin's page in the shell's. The folder itself is the helper's to
// know (scripts/appimage_folder.py); this asks it and hands it changes.
Rectangle {
    id: row

    property string folder: ""
    property bool isDefault: true
    property string error: ""

    readonly property string scriptPath: Qt.resolvedUrl("scripts/appimage.py").toString().replace("file://", "")

    height: content.implicitHeight + Theme.spacingM * 2
    radius: 4
    color: Theme.withAlpha(Ui.chipSurface, 0.45)

    function ask(args) {
        if (helper.running)
            return;
        helper.command = [Backend.python, scriptPath].concat(args);
        helper.running = true;
    }

    // The other page may have changed it in the meantime
    onVisibleChanged: if (visible) ask(["--folder-status"])
    Component.onCompleted: ask(["--folder-status"])

    Process {
        id: helper

        stdout: StdioCollector {
            onStreamFinished: {
                let status = null;
                try {
                    status = JSON.parse(text);
                } catch (e) {
                    return;
                }
                row.folder = status.folder;
                row.isDefault = status.isDefault === true;
                row.error = status.error || "";
                field.text = status.folder;
            }
        }
    }

    Loader {
        id: pickerLoader
        active: false
        sourceComponent: Component {
            FileBrowserModal {
                id: picker
                browserTitle: Tr.t("Folder for AppImages")
                // Set by hand: a shell that cannot pick folders lacks it, and
                // naming it here would keep this row from loading there
                Component.onCompleted: {
                    if ("folderMode" in picker)
                        picker["folderMode"] = true;
                }
                onFileSelected: path => row.ask(["--set-folder", path])
            }
        }
    }

    RowLayout {
        id: content
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        anchors.leftMargin: Theme.spacingM
        anchors.rightMargin: Theme.spacingM
        spacing: Theme.spacingM

        DIcon {
            name: "folder"
            size: 20
            color: Theme.primary
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 2

            StyledText {
                text: Tr.t("Folder for AppImages")
                font.pixelSize: Theme.fontSizeMedium
                font.weight: Font.Medium
                color: Theme.surfaceText
            }

            StyledText {
                Layout.fillWidth: true
                text: Tr.t("New AppImages go here. The ones you have stay where they are.")
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceVariantText
                wrapMode: Text.WordWrap
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacingXS
                spacing: Theme.spacingS

                DTextField {
                    id: field
                    Layout.fillWidth: true
                    onAccepted: row.ask(["--set-folder", text.trim()])
                }

                DActionButton {
                    buttonSize: 34
                    iconName: "folder_open"
                    iconSize: 18
                    iconColor: Theme.primary
                    tooltipText: Tr.t("Choose a folder")
                    onClicked: {
                        pickerLoader.active = true;
                        if (pickerLoader.item)
                            pickerLoader.item.open();
                    }
                }

                DActionButton {
                    visible: !row.isDefault
                    buttonSize: 34
                    iconName: "restart_alt"
                    iconSize: 18
                    iconColor: Theme.surfaceVariantText
                    tooltipText: Tr.t("Back to the default folder")
                    onClicked: row.ask(["--set-folder"])
                }
            }

            StyledText {
                Layout.fillWidth: true
                visible: row.error !== ""
                text: Tr.t("That folder cannot be used: %1").arg(row.error)
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.error
                wrapMode: Text.WordWrap
            }
        }
    }
}
