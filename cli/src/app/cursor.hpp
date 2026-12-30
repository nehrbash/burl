#pragma once

#include <qbytearray.h>
#include <qcolor.h>
#include <qstring.h>

namespace burl {

// The Xcursor file `cursor` with the hue of `from` turned into `to`. Shading,
// white outlines and other hues are kept, as are only the sizes a desktop uses.
// Throws Error when `cursor` is not an Xcursor file.
QByteArray recolourCursor(const QByteArray& cursor, const QColor& from, const QColor& to);

// Writes the theme directory `source` to `target`, recoloured. Returns false
// when `target` already holds this result. Throws Error on failure, leaving
// `target` alone.
bool writeCursorTheme(const QString& source, const QString& target, const QColor& from, const QColor& to);

} // namespace burl
