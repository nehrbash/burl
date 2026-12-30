#include "blackbox.hpp"
#include "cursor.hpp"
#include "util.hpp"

#include <qdir.h>
#include <qendian.h>
#include <qfileinfo.h>
#include <qtemporarydir.h>

using blackbox::check;
using Qt::StringLiterals::operator""_s;

namespace {

QByteArray words(std::initializer_list<quint32> values) {
    QByteArray bytes;
    for (const auto value : values) {
        const auto little = qToLittleEndian(value);
        bytes.append(reinterpret_cast<const char*>(&little), sizeof little);
    }
    return bytes;
}

QByteArray image(quint32 size, std::initializer_list<quint32> pixels) {
    return words({36, 0xfffd0002, size, 1, static_cast<quint32>(pixels.size()), 1, 0, 0, 50}) + words(pixels);
}

QByteArray cursor(quint32 position, quint32 size, const QByteArray& chunk) {
    return "Xcur" + words({16, 0x10000, 1, 0xfffd0002, size, position}) + chunk;
}

} // namespace

int main() {
    const QColor amber(0xff, 0x83, 0x00);
    const QColor accent(0x40, 0x80, 0xc0);

    // Fill, half-transparent fill, white outline, a red of its own, nothing.
    const auto small = image(24, {0xffff8300, 0x80804200, 0xffffffff, 0xffff0000, 0});
    const auto huge = image(256, {0xffff8300});
    const auto file = "Xcur" + words({16, 0x10000, 2, 0xfffd0002, 24, 40, 0xfffd0002, 256, 40 + 56}) + small + huge;
    const auto expected = cursor(28, 24, image(24, {0xff4080c0, 0x80204060, 0xffffffff, 0xffff0000, 0}));
    check(burl::recolourCursor(file, amber, accent) == expected, u"only the fill's hue changes, and oversized images go"_s);

    const QTemporaryDir root;
    const auto source = root.filePath(u"Base"_s);
    const auto target = root.filePath(u"icons/Burl"_s);
    QDir().mkpath(source + u"/cursors");
    burl::writeFileAtomic(source + u"/cursors/left_ptr", file);
    QFile::link(u"left_ptr"_s, source + u"/cursors/arrow");

    check(burl::writeCursorTheme(source, target, amber, accent), u"theme written"_s);
    check(burl::readFile(target + u"/cursors/arrow") == expected
              && QFileInfo(target + u"/cursors/arrow").readSymLink() == u"left_ptr",
          u"aliases stay links"_s);
    check(!burl::writeCursorTheme(source, target, amber, accent), u"an unchanged theme is left alone"_s);
    check(burl::writeCursorTheme(source, target, amber, Qt::green), u"a new colour replaces it"_s);
    check(QDir(root.filePath(u"icons"_s)).entryList(QDir::AllEntries | QDir::Hidden | QDir::NoDotAndDotDot)
              == QStringList({u"Burl"_s}),
          u"no temporary directory left"_s);
    return blackbox::failures == 0 ? 0 : 1;
}
