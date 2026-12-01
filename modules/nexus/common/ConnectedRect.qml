import QtQuick
import Burl.Config
import qs.components
import qs.services

StyledRect {
    property bool first
    property bool last

    readonly property bool folio: SurfaceContext.folio

    color: folio ? Qt.alpha(Colours.palette.m3scrim, Colours.light ? 0.035 : 0.16) : Colours.tPalette.m3surfaceContainer
    border.width: folio ? 1 : 0
    border.color: Qt.alpha(Woodland.brass, 0.18)
    topLeftRadius: folio ? 2 : first ? Tokens.rounding.extraLarge : Tokens.rounding.extraSmall
    topRightRadius: folio ? 2 : first ? Tokens.rounding.extraLarge : Tokens.rounding.extraSmall
    bottomLeftRadius: folio ? 2 : last ? Tokens.rounding.extraLarge : Tokens.rounding.extraSmall
    bottomRightRadius: folio ? 2 : last ? Tokens.rounding.extraLarge : Tokens.rounding.extraSmall
}
