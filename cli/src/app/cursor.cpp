#include "cursor.hpp"

#include "util.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <qdir.h>
#include <qendian.h>
#include <qfile.h>
#include <qfileinfo.h>
#include <qtemporarydir.h>
#include <vector>

using Qt::StringLiterals::operator""_s;

namespace burl {

namespace {

constexpr quint32 imageChunk = 0xfffd0002;
constexpr qsizetype fileHeader = 16;
constexpr qsizetype tocEntry = 12;
constexpr qsizetype imageHeader = 36;
constexpr std::array<quint32, 6> keptSizes = {24, 32, 40, 48, 64, 72};
constexpr int hueTolerance = 8;

quint32 word(const QByteArray& bytes, qsizetype offset) {
    if (offset < 0 || offset + 4 > bytes.size()) {
        throw Error(u"truncated cursor file"_s);
    }
    return qFromLittleEndian<quint32>(bytes.constData() + offset);
}

void append(QByteArray& bytes, quint32 value) {
    const auto little = qToLittleEndian(value);
    bytes.append(reinterpret_cast<const char*>(&little), sizeof little);
}

QRgb recolour(QRgb premultiplied, int fromHue, const QColor& to) {
    if (qAlpha(premultiplied) == 0) {
        return premultiplied;
    }
    const auto pixel = QColor::fromRgba(qUnpremultiply(premultiplied));
    const auto distance = std::abs(pixel.hsvHue() - fromHue);
    if (pixel.hsvHue() < 0 || std::min(distance, 360 - distance) > hueTolerance) {
        return premultiplied;
    }
    // Saturation is how much of the fill shows through a blend with the white outline.
    const auto channel = [&](int value) {
        return qRound(pixel.valueF() * (255 + (value - 255) * pixel.hsvSaturationF()));
    };
    return qPremultiply(qRgba(channel(to.red()), channel(to.green()), channel(to.blue()), pixel.alpha()));
}

struct Image {
    quint32 size;
    qsizetype start;
    qsizetype length;
};

std::vector<Image> images(const QByteArray& cursor) {
    if (!cursor.startsWith("Xcur")) {
        throw Error(u"not a cursor file"_s);
    }
    std::vector<Image> found;
    const auto toc = static_cast<qsizetype>(word(cursor, 4));
    const auto count = static_cast<qsizetype>(word(cursor, 12));
    for (qsizetype i = 0; i < count; i++) {
        const auto entry = toc + i * tocEntry;
        if (word(cursor, entry) != imageChunk) {
            continue;
        }
        const auto start = static_cast<qsizetype>(word(cursor, entry + 8));
        const auto pixels = static_cast<qsizetype>(word(cursor, start + 16)) * word(cursor, start + 20);
        const auto length = imageHeader + pixels * 4;
        if (pixels > cursor.size() / 4 || start + length > cursor.size()) {
            throw Error(u"truncated cursor file"_s);
        }
        found.push_back({word(cursor, entry + 4), start, length});
    }
    return found;
}

} // namespace

QByteArray recolourCursor(const QByteArray& cursor, const QColor& from, const QColor& to) {
    const auto all = images(cursor);
    std::vector<Image> kept;
    std::ranges::copy_if(all, std::back_inserter(kept),
                         [](const Image& image) { return std::ranges::find(keptSizes, image.size) != keptSizes.end(); });
    if (kept.empty()) {
        kept = all;
    }

    QByteArray result = "Xcur";
    append(result, fileHeader);
    append(result, word(cursor, 8));
    append(result, static_cast<quint32>(kept.size()));
    auto position = fileHeader + static_cast<qsizetype>(kept.size()) * tocEntry;
    for (const auto& image : kept) {
        append(result, imageChunk);
        append(result, image.size);
        append(result, static_cast<quint32>(position));
        position += image.length;
    }
    for (const auto& image : kept) {
        result += cursor.mid(image.start, imageHeader);
        for (auto offset = imageHeader; offset < image.length; offset += 4) {
            append(result, recolour(word(cursor, image.start + offset), from.hsvHue(), to));
        }
    }
    return result;
}

bool writeCursorTheme(const QString& source, const QString& target, const QColor& from, const QColor& to) {
    const QDir cursors(source + u"/cursors");
    if (!cursors.exists()) {
        throw Error(source + u": not a cursor theme"_s);
    }
    const auto index = u"[Icon Theme]\nName=%1\nComment=%2 with %3 as %4\n"_s
                           .arg(QFileInfo(target).fileName(), source, from.name(), to.name())
                           .toUtf8();
    if (QFile existing(target + u"/index.theme"); existing.open(QIODevice::ReadOnly) && existing.readAll() == index) {
        return false;
    }

    // Beside the target, so that the finished theme can be renamed into place.
    const auto parent = QFileInfo(target).absolutePath();
    QDir().mkpath(parent);
    QTemporaryDir directory(parent + u"/.burl-cursor-XXXXXX");
    if (!directory.isValid()) {
        throw Error(directory.errorString());
    }
    const auto built = directory.filePath(u"theme"_s);
    QDir().mkpath(built + u"/cursors");
    for (const auto& file : cursors.entryInfoList(QDir::Files | QDir::System | QDir::NoDotAndDotDot)) {
        const auto path = built + u"/cursors/" + file.fileName();
        const auto link = file.isSymLink() ? file.readSymLink() : QString();
        if (!link.isEmpty() && !link.contains(u'/')) {
            if (!QFile::link(link, path)) {
                throw Error(path + u": cannot link"_s);
            }
        } else {
            writeFileAtomic(path, recolourCursor(readFile(file.absoluteFilePath()), from, to));
        }
    }
    writeFileAtomic(built + u"/index.theme", index);

    if (QFileInfo::exists(target) && !QDir(target).removeRecursively()) {
        throw Error(target + u": cannot replace"_s);
    }
    if (!QDir().rename(built, target)) {
        throw Error(target + u": cannot move into place"_s);
    }
    return true;
}

} // namespace burl
