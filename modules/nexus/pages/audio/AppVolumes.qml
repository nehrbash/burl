pragma ComponentBehavior: Bound

import QtQuick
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

        StyledText {
            Layout.fillWidth: true
            Layout.leftMargin: Tokens.padding.small
            Layout.bottomMargin: Tokens.spacing.medium
            text: qsTr("Choose an output and adjust the volume for each app playing audio.")
            color: Woodland.creamSecondary
            font: Tokens.font.body.small
            wrapMode: Text.WordWrap
        }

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

            delegate: ColumnLayout {
                id: stream

                required property PwNode modelData
                required property int index

                anchors.left: streamList.list.contentItem.left
                anchors.right: streamList.list.contentItem.right
                spacing: Tokens.spacing.extraSmall / 2
                property bool outputsExpanded: false
                readonly property var targets: [...Pipewire.linkGroups.values]
                    .filter(link => link.source?.id === modelData.id)
                    .map(link => link.target)
                    .filter(node => Audio.sinks.some(sink => sink.id === node.id))

                SliderRow {
                    first: true
                    icon: Icons.getVolumeIcon(stream.modelData?.audio?.volume ?? 0, stream.modelData?.audio?.muted ?? false)
                    label: Audio.getStreamName(stream.modelData)
                    valueLabel: Math.round(value * 100) + "%"
                    value: stream.modelData?.audio?.volume ?? 0
                    enabled: !stream.modelData?.audio?.muted
                    onMoved: v => Audio.setStreamVolume(stream.modelData, v)
                }

                IconTextButton {
                    Layout.fillWidth: true
                    text: stream.targets.length > 0
                        ? stream.targets.map(node => Audio.outputName(node)).join(", ")
                        : qsTr("Choose output")
                    icon: stream.outputsExpanded ? "expand_less" : "expand_more"
                    onClicked: stream.outputsExpanded = !stream.outputsExpanded
                }

                AudioDeviceList {
                    visible: stream.outputsExpanded
                    nodes: Audio.sinks
                    currentId: stream.targets[0]?.id ?? -1
                    enabled: !Audio.routing
                    onSelected: node => {
                        Audio.setStreamOutput(stream.modelData, node);
                        stream.outputsExpanded = false;
                    }
                }
            }
        }
    }
}
