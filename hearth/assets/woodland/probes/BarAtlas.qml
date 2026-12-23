import QtQuick
import qs.components
import qs.components.controls
import qs.components.widgets

// Sprite positions are mirrored by the atlas table in scheme/burl/bar.scm.
Item {
    component Pill: Rectangle {
        width: 40
        border.width: 1
        color: "#161418"
    }
    Pill { x: 0; height: 76; radius: 20; border.color: Qt.alpha(Woodland.brass, 0.6) }
    Pill { x: 44; height: 76; radius: 20; color: "#262228"; border.color: Qt.alpha(Woodland.brass, 0.6) }
    Pill { x: 88; height: 178; radius: 12; border.color: "#887e6947" }
    Pill { x: 0; y: 80; height: 76; radius: 20; border.color: Qt.alpha("#8abdb5", 0.6) }
    Pill { x: 44; y: 80; height: 76; radius: 20; color: "#262228"; border.color: Qt.alpha("#8abdb5", 0.6) }
    BarkSocket { x: 146; y: 6; width: 22; height: 22 }
    BarkSocket { x: 187; y: 7; width: 30; height: 30 }
    Repeater {
        model: 50
        CircularProgress {
            required property int index
            x: (index % 25) * 32
            y: index < 25 ? 190 : 224
            width: 28
            height: 28
            strokeWidth: 2
            value: (index % 25) / 24
            fgColour: index < 25 ? Woodland.brass : "#8abdb5"
            bgColour: "#352d36"
        }
    }
}
