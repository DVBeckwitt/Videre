#include "LyricsDialog.h"
#include "LibraryMedia.h"
#include "core/sources.h"

#include <QDialog>
#include <QFileInfo>
#include <QKeyEvent>
#include <QLabel>
#include <QMessageBox>
#include <QMouseEvent>
#include <QPlainTextEdit>
#include <QPointer>
#include <QPushButton>
#include <QTabWidget>
#include <QVBoxLayout>
#include <algorithm>

namespace videre::library {
namespace {

class TimedLyrics final : public QPlainTextEdit {
  public:
    explicit TimedLyrics(QWidget *parent) : QPlainTextEdit(parent) {
        setReadOnly(true);
        setObjectName("timedLyrics");
        setAccessibleName(tr("Timed lyrics. Activate a line to seek."));
        setToolTip(tr("Double-click a line or press Enter to seek while this song is playing."));
    }

    std::function<void(qint64)> seek;

    void display(QList<LyricLine> lyrics) {
        lines = std::move(lyrics);
        active = -1;
        activeWord = -1;
        positions.clear();
        textStarts.clear();
        setExtraSelections({});
        QString text;
        for (const auto &line : std::as_const(lines)) {
            if (!text.isEmpty())
                text += '\n';
            positions.append(int(text.size()));
            if (!line.voice.isEmpty())
                text += line.voice + " · ";
            textStarts.append(int(text.size()));
            text += line.text;
            for (const auto &translation : line.translations)
                text += '\n' + translation;
        }
        setPlainText(text);
    }

    void follow(qint64 position) {
        const auto after =
            std::upper_bound(lines.cbegin(), lines.cend(), position,
                             [](qint64 time, const LyricLine &line) { return time < line.startMs; });
        int line = int(after - lines.cbegin()) - 1;
        int word = -1;
        if (line >= 0) {
            const auto &current = lines.at(line);
            if (current.endMs >= 0 && current.endMs <= position) {
                line = -1;
            } else {
                const auto next =
                    std::upper_bound(current.words.cbegin(), current.words.cend(), position,
                                     [](qint64 time, const LyricWord &part) { return time < part.startMs; });
                word = int(next - current.words.cbegin()) - 1;
            }
        }
        if (line == active && word == activeWord)
            return;
        const bool changedLine = line != active;
        active = line;
        activeWord = word;
        if (line < 0) {
            setExtraSelections({});
            return;
        }
        auto range = [this](int start, int end) {
            QTextEdit::ExtraSelection selected;
            selected.cursor = QTextCursor(document());
            selected.cursor.setPosition(start);
            selected.cursor.setPosition(end, QTextCursor::KeepAnchor);
            return selected;
        };
        const int end =
            line + 1 < positions.size() ? positions.at(line + 1) - 1 : document()->characterCount() - 1;
        auto row = range(positions.at(line), end);
        row.format.setBackground(palette().highlight());
        row.format.setForeground(palette().highlightedText());
        QList<QTextEdit::ExtraSelection> highlights{row};
        if (word >= 0) {
            const auto &current = lines.at(line).words.at(word);
            const int start = textStarts.at(line) + current.offset;
            if (start >= textStarts.at(line) && start + current.length <= end) {
                auto part = range(start, start + current.length);
                part.format.setUnderlineStyle(QTextCharFormat::SingleUnderline);
                part.format.setFontWeight(QFont::Bold);
                highlights.append(part);
            }
        }
        setExtraSelections(highlights);
        if (changedLine && !textCursor().hasSelection()) {
            auto cursor = row.cursor;
            cursor.setPosition(positions.at(line));
            setTextCursor(cursor);
            centerCursor();
        }
    }

  protected:
    void mouseDoubleClickEvent(QMouseEvent *event) override {
        if (event->button() == Qt::LeftButton && activate(cursorForPosition(event->position().toPoint())))
            return;
        QPlainTextEdit::mouseDoubleClickEvent(event);
    }

    void keyPressEvent(QKeyEvent *event) override {
        if ((event->key() == Qt::Key_Return || event->key() == Qt::Key_Enter) && activate(textCursor()))
            return;
        QPlainTextEdit::keyPressEvent(event);
    }

  private:
    QList<LyricLine> lines;
    QList<int> positions;
    QList<int> textStarts;
    int active = -1;
    int activeWord = -1;

