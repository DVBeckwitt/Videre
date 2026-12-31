#include "feeds.h"

#include <QCoreApplication>
#include <QMap>
#include <algorithm>

namespace videre::charts {
namespace {
QString tr(const char *label) {
    return QCoreApplication::translate("MusicCharts", label);
}

const QMap<QString, QString> &spotifyLists() {
    static const QMap<QString, QString> values{
        {"GLOBAL", "37i9dQZEVXbMDoHDwVN2tF"}, {"AU", "37i9dQZEVXbJPcfkRz0wJ0"},
        {"BR", "37i9dQZEVXbMXbN3EUUhlg"},     {"CA", "37i9dQZEVXbKj23U1GF4IR"},
        {"DE", "37i9dQZEVXbJiZcmkrIHGU"},     {"FR", "37i9dQZEVXbIPWwFssbupI"},
        {"GB", "37i9dQZEVXbLnolsZ8PSNw"},     {"IN", "37i9dQZEVXbLZ52XmnySJg"},
        {"JP", "37i9dQZEVXbKXQ4mDTEBXq"},     {"KR", "37i9dQZEVXbNxXF4SkHj9F"},
        {"MX", "37i9dQZEVXbO3qyFxbkOE1"},     {"SG", "37i9dQZEVXbK4gjvS1FjPY"},
        {"TR", "37i9dQZEVXbIVYVBNw9D5K"},     {"US", "37i9dQZEVXbLRQDuF5jeBp"},
    };
    return values;
}

const QMap<QString, QList<int>> &storefronts() {
    static const QList<int> fullIds{2, 4, 5, 6, 8, 10, 11, 12, 15, 16, 19, 22, 24, 1153};
    static const QList<int> australiaAndNewZealand{2, 4, 5, 6, 10, 15, 19, 24, 1153};
    static const QList<int> britainAndIreland{2, 4, 5, 6, 10, 11, 15, 16, 19, 24, 1153};
    static const QList<int> hongKongAndTaiwan{2, 5, 8, 10, 11, 15, 27};
    static const QMap<QString, QList<int>> markets{
        {"AU", australiaAndNewZealand},
        {"BR", {4, 8, 10, 11, 12, 15, 16, 19, 22, 24, 1153, 1223, 1228, 1229}},
        {"CA", {4, 5, 6, 8, 10, 12, 15, 16, 19, 22, 24, 1153}},
        {"CN", {2, 4, 5, 6, 8, 10, 11, 12, 15, 16, 22, 24, 1153}},
        {"DE", {2, 4, 5, 10, 11, 12, 15, 16, 19, 24, 1153}},
        {"ES", fullIds},
        {"FR", {2, 4, 5, 8, 10, 11, 12, 15, 16, 19, 24, 1153}},
        {"GB", britainAndIreland},
        {"HK", hongKongAndTaiwan},
        {"IE", britainAndIreland},
        {"IN", {5, 8, 11}},
        {"IT", fullIds},
        {"JP", {4, 5, 8, 11, 15, 16, 24, 27, 1153}},
        {"KR", fullIds},
        {"MX", fullIds},
        {"NL", fullIds},
        {"NZ", australiaAndNewZealand},
        {"SE", fullIds},
        {"TR", {2, 4, 5, 6, 10, 11, 12, 15, 16, 19, 24, 1153, 1223, 1228, 1229}},
        {"TW", hongKongAndTaiwan},
        {"US", fullIds},
        {"ZA", {2, 4, 5, 6, 10, 11, 12, 15, 16, 19, 22, 24, 1153}},
    };
    return markets;
}

QString genreLabel(int id) {
    switch (id) {
    case 2:
        return tr("Blues");
    case 4:
        return tr("Children’s music");
    case 5:
        return tr("Classical");
    case 6:
        return tr("Country");
    case 7:
        return tr("Electronic");
    case 8:
        return tr("Holiday");
    case 10:
        return tr("Singer-songwriter");
    case 11:
        return tr("Jazz");
    case 12:
        return tr("Latin");
    case 14:
        return tr("Pop");
    case 15:
        return tr("R&B/Soul");
    case 16:
        return tr("Soundtrack");
    case 17:
        return tr("Dance");
    case 18:
        return tr("Hip-hop/Rap");
    case 19:
        return tr("World");
    case 20:
        return tr("Alternative");
    case 21:
        return tr("Rock");
    case 22:
        return tr("Christian");
    case 24:
        return tr("Reggae");
    case 27:
        return tr("J-pop");
    case 51:
        return tr("K-pop");
    case 1153:
        return tr("Metal");
    case 1223:
        return tr("Forró");
    case 1228:
        return tr("Sertanejo");
    case 1229:
        return tr("Baile funk");
    }
    return {};
}

QList<Edition> youtubeLists(const QString &market) {
    QList<Edition> choices;
    auto list = [&](const QString &name, const QString &id, bool verify = false) {
        choices.append(Edition{name, Feed::Playlist, id, {}, verify});
    };
    if (market == "GLOBAL") {
        list(tr("Top songs"), "PL4fGSI1pDJn6puJdseH2Rt9sMvt9E2M4i");
        list(tr("Top music videos"), "PL4fGSI1pDJn5kI81J1fYWK5eZRl1zJ5kM");
    }
    if (market == "BR") {
        list(tr("Top music videos"), "PL4fGSI1pDJn4Gs2meaJRo9O8PNYvhjHIg");
    }
    if (market == "IN") {
        list(tr("Top music videos"), "PL4fGSI1pDJn40WjZ6utkIuj2rNg-7iGsq");
    }
    if (market == "JP") {
        list(tr("Top songs"), "PL4fGSI1pDJn4-UIb6RKHdxam-oAUULIGB");
        list(tr("Top music videos"), "PL4fGSI1pDJn5FhDrWnRp2NLzJCoPliNgT");
    }
    if (market == "MX") {
        list(tr("Top music videos"), "PL4fGSI1pDJn5cDciLg1q9tabl7gzBZWOp");
    }
    if (market == "KR") {
        list(tr("Top songs"), "PL4fGSI1pDJn6jXS_Tv_N9B8Z0HTRVJE0m");
    }
    if (market == "SG") {
        list(tr("Top music videos"), "PL4fGSI1pDJn6NXctD9ORkRNLT7DwyhIOw");
    }
    if (market == "TR") {
        list(tr("Top music videos"), "PL4fGSI1pDJn6rnJKpaAkK1XK8QUfa9KqP");
    }
    if (market == "US") {
        list(tr("Top music videos"), "PL4fGSI1pDJn69On1f-8NAvX_CYlx7QyZc");
        list(tr("Country & Americana"), "PL4fGSI1pDJn4EBsWVeFpcSAVOFMfhyipg", true);
        list(tr("Dance & electronic"), "PL4fGSI1pDJn4rBU0RHnR6-b1_uE20CzRH", true);
        list(tr("Hard rock & metal"), "PL4fGSI1pDJn4w4wTTgOmP_S80PoCtbGrL", true);
        list(tr("Hip-hop/rap"), "PL4fGSI1pDJn4fmCoF1vKHLtivI0f9yHiF", true);
        list(tr("Jazz"), "PL4fGSI1pDJn7Wkr6Ll6ds1AhA42rT8uaU", true);
        list(tr("Latin"), "PL4fGSI1pDJn5O8siDeZuI_4hbk6JWtTX1", true);
        list(tr("Pop"), "PL4fGSI1pDJn77aK7sAW2AT0oOzo5inWY8", true);
        list(tr("Rock"), "PL4fGSI1pDJn5LOptOQixqnzXNGjNXAgYY", true);
    }
    return choices;
}
}

QString providerKey(Provider provider) {
    switch (provider) {
    case Provider::YouTube:
        return "youtubeMusic";
    case Provider::Apple:
        return "appleMusic";
    case Provider::Spotify:
        return "spotify";
    case Provider::Amazon:
        return "amazonMusic";
    }
    return {};
}

QStringList markets(Provider provider) {
    switch (provider) {
    case Provider::YouTube:
        return {"GLOBAL", "BR", "IN", "JP", "MX", "KR", "SG", "TR", "US"};
    case Provider::Apple:
        return storefronts().keys();
    case Provider::Spotify:
        return spotifyLists().keys();
    case Provider::Amazon:
        return {"GLOBAL"};
    }
    return {};
}

QList<Edition> editions(Provider provider, const QString &market) {
    if (!markets(provider).contains(market))
        return {};
    switch (provider) {
    case Provider::YouTube:
        return youtubeLists(market);
    case Provider::Spotify: {
        const auto id = spotifyLists().value(market);
        return {{tr("Top 50"), Feed::Top50, id, QUrl("https://open.spotify.com/embed/playlist/" + id)}};
    }
    case Provider::Amazon:
        return {{tr("Weekly chart via Soundcharts"), Feed::Soundcharts, market,
                 QUrl("https://soundcharts.com/en/charts/amazon/worldwide")}};
    case Provider::Apple: {
        const auto country = market.toLower();
        QList<Edition> choices{{tr("Most played"), Feed::Apple, market,
                                QUrl("https://rss.marketingtools.apple.com/api/v2/" + country +
                                     "/music/most-played/50/songs.json")}};
        auto groups = storefronts().value(market);
        groups.append(QList<int>{7, 14, 17, 18, 20, 21, 51});
        std::sort(groups.begin(), groups.end(),
                  [](int a, int b) { return genreLabel(a).localeAwareCompare(genreLabel(b)) < 0; });
        for (int genre : std::as_const(groups)) {
            const auto code = QString::number(genre);
            choices.append(Edition{
                genreLabel(genre), Feed::AppleGenre, code,
                QUrl("https://music.apple.com/" + country + "/new/top-charts/songs/?genreId=" + code)});
        }
        for (int genre : std::as_const(groups)) {
            const auto code = QString::number(genre);
            choices.append(Edition{tr("iTunes sales · %1").arg(genreLabel(genre)), Feed::Store, code,
                                   QUrl("https://itunes.apple.com/" + country +
                                        "/rss/topsongs/limit=100/genre=" + code + "/json")});
        }
        return choices;
    }
    }
    return {};
}

int byteLimit(Feed feed) {
    switch (feed) {
    case Feed::Playlist:
        return 0;
    case Feed::Apple:
        return 128 * 1024;
    case Feed::ListenBrainz:
        return 256 * 1024;
    case Feed::AppleGenre:
    case Feed::Store:
        return 512 * 1024;
    case Feed::Top50:
    case Feed::Soundcharts:
        return 1024 * 1024;
    }
    return 0;
}

QByteArray accept(Feed feed) {
    if (feed == Feed::Apple || feed == Feed::ListenBrainz)
        return "application/json";
    if (feed == Feed::Store)
        return "application/json, text/javascript";
    return "text/html";
}

}
