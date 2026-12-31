#include "feeds.h"

#include <QCoreApplication>
#include <QDate>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLocale>
#include <QRegularExpression>
#include <QSet>
#include <libxml/HTMLparser.h>
#include <memory>

namespace videre::charts {
namespace {

QString tr(const char *text) {
    return QCoreApplication::translate("MusicCharts", text);
}

QString label(const QString &value) {
    static const QRegularExpression invalid(
        R"([\x00-\x1f\x7f-\x9f\x{202a}-\x{202e}\x{2066}-\x{2069}]|^\?+$)");
    if (value.size() > 512 || invalid.match(value).hasMatch())
        return {};
    return value.simplified();
}

bool catalogId(const QString &id) {
    static const QRegularExpression digits(R"(\A[0-9]{1,24}\z)");
    return digits.match(id).hasMatch();
}

QJsonObject member(const QJsonObject &value, std::initializer_list<const char *> path) {
    auto result = value;
    for (auto name : path)
        result = result.value(name).toObject();
    return result;
}

QJsonObject first(const QJsonValue &value) {
    const auto rows = value.toArray();
    return rows.isEmpty() ? QJsonObject{} : rows.first().toObject();
}

Snapshot apple(const Edition &edition, const QJsonObject &feed) {
    if (feed["country"].toString().toUpper() != edition.code)
        return {};
    const auto rows = feed["results"].toArray();
    if (rows.size() > maxEntries)
        return {};
    Snapshot chart;
    for (qsizetype i = 0; i < rows.size(); ++i) {
        const auto row = rows.at(i).toObject();
        const auto name = label(row["name"].toString());
        const auto artist = label(row["artistName"].toString());
        if (!name.isEmpty() && !artist.isEmpty())
            chart.rows.append({int(i + 1), name, artist});
    }
    return chart;
}

Snapshot store(const Edition &edition, const QJsonObject &feed) {
    if (feed["id"].toObject()["label"].toString() != edition.url.toString())
        return {};
    const auto rows = feed["entry"].toArray();
    if (rows.size() > 100)
        return {};
    Snapshot chart;
    for (qsizetype i = 0; i < rows.size() && chart.rows.size() < maxEntries; ++i) {
        const auto row = rows.at(i).toObject();
        const auto content = row["im:contentType"].toObject();
        if (content["attributes"].toObject()["term"].toString() != "Music" ||
            member(content, {"im:contentType", "attributes"})["term"].toString() != "Track" ||
            member(row, {"category", "attributes"})["im:id"].toString() != edition.code ||
            !catalogId(member(row, {"id", "attributes"})["im:id"].toString()))
            continue;
        const auto name = label(row["im:name"].toObject()["label"].toString());
        const auto artist = label(row["im:artist"].toObject()["label"].toString());
        if (!name.isEmpty() && !artist.isEmpty())
            chart.rows.append({int(i + 1), name, artist});
    }
    return chart;
}

Snapshot genre(const Edition &edition, const QJsonObject &document) {
    const auto data = first(document["data"])["data"].toObject();
    const auto section = first(data["sections"]);
    if (data["canonicalURL"].toString() != edition.url.toString() ||
        section["itemKind"].toString() != "trackLockup")
        return {};
    const auto rows = section["items"].toArray();
    Snapshot chart;
    int last = 0;
    for (qsizetype i = 0; i < rows.size() && i < maxEntries; ++i) {
        const auto row = rows.at(i).toObject();
        const auto descriptor = row["contentDescriptor"].toObject();
        if (descriptor["kind"].toString() != "song" ||
            !catalogId(descriptor["identifiers"].toObject()["storeAdamID"].toString()))
            continue;
        const auto rank = row["rankingText"].toString().toInt();
        const auto title = label(row["title"].toString());
        const auto artists = row["subtitleLinks"].toArray();
        if (title.isEmpty() || rank <= 0 || rank > 200 || artists.isEmpty() || artists.size() > 32)
            continue;
        QStringList names;
        for (const auto &artist : artists)
            names.append(label(artist.toObject()["title"].toString()));
        const auto artist = label(names.join(", "));
        if (names.contains(QString()) || artist.isEmpty())
            continue;
        if (rank <= last)
            return {};
        last = rank;
        chart.rows.append({rank, title, artist});
    }
    return chart;
}

Snapshot spotify(const Edition &edition, const QJsonObject &document) {
    const auto playlist = member(document, {"props", "pageProps", "state", "data", "entity"});
    const auto rows = playlist["trackList"].toArray();
    if (playlist["uri"].toString() != "spotify:playlist:" + edition.code ||
        playlist["type"].toString() != "playlist" || playlist["subtitle"].toString() != "Spotify" ||
        !playlist["name"].toString().startsWith("Top 50 - ") || rows.isEmpty() || rows.size() > maxEntries)
        return {};
    static const QRegularExpression published(R"(\Aspotify:track:[A-Za-z0-9]{22}\z)");
    Snapshot chart;
    for (const auto &item : rows) {
        const auto row = item.toObject();
        const auto title = label(row["title"].toString());
        const auto artist = label(row["subtitle"].toString());
        if (!published.match(row["uri"].toString()).hasMatch() || title.isEmpty() || artist.isEmpty())
            return {};
        chart.rows.append({int(chart.rows.size() + 1), title, artist});
    }
    if (chart.rows.size() < maxEntries)
        chart.note = tr("Spotify returned a partial Top 50. Refresh to try again.");
    return chart;
}

QString takeString(xmlChar *text) {
    if (!text)
        return {};
    auto result = QString::fromUtf8(reinterpret_cast<const char *>(text));
    xmlFree(text);
    return result;
}

QString attribute(xmlNode *node, const char *name) {
    return takeString(xmlGetProp(node, reinterpret_cast<const xmlChar *>(name)));
}

QString text(xmlNode *node) {
    return node ? takeString(xmlNodeGetContent(node)).trimmed() : QString{};
}

bool element(xmlNode *node, const char *name) {
    return xmlStrEqual(node->name, reinterpret_cast<const xmlChar *>(name));
}

bool tagged(xmlNode *node, const QString &name) {
    return attribute(node, "class").simplified().split(' ').contains(name);
}

template <typename Predicate> xmlNode *find(xmlNode *parent, const Predicate &matches) {
    if (!parent)
        return nullptr;
    for (auto *node = xmlFirstElementChild(parent); node; node = xmlNextElementSibling(node)) {
        if (matches(node))
            return node;
        if (auto *nested = find(node, matches))
            return nested;
    }
    return nullptr;
}

xmlNode *byClass(xmlNode *parent, const QString &name) {
    return find(parent, [&](xmlNode *node) { return tagged(node, name); });
}

Snapshot amazon(xmlNode *root) {
    auto *header = byClass(root, "chart-hero__body");
    auto *list = byClass(root, "chart-panel__list");
    const auto heading = text(find(header, [](xmlNode *node) { return element(node, "h1"); }));
    const auto week = text(byClass(header, "chart-page__subtitle"));
    const QLocale english(QLocale::English, QLocale::UnitedStates);
    if (!list || heading != "Amazon Charts - Global" || !week.startsWith("Week of ") ||
        !english.toDate(week.mid(8), "MMMM d, yyyy").isValid())
        return {};
    QList<xmlNode *> rows;
    find(list, [&](xmlNode *node) {
        if (element(node, "a") && tagged(node, "rank"))
            rows.append(node);
        return rows.size() == 100;
    });
    static const QRegularExpression song(R"(\A/en/song/[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z)");
    QSet<QString> seen;
    Snapshot chart;
    for (qsizetype i = 0; i < rows.size() && chart.rows.size() < maxEntries; ++i) {
        auto *row = rows.at(i);
        const auto path = attribute(row, "href");
        const auto rank = text(byClass(row, "rank__position")).toInt();
        const auto title = label(text(byClass(row, "rank__name")));
        const auto artist = label(text(byClass(row, "rank__artists")));
        if (rank != i + 1 || !song.match(path).hasMatch() || title.isEmpty() || artist.isEmpty() ||
            xmlHasProp(row, reinterpret_cast<const xmlChar *>("hidden")) ||
            attribute(row, "aria-hidden") == "true") {
            if (i < maxEntries)
                return {};
            continue;
        }
        if (seen.contains(path))
            continue;
        seen.insert(path);
        chart.rows.append({rank, title, artist});
    }
    chart.note = tr("%1 · via Soundcharts").arg(week);
    return chart;
}

}

Snapshot parse(const Edition &edition, const QByteArray &bytes) {
    const auto feed = edition.feed;
    if (feed == Feed::ListenBrainz || bytes.isEmpty() || bytes.size() > byteLimit(feed) ||
        bytes.contains('\0'))
        return {};
    if (feed == Feed::Apple || feed == Feed::Store) {
        const auto root = QJsonDocument::fromJson(bytes).object()["feed"].toObject();
        return feed == Feed::Apple ? apple(edition, root) : store(edition, root);
    }

    constexpr int options = HTML_PARSE_NONET | HTML_PARSE_NODEFDTD | HTML_PARSE_COMPACT | HTML_PARSE_NOERROR |
                            HTML_PARSE_NOWARNING;
    std::unique_ptr<xmlDoc, decltype(&xmlFreeDoc)> page(
        htmlReadMemory(bytes.constData(), int(bytes.size()), nullptr, "UTF-8", options), xmlFreeDoc);
    if (!page)
        return {};
    auto *root = xmlDocGetRootElement(page.get());
    if (feed == Feed::Soundcharts)
        return amazon(root);
    auto *script = find(root, [feed](xmlNode *node) {
        if (!element(node, "script"))
            return false;
        const auto id = attribute(node, "id");
        return feed == Feed::Top50 ? id == "__NEXT_DATA__" && attribute(node, "type") == "application/json"
                                   : id == "serialized-server-data";
    });
    if (!script)
        return {};
    const auto data = QJsonDocument::fromJson(text(script).toUtf8()).object();
    return feed == Feed::Top50 ? spotify(edition, data) : genre(edition, data);
}

}