    bool activate(const QTextCursor &cursor) {
        const auto after = std::upper_bound(positions.cbegin(), positions.cend(), cursor.position());
        if (after == positions.cbegin() || !seek)
            return false;
        seek(lines.at(after - positions.cbegin() - 1).startMs);
        return true;
    }
};

class Lyrics final : public QDialog {
  public:
    Lyrics(QWidget *parent, App &app, const Track &track, LocalLyrics lyrics, std::function<bool()> current,
           EmbedLyrics embed)
        : QDialog(parent), app(app), track(track), source(std::move(lyrics)), current(std::move(current)),
          id(localId(track)), key("localLyrics:" + id), label(new QLabel(this)), tabs(new QTabWidget(this)),
          timed(new TimedLyrics(tabs)), plain(new QPlainTextEdit(tabs)), editor(new QPlainTextEdit(tabs)),
          stamp(new QPushButton(tr("Insert time"), this)), reset(new QPushButton(tr("Reset"), this)) {
        setAttribute(Qt::WA_DeleteOnClose);
        setObjectName("lyricsReader");
        setWindowTitle(tr("Lyrics · %1").arg(track.title));
        resize(620, 620);
        auto *layout = new QVBoxLayout(this);
        label->setTextFormat(Qt::PlainText);
        label->setWordWrap(true);
        auto *header = new QHBoxLayout;
        header->addWidget(label, 1);
        auto *search = new QPushButton(tr("Search LRCLIB…"), this);
        search->setObjectName("searchOnlineLyrics");
        header->addWidget(search);
        layout->addLayout(header);
        layout->addWidget(tabs);
        plain->setObjectName("plainLyrics");
        plain->setReadOnly(true);
        plain->setAccessibleName(tr("Song lyrics"));
        editor->setObjectName("lyricsEditor");
        editor->setAccessibleName(tr("Lyrics editor"));
        editor->setPlaceholderText(tr("Type lyrics or paste timed LRC text here."));
        tabs->addTab(timed, tr("Follow"));
        tabs->addTab(plain, tr("Read"));
        tabs->addTab(editor, tr("Edit"));
        auto *actions = new QHBoxLayout;
        layout->addLayout(actions);
        auto *save = new QPushButton(tr("Save to profile"), this);
        save->setObjectName("primary");
        auto *share = new QPushButton(tr("Share"), this);
        actions->addWidget(stamp);
        actions->addWidget(reset);
        actions->addStretch();
        actions->addWidget(share);
        if (!track.isCue() && QFileInfo(track.path).suffix().compare("mp3", Qt::CaseInsensitive) == 0) {
            auto *write = new QPushButton(tr("Write to MP3…"), this);
            write->setObjectName("embedLyrics");
            actions->addWidget(write);
            connect(write, &QPushButton::clicked, this, [this, embed = std::move(embed)] {
                const auto text = checkedText();
                if (text.isEmpty())
                    return;
                QPointer<Lyrics> guard(this);
                const auto confirm = QMessageBox::question(
                    this, tr("Write lyrics"),
                    tr("Replace the embedded lyrics in %1?").arg(QFileInfo(this->track.path).fileName()),
                    QMessageBox::Yes | QMessageBox::Cancel, QMessageBox::Cancel);
                if (guard && confirm == QMessageBox::Yes && this->current()) {
                    setEnabled(false);
                    embed(text, [guard](bool success) {
                        if (!guard)
                            return;
                        if (success) {
                            guard->accept();
                        } else {
                            guard->setEnabled(true);
                            guard->label->setText(tr("Could not confirm the save. Your edit is still here."));
                        }
                    });
                }
            });
        }
        actions->addWidget(save);
        connect(search, &QPushButton::clicked, this, [this] {
            if (!this->current()) {
                label->setText(tr("The song has changed. Reopen the lyrics."));
                return;
            }
            emit PlaybackSources::forApp(this->app).lyricsRequested(localItem(this->track));
        });
        connect(&app.store(), &Store::settingChanged, this, [this](const QString &changed) {
            if (changed != key || !isVisible() || !this->current())
                return;
            if (editor->toPlainText() == (saved.isEmpty() ? originalText : saved))
                load();
        });
        connect(&app.store(), &Store::profileAboutToChange, this, &QDialog::reject);
        connect(&app, &QObject::destroyed, this, &QDialog::reject);
        connect(&app, &App::stateChanged, this, &Lyrics::sync);
        connect(tabs, &QTabWidget::currentChanged, this, [this](int) { sync(this->app.state()); });
        timed->seek = [this](qint64 at) {
            const auto &state = this->app.state();
            if (playing(state) && state.seekable && this->current())
                emit this->app.seekRequested(at);
        };
        connect(stamp, &QPushButton::clicked, this, [this] {
            const auto &state = this->app.state();
            if (!playing(state) || !this->current())
                return;
            auto cursor = editor->textCursor();
            cursor.movePosition(QTextCursor::StartOfBlock);
            cursor.insertText(lyricTimestamp(state.positionMs));
            cursor.movePosition(QTextCursor::NextBlock);
            editor->setTextCursor(cursor);
            editor->setFocus();
        });
        connect(save, &QPushButton::clicked, this, [this] {
            const auto text = checkedText();
            if (text.isEmpty() || !unchanged(saved))
                return;
            if (text != originalText)
                this->app.store().setSetting(key, text);
            else
                this->app.store().setSetting(key, {});
            load();
        });
        connect(reset, &QPushButton::clicked, this, [this] {
            const auto expected = saved;
            QPointer<Lyrics> guard(this);
            const auto confirm = QMessageBox::question(
                this, tr("Reset lyrics"), tr("Discard profile edits and reload the original lyrics?"),
                QMessageBox::Reset | QMessageBox::Cancel, QMessageBox::Cancel);
            if (guard && confirm == QMessageBox::Reset && this->current() && unchanged(expected)) {
                this->app.store().setSetting(key, {});
                load();
            }
        });
        connect(share, &QPushButton::clicked, this, [this] {
            const auto text = checkedText();
            if (text.isEmpty())
                return;
            auto item = localItem(this->track);
            item.extra.insert("shareAsLyrics", true);
            item.extra.insert("shareText", text);
            emit this->app.shareRequested(item);
        });
        const auto format = QFileInfo(source.source).suffix().toLower();
        originalText = format == "srt" || format == "ttml" ? timedText(source.lines) : source.text;
        load();
    }

