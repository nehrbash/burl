pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

Singleton {
    id: root

    property list<string> inputPresets: []
    property string inputPreset: ""
    readonly property bool loading: loadPreset.running
    readonly property string inputDirectory: (Quickshell.env("XDG_CONFIG_HOME") || `${Quickshell.env("HOME")}/.config`) + "/easyeffects/input"

    function refresh(): void {
        if (!listPresets.running)
            listPresets.running = true;
        if (!activePreset.running && !loading)
            activePreset.running = true;
    }

    function selectInputPreset(name: string): void {
        if (loading || !inputPresets.includes(name))
            return;
        loadPreset.command = ["easyeffects", "--load-preset", name];
        loadPreset.running = true;
    }

    function open(): void {
        Quickshell.execDetached(["easyeffects"]);
    }

    Process {
        id: listPresets
        command: ["find", root.inputDirectory, "-maxdepth", "1", "-name", "*.json", "-printf", "%f\\0"]
        stdout: StdioCollector {
            onStreamFinished: root.inputPresets = text.split("\0").filter(name => name.endsWith(".json"))
                .map(name => name.slice(0, -5)).sort((a, b) => a.localeCompare(b))
        }
        onExited: (code, status) => {
            if (code !== 0)
                root.inputPresets = [];
        }
    }

    Process {
        id: activePreset
        command: ["easyeffects", "--active-preset", "input"]
        stdout: StdioCollector {
            onStreamFinished: root.inputPreset = text.replace(/\r?\n$/, "")
        }
        onExited: (code, status) => {
            if (code !== 0)
                root.inputPreset = "";
        }
    }

    Process {
        id: loadPreset
        onExited: (code, status) => {
            if (code !== 0)
                Toaster.toast(qsTr("Could not load microphone preset"), qsTr("Open EasyEffects to check the preset."), "error");
            // Process.running clears after exited.
            Qt.callLater(root.refresh);
        }
    }
}
