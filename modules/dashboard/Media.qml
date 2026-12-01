import "media"
import QtQuick
import QtQuick.Layouts
import M3Shapes
import Burl.Config
import qs.components
import qs.services

Item {
    id: root

    required property ScreenState screenState
    // Living-tree mode: this whole tab is ONE plate (the player is one
    // instrument, not split into cells), so BackgroundShapes grows an
    // opaque backing rect instead of floating its drifting shapes over bare
    // wallpaper. implicitWidth already equals the spec's clamp result (1000 on
    // the DP-3 reference geometry) so no dynamic width clamp is needed here.
    property bool living: false

    implicitWidth: Tokens.sizes.dashboard.mediaTabWidth
    implicitHeight: width < 1000 ? 760 : Tokens.sizes.dashboard.mediaTabHeight

    BackgroundShapes {
        id: material
        anchors.fill: parent
        plate: root.living
    }

    RowLayout {
        anchors.fill: parent
        anchors.margins: Tokens.padding.large
        spacing: Tokens.spacing.extraLarge

        CoverVisualiser {
            folio: material.folio
            Layout.fillHeight: root.width >= 1000
            Layout.preferredHeight: implicitWidth
            Layout.alignment: Qt.AlignTop
            implicitWidth: root.width < 1000 ? 240 : Tokens.sizes.dashboard.mediaSectionWidth
        }

        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            state: Players.active ? "" : "noMedia"

            states: State {
                name: "noMedia"

                PropertyChanges {
                    noMedia.opacity: 1
                    content.opacity: 0
                }
            }

            transitions: [
                Transition {
                    from: ""

                    SequentialAnimation {
                        Anim {
                            target: content
                            property: "opacity"
                            type: Anim.DefaultEffects
                        }
                        Anim {
                            target: noMedia
                            property: "opacity"
                            type: Anim.SlowEffects
                        }
                    }
                },
                Transition {
                    to: ""

                    SequentialAnimation {
                        Anim {
                            target: noMedia
                            property: "opacity"
                            type: Anim.DefaultEffects
                        }
                        Anim {
                            target: content
                            property: "opacity"
                            type: Anim.SlowEffects
                        }
                    }
                }
            ]

            Loader {
                id: noMedia

                anchors.centerIn: parent
                anchors.horizontalCenterOffset: -Tokens.padding.extraLarge * 2
                asynchronous: true
                active: opacity > 0
                opacity: 0

                sourceComponent: ColumnLayout {
                    spacing: Tokens.spacing.small

                    MaterialShape {
                        Layout.topMargin: (pathBounds().height - implicitSize) / 2
                        Layout.bottomMargin: (pathBounds().height - implicitSize) / 2 + Tokens.spacing.small
                        Layout.alignment: Qt.AlignHCenter
                        color: Colours.palette.m3primaryContainer
                        implicitSize: icon.implicitHeight + Tokens.padding.extraLarge * 2
                        shape: MaterialShape.ClamShell

                        Behavior on color {
                            CAnim {}
                        }

                        MaterialIcon {
                            id: icon

                            anchors.centerIn: parent
                            text: "queue_music"
                            fontStyle: Tokens.font.icon.builders.large.scale(2).build()
                            color: Colours.palette.m3onPrimaryContainer
                        }
                    }

                    StyledText {
                        Layout.alignment: Qt.AlignHCenter
                        text: qsTr("Nothing playing")
                        font: Tokens.font.headline.medium
                    }

                    StyledText {
                        text: qsTr("Play something for it to show up here!")
                        color: Colours.palette.m3onSurfaceVariant
                        font: Tokens.font.body.large
                    }
                }
            }

            Loader {
                id: content

                anchors.fill: parent
                asynchronous: true
                active: opacity > 0

                sourceComponent: GridLayout {
                    columns: root.width < 1000 ? 1 : 2
                    columnSpacing: Tokens.spacing.extraLarge
                    rowSpacing: Tokens.spacing.extraLarge

                    Details {
                        folio: material.folio
                        Layout.fillWidth: true
                    }

                    LyricsAndSelector {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.minimumHeight: root.width < 1000 ? 320 : 0
                        implicitWidth: Tokens.sizes.dashboard.mediaSectionWidth
                    }
                }
            }
        }
    }
}
