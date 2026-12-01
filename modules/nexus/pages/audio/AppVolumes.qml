pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Services.Pipewire
import Burl.Config
import qs.components
import qs.components.controls
import qs.services
import qs.utils
import qs.modules.nexus.common

PageBase {
    id: root

    title: qsTr("App volumes")
    isSubPage: true

    ColumnLayout {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        width: root.cappedWidth
        spacing: Tokens.spacing.extraSmall / 2

        ItemList {
            id: streamList

            first: true
            last: true
            showList: true
            placeholderIcon: "music_off"
            placeholderText: qsTr("No apps playing audio")
            color: list.count === 0 ? Colours.tPalette.m3surfaceContainer : "transparent"
            list.spacing: Tokens.spacing.extraSmall / 2

            model: ScriptModel {
                values: [...Audio.streams]
            }

            delegate: ConnectedRect {
                id: stream

                required property PwNode modelData
                required property int index

                anchors.left: streamList.list.contentItem.left
                anchors.right: streamList.list.contentItem.right
                first: index === 0
                last: index === streamList.list.count - 1
                implicitHeight: row.implicitHeight + Tokens.padding.small * 2
                readonly property var targets: [...Pipewire.linkGroups.values]
                    .filter(link => link.source?.id === modelData.id)
                    .map(link => link.target)
                    .filter(node => Audio.sinks.some(sink => sink.id === node.id))

                RowLayout {
                    id: row
                    anchors.fill: parent
                    anchors.leftMargin: Tokens.padding.medium
                    anchors.rightMargin: Tokens.padding.medium
                    spacing: Tokens.spacing.small

                    StyledText {
                        Layout.preferredWidth: 110
                        Layout.maximumWidth: stream.width * 0.2
                        text: Audio.getStreamName(stream.modelData)
                        elide: Text.ElideRight
                        font: Tokens.font.body.small
                    }

                    StyledSlider {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 60
                        implicitHeight: 32
                        enabled: !Audio.getStreamMuted(stream.modelData)
                        value: stream.modelData?.audio?.volume ?? 0
                        onInteraction: v => Audio.setStreamVolume(stream.modelData, v)
                    }

                    StyledText {
                        Layout.preferredWidth: 42
                        text: Math.round((stream.modelData?.audio?.volume ?? 0) * 100) + "%"
                        horizontalAlignment: Text.AlignRight
                        font: Tokens.font.label.small
                    }

                    ComboBox {
                        id: output
                        Layout.preferredWidth: 210
                        Layout.maximumWidth: stream.width * 0.38
                        implicitHeight: 32
                        enabled: !Audio.routing
                        model: Audio.sinks
                        textRole: "description"
                        currentIndex: Audio.sinks.findIndex(node => node.id === stream.targets[0]?.id)
                        displayText: currentIndex < 0 ? qsTr("Choose output") : Audio.outputName(Audio.sinks[currentIndex])
                        onActivated: index => Audio.setStreamOutput(stream.modelData, Audio.sinks[index])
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
                            text: output.displayText
                            font: Tokens.font.label.small
                            verticalAlignment: Text.AlignVCenter
                            elide: Text.ElideRight
                            leftPadding: Tokens.padding.small
                            rightPadding: output.indicator.width + Tokens.padding.small
                        }
                        ToolTip.visible: hovered
                        ToolTip.text: displayText
                    }
                }
            }
        }
    }
}
