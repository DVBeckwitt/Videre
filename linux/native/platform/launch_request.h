#pragma once

#include <QList>
#include <QStringList>
#include <QUrl>

namespace videre {

class App;

struct LaunchRequest {
    enum class Kind {
        Activate,
        MusicHome,
        MusicSearch,
        MusicLibrary,
        ShuffleLocal,
        LocalFile,
        Video,
        Channel,
        Playlist,
        Search
    };
    Kind kind;
    QString value;
    qint64 startSeconds = -1;
    bool music = false;
};

inline constexpr int maxLaunchArguments = 16;
inline constexpr int maxLaunchArgumentSize = 8192;

QStringList normalizeArguments(const QStringList &args);
QList<LaunchRequest> parseLaunchRequests(const QStringList &args, const QUrl &selectedInstance = {});

void dispatchLaunch(App &app, const QStringList &args);

} // namespace videre
