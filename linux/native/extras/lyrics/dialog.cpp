#include "dialog.h"

#include "core/modules.h"
#include "core/sources.h"
#include "library/CompactLyrics.h"
#include "library/LyricsDialog.h"
#include "lrclib.h"
#include "reader.h"
#include "transcript.h"
#include <QApplication>
#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QFormLayout>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QMessageBox>
#include <QPlainTextEdit>
#include <QPointer>
#include <QPushButton>
#include <QScreen>
#include <QScrollArea>
#include <QSignalBlocker>
#include <QStackedWidget>
#include <QStyle>
#include <algorithm>

namespace videre::lyrics {
namespace {

class LyricsDialog final : public QDialog {
public:
    LyricsDialog(App &app, const MediaItem &item, QNetworkAccessManager *manager)
        : QDialog(QApplication::activeWindow()), app(app), item(item), key(library::lyricStorageKey(item)),
          lookup(app.store(), manager ? *manager : *new QNetworkAccessManager(this), this) {
        setWindowTitle(tr("Lyrics · %1").arg(item.title));
        setObjectName("onlineLyrics");
        setAttribute(Qt::WA_DeleteOnClose);
        auto available = screen()->availableGeometry().size();
        available.rheight() -= style()->pixelMetric(QStyle::PM_TitleBarHeight);
        resize(QSize(600, 650).boundedTo(available));
        auto *frame = new QVBoxLayout(this);
        auto *scroll = new QScrollArea;
        scroll->setFrameShape(QFrame::NoFrame);
        scroll->setWidgetResizable(true);
        frame->addWidget(scroll, 1);
        auto *body = new QWidget;
        auto *layout = new QVBoxLayout(body);
        layout->setContentsMargins(0, 0, 0, 0);
        layout->setSizeConstraint(QLayout::SetMinAndMaxSize);
        auto *heading = new QLabel(item.title.isEmpty() ? tr("Lyrics") : item.title);
        heading->setTextFormat(Qt::PlainText);
        heading->setObjectName("title");
        heading->setWordWrap(true);
        layout->addWidget(heading);
        auto *controlsRow = new QHBoxLayout;
        auto *toggle = new QPushButton(tr("Find lyrics…"));
        toggle->setObjectName("findLyrics");
        toggle->setCheckable(true);
        controlsRow->addWidget(toggle);
        edit = new QPushButton(tr("Edit lyrics…"));
        edit->setObjectName("editLyrics");
        edit->setVisible(!item.extra["libraryPath"].toBool());
        controlsRow->addWidget(edit);
        controlsRow->addStretch();
        reader = new QPushButton(tr("Reading settings…"));
        reader->setObjectName("lyricsSettings");
        controlsRow->addWidget(reader);
        layout->addLayout(controlsRow);
        auto *searchPanel = new QWidget;
        auto *searchLayout = new QVBoxLayout(searchPanel);
        searchLayout->setContentsMargins(0, 0, 0, 0);
        layout->addWidget(searchPanel);
        connect(toggle, &QPushButton::toggled, searchPanel, [toggle, searchPanel](bool checked) {
            searchPanel->setVisible(checked);
            toggle->setText(checked ? tr("Hide search") : tr("Find lyrics…"));
        });
        auto *fields = new QFormLayout;
        title = field("lyricsTitle");
        artist = field("lyricsArtist");
        album = field("lyricsAlbum");
        const auto listed = item.extra["isListed"];
        if (item.kind == Kind::Song && item.isPublic && item.url.isEmpty() &&
            (listed.isUndefined() || listed.toBool()) && !item.extra["authenticated"].toBool()) {
            title->setText(item.title);
            artist->setText(item.author);
            album->setText(item.album);
        }
        fields->addRow(tr("Title"), title);
        fields->addRow(tr("Artist (optional)"), artist);
        fields->addRow(tr("Album (optional)"), album);
        searchLayout->addLayout(fields);
        consent = new QCheckBox(tr("Allow LRCLIB search in this window"));
        consent->setObjectName("lyricsConsent");
        searchLayout->addWidget(consent);
        auto *explain =
            new QLabel(tr("Search sends only the fields above to lrclib.net. Review them before you search. "
                          "Saving keeps a copy in this profile and leaves the audio file unchanged."));
        explain->setWordWrap(true);
        searchLayout->addWidget(explain);
        auto *row = new QHBoxLayout;
        search = new QPushButton(tr("Search LRCLIB"));
        search->setObjectName("lyricsSearch");
        choices = new QComboBox;
        choices->setAccessibleName(tr("Matching recordings"));
        choices->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        row->addWidget(search);
        row->addWidget(choices, 1);
        searchLayout->addLayout(row);
        status = new QLabel;
        status->setObjectName("lyricsStatus");
        status->setTextFormat(Qt::PlainText);
        status->setWordWrap(true);
        auto *tools = new QHBoxLayout;
        tools->addWidget(status, 1);
        follow = new QPushButton(tr("Follow"));
        follow->setVisible(false);
        tools->addWidget(follow);
        tools->addWidget(library::compactLyricsButton(this, app, item));
        share = new QPushButton(tr("Share selection…"));
        share->setObjectName("shareLyrics");
        share->setEnabled(false);
        tools->addWidget(share);
        layout->addLayout(tools);
        editedNotice = new QLabel(tr("Sync, seeking and timestamps are off for this edited download."));
        editedNotice->setObjectName("editedLyricsNotice");
        editedNotice->setWordWrap(true);
        editedNotice->hide();
        layout->addWidget(editedNotice);
        panels = new QStackedWidget;
        plain = new QPlainTextEdit;
        plain->setReadOnly(true);
        plain->setAccessibleName(tr("Lyrics"));
        plain->setObjectName("plainLyrics");
        plain->setPlaceholderText(
            item.extra["libraryPath"].toBool()
                ? tr("Choose a matching recording to preview its lyrics.")
                : tr("Choose Edit lyrics to add your own text or find a recording above."));
        timed = new QListWidget;
        timed->setObjectName("timedLyrics");
        timed->setSelectionMode(QAbstractItemView::ExtendedSelection);
        timed->setAccessibleName(tr("Timed lyrics. Activate a line to seek."));
        timed->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        timed->setWordWrap(true);
        panels->addWidget(plain);
        panels->addWidget(timed);
        layout->addWidget(panels, 1);
        scroll->setWidget(body);
        auto *actions = new QHBoxLayout;
        remove = new QPushButton(tr("Remove copy…"));
        remove->setObjectName("removeLyrics");
        save = new QPushButton(tr("Save offline"));
        save->setObjectName("saveLyrics");
        auto *close = new QPushButton(tr("Close"));
        actions->addWidget(remove);
        actions->addStretch();
        actions->addWidget(save);
        actions->addWidget(close);
        frame->addLayout(actions);
        for (auto *button : {search, save, remove, close, share, follow, reader, edit, toggle})
            button->setAutoDefault(false);
        connect(close, &QPushButton::clicked, this, &QDialog::reject);
        connect(this, &QDialog::finished, &lookup, &Lookup::cancel);
        connect(&app.store(), &Store::profileAboutToChange, this, &QDialog::reject);
        connect(&app, &QObject::destroyed, this, &QDialog::reject);
        connect(&app, &App::stateChanged, this, &LyricsDialog::sync);
        recording = item.extra["libraryPath"].toBool() ? item.id : key;
        prefs = library::lyricAppearance(app.store(), recording);
        connect(edit, &QPushButton::clicked, this, [this] {
            auto *dialog = editLyrics(this, this->app, this->item, key, saved, selected, prefs.delay);
            connect(dialog, &QDialog::accepted, this, &LyricsDialog::offline);
            dialog->open();
        });
        connect(reader, &QPushButton::clicked, this, [this] {
            auto *dialog = library::lyricPreferences(this, this->app, recording);
            connect(dialog, &QDialog::accepted, this, [this] {
                prefs = library::lyricAppearance(this->app.store(), recording);
                display(choices->currentIndex());
            });
            dialog->open();
        });
        connect(plain, &QPlainTextEdit::selectionChanged, this, &LyricsDialog::selectionChanged);
        connect(timed, &QListWidget::itemSelectionChanged, this, &LyricsDialog::selectionChanged);
        connect(share, &QPushButton::clicked, this, &LyricsDialog::shareSelection);
        connect(follow, &QPushButton::clicked, this, [this] {
            timed->clearSelection();
            sync(this->app.state());
        });
        connect(timed, &QListWidget::itemActivated, this, [this](QListWidgetItem *line) {
            const auto &state = this->app.state();
            if (state.seekable && current(state) && library::lyricTimingAvailable(state.item)) {
                const auto at = qMax<qint64>(0, lines.at(timed->row(line)).startMs + prefs.delay);
                if (state.durationMs > 0 && at > state.durationMs) {
                    status->setText(tr("This line starts after the end of the song."));
                    return;
                }
                timed->clearSelection();
                emit this->app.seekRequested(at);
            }
        });
        connect(consent, &QCheckBox::toggled, this, [this](bool checked) {
            lookup.consent(checked);
            if (!checked)
                offline();
            controls();
        });
        connect(&lookup, &Lookup::revoked, this, [this] {
            consent->setChecked(false);
            offline();
        });
        connect(title, &QLineEdit::textChanged, this, &LyricsDialog::controls);
        connect(search, &QPushButton::clicked, this, &LyricsDialog::request);
        connect(&lookup, &Lookup::completed, this, &LyricsDialog::received);
        connect(choices, &QComboBox::currentIndexChanged, this, &LyricsDialog::display);
        connect(save, &QPushButton::clicked, this, [this] { persist(selected); });
        connect(remove, &QPushButton::clicked, this, [this] { persist({}); });
        offline();
        searchPanel->hide();
        toggle->setChecked(saved.isEmpty());
    }

private:
    App &app;
    MediaItem item;
    QString key;
    Lookup lookup;
    QString recording;
    library::LyricAppearance prefs;
    QPushButton *reader;
    QPushButton *edit;
    QLineEdit *title;
    QLineEdit *artist;
    QLineEdit *album;
    QCheckBox *consent;
    QPushButton *search;
    QComboBox *choices;
    QLabel *status;
    QLabel *editedNotice;
    QStackedWidget *panels;
    QPlainTextEdit *plain;
    QListWidget *timed;
    int active = -1;
    QPushButton *follow;
    QPushButton *share;
    QPushButton *remove;
    QPushButton *save;
    QString saved;
    QString selected;
    QList<Match> matches;
    QList<library::LyricLine> lines;

