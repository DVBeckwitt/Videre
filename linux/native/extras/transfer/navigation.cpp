#include "navigation.h"
#include "profiles_p.h"

#include <QJsonDocument>
#include <QSet>

namespace videre::transfer {
namespace {

const QMap<QString, QString> routes{{"home", "home"},          {"music", "music"},
                                    {"history", "history"},    {"subscription", "subscriptions"},
                                    {"playlist", "playlists"}, {"trending", "trending"},
                                    {"downloads", "downloads"}};
const QStringList desktopOrder{"home",          "trending", "music",    "playlists",
                               "subscriptions", "history",  "downloads"};
const QStringList extraLinks{"popular", "queue", "search", "searchHistory"};
constexpr int bottomLimit = 5;

void check(bool valid) {
    if (!valid)
        throw Invalid{QObject::tr("The navigation settings are invalid.")};
}

bool tab(const QString &name) {
    return name != "downloads" && name != "queue" && name != "search";
}

void add(QJsonArray &settings, const QString &key, const QJsonObject &value) {
    const auto text = QString::fromUtf8(QJsonDocument(value).toJson(QJsonDocument::Compact));
    settings.append(QJsonObject{{"name", key}, {"value", text}});
}

QStringList visibleTabs(const QJsonObject &layout, QString &startup) {
    const auto version = layout.value("version");
    const bool legacy = version.isUndefined() || version.isNull();
    check(legacy || version == 2);
    check(layout.value("bottom").isArray() && layout.value("top").isArray());
    const auto bottom = layout.value("bottom").toArray();
    const auto top = layout.value("top").toArray();
    startup = layout.value("startup").toString();
    check(bottom.size() >= 2 && bottom.size() <= bottomLimit && bottom.contains(startup) && tab(startup));
    QStringList names;
    for (const auto &section : {bottom, top}) {
        for (const auto &entry : section) {
            const auto name = entry.toString();
            check((routes.contains(name) || extraLinks.contains(name)) && !names.contains(name));
            names.append(name);
        }
    }
    if (legacy && !names.contains("music")) {
        const bool room = bottom.size() < bottomLimit;
        const auto position = names.indexOf("search", room ? 0 : bottom.size());
        const auto end = room ? bottom.size() : names.size();
        names.insert(position < 0 ? end : qMin(position, end), "music");
    }
    return names;
}

}

void readNavigation(const QMap<QString, QString> &layout, QJsonObject &preferences, QStringList &warnings) {
    if (layout.contains("home-tabs-layout")) {
        const auto text = layout.value("home-tabs-layout");
        check(text.size() <= 65536);
        const auto tabs = QJsonDocument::fromJson(text.toUtf8()).object();
        check(tabs.value("version") == 1 && tabs.value("continueWatching").isBool());
        QJsonArray sections;
        if (tabs.value("continueWatching").toBool())
            sections.append("continueWatching");
        const auto order = tabs.value("enabledOrder");
        if (order.isUndefined() || order.isNull()) {
            sections.append("topics");
        } else {
            check(order.isArray() && order.toArray().size() <= 100);
            for (const auto &entry : order.toArray()) {
                const auto id = entry.toString();
                if (id == "yourFeeds") {
                    if (!sections.contains("feed"))
                        sections.append("feed");
                } else if (id != "forYou" && id != "discover") {
                    check(id.startsWith("topic:") && id.size() > 6 && id.size() <= 518);
                    if (!sections.contains("topics"))
                        sections.append("topics");
                }
            }
            if (!order.toArray().isEmpty())
                warnings.append(
                    QObject::tr("Your Android Home recommendations and individual topics stay on Android."));
        }
        preferences.insert("homeSections", sections);
    }
    const bool phone = layout.contains("phone-navigation");
    if (!phone && !layout.contains("on-open") && !layout.contains("app-layout"))
        return;
    QString startup;
    QStringList links;
    if (phone) {
        const auto text = layout.value("phone-navigation");
        check(text.size() <= 2048);
        links = visibleTabs(QJsonDocument::fromJson(text.toUtf8()).object(), startup);
    } else {
        bool ok = false;
        const auto index = layout.value("on-open", "0").toInt(&ok);
        check(ok && index >= 0 && index <= 10);
        links = layout.value("app-layout", "home,subscription,playlist,history").split(',');
        QSet<QString> seen;
        for (const auto &name : std::as_const(links)) {
            check((routes.contains(name) || extraLinks.contains(name)) && !seen.contains(name));
            seen.insert(name);
        }
        startup = links.value(index);
    }
    QStringList order;
    for (const auto &name : std::as_const(links))
        if (routes.contains(name))
            order.append(routes.value(name));
    if (order.isEmpty() || !routes.contains(startup)) {
        warnings.append(QObject::tr("The selected Android start page is unavailable on Linux."));
        return;
    }
    preferences.insert("startupPage", routes.value(startup));
    if (phone || layout.contains("app-layout"))
        preferences.insert("sidebarOrder", QJsonArray::fromStringList(order));
    if (phone) {
        QJsonArray hidden;
        for (const auto &route : desktopOrder)
            if (!order.contains(route))
                hidden.append(route);
        preferences.insert("hiddenSidebarItems", hidden);
    }
}

void writeNavigation(const QJsonObject &preferences, QJsonArray &settings, QStringList &warnings) {
    if (preferences.contains("homeSections")) {
        const auto sections = preferences.value("homeSections").toArray();
        QJsonObject tabs{{"version", 1}, {"continueWatching", sections.contains("continueWatching")}};
        if (!sections.contains("topics")) {
            QJsonArray order;
            if (sections.contains("feed"))
                order.append("yourFeeds");
            tabs.insert("enabledOrder", order);
        }
        add(settings, "home-tabs-layout", tabs);
    }
    if (!preferences.contains("sidebarOrder") && !preferences.contains("hiddenSidebarItems") &&
        !preferences.contains("startupPage"))
        return;
    const auto hidden = preferences.value("hiddenSidebarItems").toArray();
    const auto startup = routes.key(preferences.value("startupPage").toString("home"));
    const auto order = preferences.value("sidebarOrder").toArray();
    QStringList links;
    auto append = [&](const QString &route) {
        const auto name = routes.key(route);
        if (!name.isEmpty() && !hidden.contains(route) && !links.contains(name))
            links.append(name);
    };
    for (const auto &entry : order)
        append(entry.toString());
    for (const auto &route : desktopOrder)
        append(route);
    if (!links.contains(startup) || !tab(startup)) {
        warnings.append(QObject::tr("Your Linux start page cannot be used as an Android phone tab."));
        return;
    }
    if (links.indexOf(startup) >= bottomLimit)
        links.move(links.indexOf(startup), bottomLimit - 1);
    links.append("search");
    links.append("queue");
    add(settings, "phone-navigation",
        {{"version", 2},
         {"startup", startup},
         {"bottom", QJsonArray::fromStringList(links.mid(0, bottomLimit))},
         {"top", QJsonArray::fromStringList(links.mid(bottomLimit))}});
}

}