  private:
    App &app;
    Track track;
    LocalLyrics source;
    std::function<bool()> current;
    QString id;
    QString key;
    QString originalText;
    QString saved;
    QLabel *label;
    QTabWidget *tabs;
    TimedLyrics *timed;
    QPlainTextEdit *plain;
    QPlainTextEdit *editor;
    QPushButton *stamp;
    QPushButton *reset;

    bool playing(const PlayerState &state) const {
        return state.item.id == id ||
               (state.item.id == app.source().item.id &&
                app.source().extra.value("localTrack").toObject().value("id").toString() == id);
    }

    bool unchanged(const QString &expected) {
        if (app.store().setting(key).toString() == expected)
            return true;
        label->setText(tr("Lyrics were edited elsewhere. Copy your edits and reopen this song."));
        return false;
    }

    QString checkedText() {
        const auto text = editor->toPlainText();
        if (!current())
            label->setText(tr("The song has changed. Reopen the lyrics."));
        else if (text.size() > maxLyricLength || text.contains(QChar::Null) || text.trimmed().isEmpty())
            label->setText(tr("Enter between 1 and %1 characters.").arg(maxLyricLength));
        else
            return text;
        return {};
    }

    void load() {
        saved = app.store().setting(key).toString();
        const auto text = saved.isEmpty() ? originalText : saved;
        const auto lines = saved.isEmpty() ? source.lines : parseTimedLyrics(saved, "lrc");
        editor->setPlainText(text);
        reset->setEnabled(!saved.isEmpty());
        label->setText(!saved.isEmpty()          ? tr("Saved in this profile")
                       : !source.error.isEmpty() ? source.error
                       : text.isEmpty()          ? tr("No file lyrics found. Add your own for this profile.")
                                                 : source.source);
        timed->display(lines);
        plain->setPlainText(lines.isEmpty() ? text : timed->toPlainText());
        const bool readable = !plain->document()->isEmpty() && !text.trimmed().isEmpty();
        tabs->setTabVisible(0, !lines.isEmpty());
        tabs->setTabVisible(1, readable);
        tabs->setCurrentIndex(!lines.isEmpty() ? 0 : readable ? 1 : 2);
        sync(app.state());
    }

    void sync(const PlayerState &state) {
        const bool active = playing(state);
        stamp->setEnabled(active && state.positionMs >= 0 && state.positionMs <= maxLyricTimeMs);
        stamp->setVisible(tabs->currentWidget() == editor);
        if (tabs->currentWidget() == timed)
            timed->follow(active ? state.positionMs : -1);
    }
};

}

void showLyrics(QWidget *parent, App &app, const Track &track, LocalLyrics lyrics,
                std::function<bool()> current, EmbedLyrics embed) {
    auto *dialog = new Lyrics(parent, app, track, std::move(lyrics), std::move(current), std::move(embed));
    dialog->show();
}

}
