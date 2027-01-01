#include "LocalCatalog.h"
#include "FileRevision.h"
#include "LibraryMedia.h"

#include <QDialog>
#include <QDialogButtonBox>
#include <QDir>
#include <QLabel>
#include <QListWidget>
#include <QPushButton>
#include <QRegularExpression>
#include <QVBoxLayout>

namespace videre::library {
namespace {

constexpr auto visibilityKey = "localMusicVisibility";
constexpr qint64 recordingToleranceMs = 3000;

QString fileIdentity(const FileRevision &revision) {
    return QString("%1:%2:%3:%4")
        .arg(revision.device)
        .arg(revision.inode)
        .arg(revision.bytes)
        .arg(revision.modifiedNs);
}

QString label(QString text) {
    return text.simplified()
        .replace(QChar(0x2019), '\'')
        .normalized(QString::NormalizationForm_C)
        .toCaseFolded();
}

bool unknown(const QString &value) {
    static const QSet<QString> invalid{
        "", "<unknown>", "unknown", "unknown artist", "unknown title", "untitled", "various artists"};
    return invalid.contains(value);
}

QString songTitle(QString title, const QString &artist) {
    static const QRegularExpression presentation(
        R"(\s*(?:[[(]\s*(?:official (?:music )?(?:video|audio)|(?:official )?lyric video|official visuali[sz]er|music video)\s*[\])]|[-–—|] official (?:audio|(?:music )?video))$)");
    static const QRegularExpression credit(R"(\s+[-–—]\s+)");
    title.remove(presentation);
    const auto match = credit.match(title);
    if (match.hasMatch() && title.first(match.capturedStart()) == artist)
        title.remove(0, match.capturedEnd());
    return title;
}

bool compatibleAlbum(const QString &wanted, const QString &local) {
    if (wanted == local)
        return true;
    if (!wanted.isEmpty() && !local.isEmpty())
        return false;
    static const QRegularExpression edition(
        R"(\b(live|demos?|instrumentals?|remix(?:es)?|dj mix|remaster(?:ed)?|radio edit|sped up|slowed|cover|unplugged|acoustic|karaoke|re-recorded)\b)");
    return !edition.match(wanted.isEmpty() ? local : wanted).hasMatch();
}

bool alternateRecording(const Track &track) {
    static const QRegularExpression alternate(R"(\b(live|demo|dj[ -]?mix|remix)\b)",
                                              QRegularExpression::CaseInsensitiveOption);
    return alternate.match(track.releaseType).hasMatch();
}

QSet<QString> settingsSet(const QVariant &value) {
    const auto values = value.toStringList();
    return {values.cbegin(), values.cend()};
}

}

LocalCatalog::LocalCatalog(Store &store)
    : store(store), privateFolder(QDir(store.root()).absolutePath() + '/') {
    loadProfile();
}

void LocalCatalog::loadProfile() {
    const auto values = store.setting(visibilityKey).toMap();
    hidden = values.value("songs").toMap();
    excluded = settingsSet(values.value("folders"));
    suppressExplicit = values.value("hideExplicit").toBool();
}

void LocalCatalog::reset(const Tracks &tracks) {
    songs = tracks;
    explicitPaths.clear();
    songs.removeIf([this](const Track &track) {
        if (suppressExplicit && track.isExplicit)
            explicitPaths.insert(track.path);
        return !visible(track.path, track.isExplicit) ||
               (!hidden.isEmpty() && hidden.contains(fileIdentity(track.revision)));
    });
    byPath.clear();
    byTitle.clear();
    byPath.reserve(songs.size());
    byTitle.reserve(songs.size());
    for (qsizetype i = 0; i < songs.size(); ++i) {
        const auto &track = songs.at(i);
        byPath.insert(track.path, i);
        if (!track.artist.isEmpty() && !track.isCue() && track.durationMs > 0) {
            const auto title = label(track.title);
            byTitle.insert(title, i);
        }
    }
}

const Tracks &LocalCatalog::tracks() const {
    return songs;
}

const Track *LocalCatalog::find(const QString &path) const {
    const auto pos = byPath.constFind(path);
    return pos == byPath.cend() ? nullptr : &songs.at(pos.value());
}

const Track *LocalCatalog::match(const MediaItem &song) const {
    if (byTitle.isEmpty() || song.kind != Kind::Song || !song.isPublic || song.live ||
        song.durationMs <= 0 || song.id.isEmpty() || song.url.isLocalFile() ||
        song.extra.value("isUpcoming").toBool() || song.extra.value("isShort").toBool() ||
        song.extra.value("downloaded").toBool() || song.extra.value("manualVersion").toBool())
        return nullptr;
    auto artist = label(song.author);
    if (artist.endsWith(" - topic"))
        artist.chop(8);
    const auto title = songTitle(label(song.title), artist);
    if (unknown(title) || unknown(artist))
        return nullptr;
    const auto range = byTitle.equal_range(title);
    if (range.first == range.second)
        return nullptr;
    const auto album = label(song.album);
    const Track *result = nullptr;
    for (auto it = range.first; it != range.second; ++it) {
        const auto &track = songs.at(it.value());
        if (track.revision.bytes <= 0 || qAbs(track.durationMs - song.durationMs) > recordingToleranceMs ||
            label(track.artist) != artist || !compatibleAlbum(album, label(track.album)) ||
            alternateRecording(track))
            continue;
        if (result)
            return nullptr;
        result = &track;
    }
    if (result && store.setting("music.preferServer." + song.id, false).toBool())
        return nullptr;
    return result;
}

bool LocalCatalog::visible(const QString &path, bool explicitContent) const {
    if (path.startsWith(privateFolder) || (suppressExplicit && explicitContent))
        return false;
    if (excluded.isEmpty())
        return true;
    auto slash = path.lastIndexOf('/');
    while (slash > 0) {
        if (excluded.contains(path.left(slash)))
            return false;
        slash = path.lastIndexOf('/', slash - 1);
    }
    return !excluded.contains("/");
}

bool LocalCatalog::allows(const MediaItem &item) const {
    const auto path = item.url.toLocalFile();
    if ((item.extra.contains("cuePath") && !allowsCollection(item.extra.value("cuePath").toString())) ||
        !visible(path, item.extra.value("explicit").toBool()) || explicitPaths.contains(path) ||
        (suppressExplicit && !item.extra.contains("explicit") && !find(path)))
        return false;
    if (hidden.isEmpty())
        return true;
    const auto revision = fileRevision(path);
    return revision && !hidden.contains(fileIdentity(*revision)) && !hidden.contains(item.id);
}

bool LocalCatalog::allowsClip(const Track &clip) const {
    return clip.isCue() && find(clip.path) && allowsCollection(clip.cuePath) &&
           (hidden.isEmpty() || !hidden.contains(localId(clip)));
}

bool LocalCatalog::allowsCollection(const QString &path) const {
    return visible(path, false);
}

bool LocalCatalog::hidesExplicit() const {
    return suppressExplicit;
}

int LocalCatalog::hiddenCount() const {
    return int(hidden.size() + excluded.size());
}

void LocalCatalog::save() {
    store.setSetting(
        visibilityKey,
        QVariantMap{{"songs", hidden}, {"folders", excluded.values()}, {"hideExplicit", suppressExplicit}});
}

void LocalCatalog::hide(const Tracks &tracks) {
    for (const auto &track : tracks) {
        if (const auto *current = find(track.path); current && current->revision == track.revision) {
            if (track.isCue())
                hidden.insert(localId(track), track.title + " · " + track.cuePath);
            else
                hidden.insert(fileIdentity(track.revision), track.path);
        }
    }
    save();
}

void LocalCatalog::exclude(const QString &folder) {
    if (folder.isEmpty() || !QDir::isAbsolutePath(folder) || folder != QDir::cleanPath(folder))
        return;
    const auto prefix = folder.endsWith('/') ? folder : folder + '/';
    for (const auto &track : std::as_const(songs)) {
        const auto root = track.root.endsWith('/') ? track.root : track.root + '/';
        if (track.path.startsWith(prefix) && (folder == track.root || folder.startsWith(root))) {
            excluded.insert(folder);
            save();
            return;
        }
    }
}

void LocalCatalog::hideExplicit(bool enabled) {
    suppressExplicit = enabled;
    save();
}

bool LocalCatalog::restore(QWidget *parent) {
    QDialog dialog(parent);
    dialog.setWindowTitle(QObject::tr("Hidden music"));
    dialog.resize(600, 420);
    QObject::connect(&store, &Store::profileAboutToChange, &dialog, &QDialog::reject);
    auto *layout = new QVBoxLayout(&dialog);
    auto *label = new QLabel(QObject::tr("Select the files and folders to show in this profile."), &dialog);
    label->setWordWrap(true);
    layout->addWidget(label);
    auto *list = new QListWidget(&dialog);
    list->setSelectionMode(QAbstractItemView::ExtendedSelection);
    list->setAccessibleName(QObject::tr("Hidden files and folders"));
    layout->addWidget(list);
    auto add = [list](const QString &title, const QString &key, bool folder) {
        auto *row = new QListWidgetItem(title, list);
        row->setData(Qt::UserRole, key);
        row->setData(Qt::UserRole + 1, folder);
    };
    for (const auto &folder : std::as_const(excluded))
        add(QObject::tr("Folder · %1").arg(folder), folder, true);
    for (auto it = hidden.cbegin(); it != hidden.cend(); ++it)
        add(it.value().toString(), it.key(), false);
    list->sortItems();
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Cancel, &dialog);
    auto *selectAll = buttons->addButton(QObject::tr("Select all"), QDialogButtonBox::ActionRole);
    auto *restore = buttons->addButton(QObject::tr("Restore"), QDialogButtonBox::AcceptRole);
    restore->setEnabled(false);
    layout->addWidget(buttons);
    QObject::connect(selectAll, &QPushButton::clicked, list, &QListWidget::selectAll);
    QObject::connect(list, &QListWidget::itemSelectionChanged, &dialog,
                     [=] { restore->setEnabled(list->selectionModel()->hasSelection()); });
    QObject::connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
    QObject::connect(buttons, &QDialogButtonBox::accepted, &dialog, &QDialog::accept);
    if (dialog.exec() != QDialog::Accepted)
        return false;
    const auto selected = list->selectedItems();
    for (const auto *entry : selected) {
        const auto key = entry->data(Qt::UserRole).toString();
        if (entry->data(Qt::UserRole + 1).toBool())
            excluded.remove(key);
        else
            hidden.remove(key);
    }
    save();
    return true;
}

}
