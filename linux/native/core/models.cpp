#include "core/models.h"

namespace videre {

bool MediaItem::isAudio() const {
    return kind == Kind::Song || kind == Kind::LocalAudio ||
           (kind == Kind::Episode && !extra.value("mime").toString().startsWith("video/"));
}

bool MediaItem::isPlayable() const {
    return isAudio() || kind == Kind::Video || kind == Kind::LocalVideo || kind == Kind::Episode;
}

QString MediaItem::key() const {
    return QString::number(static_cast<int>(kind)) + ':' +
           (id.isEmpty() ? url.toString(QUrl::FullyEncoded) : id);
}

QJsonObject MediaItem::toJson() const {
    return {{"id", id}, {"title", title}, {"author", author}, {"authorId", authorId},
            {"kind", static_cast<int>(kind)}, {"thumbnail", thumbnail.toString(QUrl::FullyEncoded)},
            {"url", url.toString(QUrl::FullyEncoded)}, {"durationMs", durationMs},
            {"description", description}, {"album", album}, {"instanceId", instanceId},
            {"isPublic", isPublic}, {"live", live}, {"extra", extra}};
}

MediaItem MediaItem::fromJson(const QJsonObject &data) {
    MediaItem item;
    const int type = data.value("kind").toInt(-1);
    if (type < 0 || type > static_cast<int>(Kind::Comment))
        return item;
    item.kind = static_cast<Kind>(type);
    item.id = data.value("id").toString();
    item.title = data.value("title").toString();
    item.author = data.value("author").toString();
    item.authorId = data.value("authorId").toString();
    item.thumbnail = QUrl(data.value("thumbnail").toString(), QUrl::StrictMode);
    item.url = QUrl(data.value("url").toString(), QUrl::StrictMode);
    item.durationMs = qMax<qint64>(0, data.value("durationMs").toInteger());
    item.description = data.value("description").toString();
    item.album = data.value("album").toString();
    item.instanceId = data.value("instanceId").toString();
    item.isPublic = data.value("isPublic").toBool();
    item.live = data.value("live").toBool();
    item.extra = data.value("extra").toObject();
    return item;
}

}
