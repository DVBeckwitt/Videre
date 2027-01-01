#include "models.h"
#include "package.h"

#include <QDir>
#include <QFileInfo>
#include <QMap>
#include <QRegularExpression>
#include <QSysInfo>
#include <QVariant>
#include <algorithm>
#include <compare>

namespace videre::support {
namespace {

struct Version {
    int major;
    int minor;
    int patch;
    bool stable;
    int beta;
    auto operator<=>(const Version &) const = default;
};

std::optional<Version> parse(const QString &value) {
    static const QRegularExpression pattern(
        R"(\A(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-beta\.(0|[1-9][0-9]*))?\z)");
    if (value.size() > 64)
        return std::nullopt;
    const auto match = pattern.match(value);
    if (!match.hasMatch())
        return std::nullopt;
    int parts[4]{};
    const bool stable = match.captured(4).isEmpty();
    for (int i = 0; i < (stable ? 3 : 4); ++i) {
        bool ok;
        parts[i] = match.captured(i + 1).toInt(&ok);
        if (!ok)
            return std::nullopt;
    }
    return Version{parts[0], parts[1], parts[2], stable, parts[3]};
}

bool uploaded(const QJsonArray &assets, const QString &asset) {
    auto archAsset = asset;
    archAsset.replace("videre-linux-", "videre-linux-arch-");
    auto legacyAsset = asset;
    legacyAsset.replace(".tar.gz", "-beta.tar.gz");
    for (const auto &entry : assets) {
        const auto file = entry.toObject();
        const auto name = file.value("name");
        if ((name == asset || name == archAsset || name == legacyAsset) && file.value("state") == "uploaded")
            return true;
    }
    return false;
}

}

QStringList noteVersions() {
    const QDir notes(":/videre/releases");
    const auto files = notes.entryList({"v*.md"}, QDir::Files, QDir::NoSort);
    QMap<Version, QString> sorted;
    for (const auto &file : files) {
        const auto version = file.mid(1, file.size() - 4);
        if (auto parsed = parse(version))
            sorted.insert(*parsed, version);
    }
    auto result = sorted.values();
    std::reverse(result.begin(), result.end());
    return result;
}

QString linuxAsset() {
    if (QSysInfo::buildCpuArchitecture() == "x86_64")
        return "videre-linux-x64.tar.gz";
    if (QSysInfo::buildCpuArchitecture() == "arm64")
        return "videre-linux-arm64.tar.gz";
    return {};
}

QString systemAsset() {
    if (QSysInfo::buildCpuArchitecture() != "x86_64")
        return {};
    if (QSysInfo::productType() == "arch" || QFileInfo::exists("/etc/arch-release"))
        return QStringLiteral("videre-linux-arch-x64.tar.gz");
    if (QSysInfo::productType() == "ubuntu")
        return linuxAsset();
    return {};
}

std::optional<Package> packageFor(const Release &release, const QString &asset) {
    if (!release.newer || !parse(release.version) ||
        (asset != "videre-linux-x64.tar.gz" && asset != "videre-linux-arch-x64.tar.gz"))
        return std::nullopt;
    const auto url = QStringLiteral("https://github.com/DVBeckwitt/Videre/releases/download/v")
                     + release.version + "/" + asset;
    std::optional<Package> match;
    for (const auto &entry : release.assets) {
        const auto file = entry.toObject();
        if (file.value("name") != asset)
            continue;
        const auto size = file.value("size").toInt();
        const auto digest = file.value("digest").toString();
        static const QRegularExpression sha256(R"(\Asha256:[0-9a-f]{64}\z)");
        if (match || file.value("state") != "uploaded" || file.value("browser_download_url") != url ||
            size <= 0 || size > archiveLimit || !sha256.match(digest).hasMatch())
            return std::nullopt;
        match = Package{asset, QUrl(url), QByteArray::fromHex(digest.mid(7).toLatin1()), size};
    }
    return match;
}

QUrl releasesEndpoint(const QString &installed) {
    const auto current = parse(installed.section('+', 0, 0));
    if (!current || linuxAsset().isEmpty())
        return {};
    return QUrl(current->stable
                    ? QStringLiteral("https://api.github.com/repos/DVBeckwitt/Videre/releases/latest")
                    : QStringLiteral("https://api.github.com/repos/DVBeckwitt/Videre/releases?per_page=10"));
}

std::optional<Release> latest(const QJsonDocument &response, const QString &installed) {
    const auto current = parse(installed.section('+', 0, 0));
    const QString asset = linuxAsset();
    if (!current || asset.isEmpty() || (current->stable ? !response.isObject() : !response.isArray()))
        return std::nullopt;
    const auto releases = current->stable ? QJsonArray{response.object()} : response.array();
    std::optional<Version> best;
    Release result;
    for (const auto &entry : releases) {
        const auto release = entry.toObject();
        const auto tag = release.value("tag_name").toString();
        if (!tag.startsWith('v') || release.value("draft") != false)
            continue;
        const auto candidate = parse(tag.mid(1));
        if (!candidate || (current->stable && !candidate->stable) ||
            release.value("prerelease") != !candidate->stable || (best && *candidate <= *best) ||
            !uploaded(release.value("assets").toArray(), asset))
            continue;
        best = candidate;
        result = {tag.mid(1), *candidate > *current, release.value("assets").toArray()};
    }
    if (!best)
        return std::nullopt;
    return result;
}

QVariantMap Update::toMap(const QString &installed) const {
    return {{"installed", installed},
            {"checked", checked.toUTC().toString(Qt::ISODateWithMs)},
            {"available", available},
            {"failed", failed}};
}

Update Update::read(const QVariantMap &value, const QString &installed) {
    const auto current = parse(installed.section('+', 0, 0));
    if (!current || value.value("installed").toString() != installed)
        return {};
    const auto date = QDateTime::fromString(value.value("checked").toString(), Qt::ISODateWithMs);
    if (!date.isValid())
        return {};
    const auto name = value.value("available").toString();
    if (!name.isEmpty()) {
        const auto candidate = parse(name);
        if (!candidate || *candidate <= *current || (current->stable && !candidate->stable))
            return {};
    }
    return {date, name, value.value("failed").toBool()};
}

QUrl Update::link() const {
    if (!parse(available))
        return {};
    return QUrl(QStringLiteral("https://github.com/DVBeckwitt/Videre/releases/tag/v") + available);
}

qint64 Update::nextCheckMs(const QDateTime &now) const {
    constexpr qint64 idleDelay = 15 * 1000;
    if (!checked.isValid() || now < checked)
        return idleDelay;
    return qMax(idleDelay, now.msecsTo(checked.toUTC().addDays(1)));
}

}