    QLineEdit *field(const QString &name) {
        auto *input = new QLineEdit;
        input->setObjectName(name);
        input->setMaxLength(256);
        return input;
    }

    bool current(const PlayerState &state) const {
        if (state.item.kind == item.kind && state.item.id == item.id &&
            (!item.id.isEmpty() || state.item.url == item.url))
            return true;
        return item.kind == Kind::LocalAudio && !item.id.isEmpty() && app.source().item.id == state.item.id &&
               app.source().extra["localTrack"].toObject()["id"].toString() == item.id;
    }

    void sync(const PlayerState &state) {
        if (lines.isEmpty())
            return;
        const auto playing = current(state);
        const bool edited = !library::lyricTimingAvailable(playing ? state.item : item);
        const bool noticeVisible = !editedNotice->isHidden();
        if (edited != noticeVisible) {
            editedNotice->setVisible(edited);
            timed->setAccessibleName(edited ? tr("Original lyric lines. Sync unavailable.")
                                            : tr("Timed lyrics. Activate a line to seek."));
            selectionChanged();
        }
        int index = -1;
        if (playing && !edited) {
            const auto next = std::upper_bound(lines.cbegin(), lines.cend(), state.positionMs - prefs.delay,
                                               [](qint64 ms, const auto &line) { return ms < line.startMs; });
            index = int(next - lines.cbegin()) - 1;
        }
        if (index != active) {
            if (active >= 0)
                timed->item(active)->setFont(timed->font());
            active = index;
            if (active >= 0) {
                auto font = timed->font();
                font.setBold(true);
                timed->item(active)->setFont(font);
            }
        }
        if (!timed->selectionModel()->hasSelection() && index != timed->currentRow()) {
            timed->setCurrentRow(index, QItemSelectionModel::NoUpdate);
            if (index >= 0)
                timed->scrollToItem(timed->item(index), QAbstractItemView::PositionAtCenter);
        }
    }

