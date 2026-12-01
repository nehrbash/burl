import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Burl.Config
import qs.components
import qs.services

RowLayout {
    id: root

    property bool active: visible && (QsWindow.window?.visible ?? false)
    spacing: Tokens.spacing.small
    onActiveChanged: {
        if (active)
            EasyEffects.refresh();
    }
    Component.onCompleted: {
        if (active)
            EasyEffects.refresh();
    }

    Timer {
        interval: 3000
        running: root.active
        repeat: true
        onTriggered: EasyEffects.refresh()
    }

    StyledText {
        text: qsTr("Mic preset")
        font: Tokens.font.body.small
    }

    ComboBox {
        id: preset
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        implicitHeight: 32
        enabled: !EasyEffects.loading && count > 0
        model: EasyEffects.inputPresets
        currentIndex: EasyEffects.inputPresets.indexOf(EasyEffects.inputPreset)
        displayText: EasyEffects.inputPreset || qsTr("No input preset")
        onActivated: index => EasyEffects.selectInputPreset(EasyEffects.inputPresets[index])
        palette.button: Colours.palette.m3surfaceContainerHigh
        palette.buttonText: Colours.palette.m3onSurface
        palette.base: Colours.palette.m3surfaceContainerHigh
        palette.text: Colours.palette.m3onSurface
        palette.highlight: Colours.palette.m3secondaryContainer
        palette.highlightedText: Colours.palette.m3onSecondaryContainer
        background: StyledRect {
            radius: Tokens.rounding.small
            color: Colours.palette.m3surfaceContainerHigh
        }
        contentItem: StyledText {
            text: preset.displayText
            font: Tokens.font.label.small
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
            leftPadding: Tokens.padding.small
            rightPadding: preset.indicator.width + Tokens.padding.small
        }
    }
}
