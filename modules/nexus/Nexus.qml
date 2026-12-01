pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Burl.Config
import qs.components
import qs.components.widgets
import qs.components.controls
import qs.services
import qs.modules.nexus

Item {
    id: root

    readonly property NexusState nState: NexusState {
        id: nState
        onClose: root.close()
    }

    signal close

    implicitWidth: implicitHeight * Tokens.sizes.nexus.ratio
    implicitHeight: (nState.screen?.height ?? 900) * Tokens.sizes.nexus.heightMult

    Rectangle {
        anchors.fill: parent
        radius: 8
        color: Woodland.midnight
        border.color: Woodland.brass
        border.width: 1
    }

    Image {
        x: 8
        y: 8
        width: navPane.width + 40
        height: root.height - 16
        source: Quickshell.shellPath("assets/book-source/foil/dashboard.png")
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        opacity: Colours.light ? 0.06 : 0.15
        clip: true
    }

    Rectangle {
        anchors.fill: page
        anchors.leftMargin: -5
        anchors.rightMargin: -5
        anchors.topMargin: 4
        anchors.bottomMargin: -5
        color: Colours.light ? Woodland.parchmentEdge : Woodland.barkShaded
        radius: 3
        border.color: Qt.alpha(Woodland.parchmentEdge, 0.35)
    }

    Rectangle {
        id: page
        x: navPane.x + navPane.width + 24
        y: 12
        width: root.width - x - 16
        height: root.height - 28
        radius: 2
        color: Colours.light ? Woodland.parchmentMid : Woodland.barkEdge

        Image {
            anchors.fill: parent
            source: Quickshell.shellPath("assets/images/book/book-25.png")
            // Crop inside the page so resizing never repeats the rendered book edges.
            sourceClipRect: Qt.rect(410, 220, 860, 560)
            fillMode: Image.PreserveAspectCrop
            opacity: Colours.light ? 0.08 : 0.75
            asynchronous: true
            clip: true
        }

        CelestialSeal {
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: 24
            width: Math.min(parent.width, parent.height) * 0.55
            height: width
            ink: Woodland.brass
            opacity: 0.045
            enabled: false
        }

        OccultFrame {
            anchors.fill: parent
            radius: 2
            ink: Woodland.brass
        }
    }

    Rectangle {
        x: page.x - 16
        y: page.y
        width: 28
        height: page.height
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0; color: "transparent" }
            GradientStop { position: 0.5; color: Qt.alpha(Woodland.midnight, 0.85) }
            GradientStop { position: 1; color: "transparent" }
        }
    }

    StyledText {
        id: title
        x: navPane.x + 8
        y: 26
        text: qsTr("SETTINGS")
        color: Woodland.brass
        font.family: "serif"
        font.pixelSize: 18
        font.letterSpacing: 3
    }

    IconButton {
        id: windowBtn
        anchors.right: page.right
        anchors.top: page.top
        anchors.margins: 16
        icon: nState.isWindow ? "close" : "pip"
        type: IconButton.Text
        label.fill: 0
        inactiveOnColour: hovered && nState.isWindow ? Colours.palette.m3error : Woodland.brass
        stateLayer.opacity: 0
        onClicked: {
            if (!nState.isWindow)
                WindowFactory.create();
            root.close();
        }
    }

    NavPane {
        id: navPane
        x: 24
        y: title.y + title.height + 20
        width: Math.min(Tokens.sizes.nexus.maxNavWidth, Math.max(220, Math.round(root.width * 0.25)))
        height: root.height - y - 24
        nState: nState
    }

    Pages {
        id: pages
        clip: true
        x: page.x + 28
        y: windowBtn.y + windowBtn.height + 12
        width: page.width - 56
        height: page.y + page.height - y - 20
        nState: nState
        SurfaceContext.folio: true
    }
}