    void selectionChanged() {
        const bool selectedLines = timed->selectionModel()->hasSelection();
        follow->setVisible(selectedLines && editedNotice->isHidden());
        share->setEnabled(selectedLines || plain->textCursor().hasSelection());
    }

    void shareSelection() {
        QStringList excerpt;
        if (lines.isEmpty()) {
            excerpt.append(plain->textCursor().selectedText().replace(QChar::ParagraphSeparator, '\n'));
        } else {
            for (int index = 0; index < timed->count(); ++index)
                if (timed->item(index)->isSelected())
                    excerpt.append(lines[index].text);
        }
        const auto text = excerpt.join('\n').trimmed();
        if (text.isEmpty())
            return;
        MediaItem selection;
        selection.kind = item.kind;
        const auto recording = choices->currentIndex();
        selection.title = recording < 0 ? item.title : matches[recording].recording.title;
        selection.author = recording < 0 ? item.author : matches[recording].recording.artist + " · LRCLIB";
        selection.extra = {{"shareText", text}, {"shareAsLyrics", true}};
        emit app.shareRequested(selection);
    }

    void controls() {
        const bool writable = !key.isEmpty() && !app.store().setting("incognito").toBool() && !lookup.busy();
        consent->setEnabled(lookup.available());
        for (auto *input : {title, artist, album})
            input->setEnabled(!lookup.busy() && consent->isEnabled());
        search->setEnabled(lookup.busy() || (consent->isChecked() && !title->text().trimmed().isEmpty()));
        search->setText(lookup.busy() ? tr("Cancel") : tr("Search LRCLIB"));
        choices->setEnabled(!lookup.busy() && !matches.isEmpty());
        save->setEnabled(writable && !selected.isEmpty() && selected != saved);
        remove->setEnabled(writable && !saved.isEmpty());
        edit->setEnabled(writable);
        reader->setEnabled(writable);
    }

    void offline() {
        saved = key.isEmpty() ? QString() : app.store().setting(key).toString();
        matches.clear();
        {
            const QSignalBlocker blocker(choices);
            choices->clear();
        }
        display(-1);
        if (!lookup.available())
            status->setText(app.store().setting("incognito").toBool()
                                ? tr("Online search is off in incognito mode.")
                                : tr("Check this profile’s proxy before searching."));
    }

    void display(int index) {
        if (index < 0) {
            selected = saved;
            status->setText(saved.isEmpty() ? tr("No offline copy in this profile.")
                                            : tr("Saved in this profile."));
        } else {
            const auto &match = matches.at(index);
            selected = match.text;
            status->setText(match.instrumental ? tr("This recording is instrumental.")
                            : match.synced     ? tr("Synced lyrics from LRCLIB.")
                                               : tr("Plain lyrics from LRCLIB."));
        }
        lines = index < 0 || matches.at(index).synced ? library::parseTimedLyrics(selected, "lrc")
                                                      : QList<library::LyricLine>{};
        active = -1;
        if (lines.isEmpty()) {
            editedNotice->hide();
            timed->setAccessibleName(tr("Timed lyrics. Activate a line to seek."));
        }
        timed->clear();
        plain->clear();
        selectionChanged();
        const auto alignment = prefs.centered ? Qt::AlignHCenter : Qt::AlignLeading;
        auto font = this->font();
        font.setPixelSize(prefs.textSize);
        prefs.applyTo(plain);
        timed->setFont(font);
        timed->setWordWrap(prefs.multiline);
        if (lines.isEmpty()) {
            plain->setPlainText(prefs.formatText(selected));
            panels->setCurrentWidget(plain);
        } else {
            for (const auto &line : std::as_const(lines)) {
                auto *row = new QListWidgetItem(prefs.trim ? line.text.trimmed() : line.text, timed);
                row->setTextAlignment(alignment | Qt::AlignVCenter);
            }
            panels->setCurrentWidget(timed);
            sync(app.state());
        }
        controls();
    }

    void request() {
        if (lookup.busy()) {
            lookup.cancel();
            offline();
            return;
        }
        qint64 duration = item.durationMs;
        if (duration <= 0 && current(app.state()))
            duration = app.state().durationMs;
        if (!library::lyricTimingAvailable(current(app.state()) ? app.state().item : item))
            duration = 0;
        status->setText(tr("Searching LRCLIB…"));
        lookup.search({title->text(), artist->text(), album->text(), duration});
        controls();
    }

    void received(const QList<Match> &result, const QString &error) {
        offline();
        if (result.isEmpty()) {
            status->setText(error.isEmpty() ? tr("No matches. Check the title or remove an optional field.")
                                            : error);
            return;
        }
        matches = result;
        for (const auto &match : std::as_const(matches)) {
            const auto &track = match.recording;
            QStringList names{track.title, track.artist, track.album};
            names.removeAll(QString());
            choices->addItem(names.join(" · ") + " · " +
                             QString("%1:%2")
                                 .arg(track.durationMs / 60000)
                                 .arg(track.durationMs / 1000 % 60, 2, 10, QChar('0')));
        }
    }

    void persist(QString text) {
        const auto &store = app.store();
        if (!saved.isEmpty()) {
            QPointer<LyricsDialog> guard(this);
            const auto question = text.isEmpty()
                                      ? tr("Remove the offline lyrics from this profile?")
                                      : tr("Replace the saved lyrics in this profile, including any edits?");
            const auto choice =
                QMessageBox::question(this, tr("Offline lyrics"), question,
                                      QMessageBox::Yes | QMessageBox::Cancel, QMessageBox::Cancel);
            if (!guard || choice != QMessageBox::Yes)
                return;
        }
        if (!isVisible() || key.isEmpty() || store.setting("incognito").toBool())
            return;
        if (store.setting(key).toString() != saved) {
            status->setText(tr("Lyrics changed in another window. Reopen this song before saving."));
            return;
        }
        app.store().setSetting(key, text.isEmpty() ? QVariant{} : QVariant(text));
        offline();
    }
};

}

QDialog *openLyrics(App &app, const MediaItem &item, QNetworkAccessManager *manager) {
    auto *dialog = new LyricsDialog(app, item, manager);
    dialog->show();
    return dialog;
}

}

namespace videre {

void installLyrics(App &app) {
    library::installLyricDisplays(app);
    auto &sources = PlaybackSources::forApp(app);
    QObject::connect(&sources, &PlaybackSources::lyricsRequested, &app,
                     [&app, window = QPointer<QDialog>()](const MediaItem &item) mutable {
                         if (item.kind != Kind::Song && item.kind != Kind::LocalAudio)
                             return;
                         if (window)
                             window->close();
                         window = lyrics::openLyrics(app, item);
                     });
    QObject::connect(&sources, &PlaybackSources::transcriptExportRequested, &app,
                     [&app](const MediaItem &item, const QJsonArray &lines, const QString &language) {
                         lyrics::exportTranscript(app, item, lines, language);
                     });
}

}
