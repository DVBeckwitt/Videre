#include "LyricsDialog.h"
#include "CompactLyrics.h"
#include "LibraryMedia.h"
#include "core/sources.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFileInfo>
#include <QFormLayout>
#include <QKeyEvent>
#include <QLabel>
#include <QMessageBox>
#include <QMouseEvent>
#include <QPlainTextEdit>
#include <QPointer>
#include <QPushButton>
#include <QRegularExpression>
#include <QScreen>
#include <QScrollArea>
#include <QSpinBox>
#include <QStyle>
#include <QTabWidget>
#include <QTextBlock>
#include <QTimer>
#include <QVBoxLayout>
#include <algorithm>

namespace videre::library {
namespace {

constexpr auto sizeKey = "music-lyrics-text-size";
constexpr auto alignmentKey = "music-lyrics-text-alignment";
constexpr auto multilineKey = "music-lyrics-multiline";
constexpr auto trimKey = "music-lyrics-trim";
constexpr int maxDelayMs = 10000;
constexpr int delayStepMs = 100;

QString timingKey(const QString &recording) {
    return "music-lyrics-timing-" + recording;
}

void fitDialog(QDialog *dialog, QSize preferred) {
    auto available = dialog->screen()->availableGeometry().size();
    available.rheight() -= dialog->style()->pixelMetric(QStyle::PM_TitleBarHeight);
    dialog->resize(preferred.boundedTo(available));
}

class TimedLyrics final : public QPlainTextEdit {
  public:
    explicit TimedLyrics(QWidget *parent) : QPlainTextEdit(parent) {
        setReadOnly(true);
        setObjectName("timedLyrics");
        setAccessibleName(tr("Timed lyrics. Activate a line to seek."));
        setToolTip(tr("Double-click a line or press Enter to seek while this song is playing."));
    }

    std::function<void(qint64)> seek;

    void display(QList<LyricLine> lyrics, const LyricAppearance &prefs) {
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
            auto shown = QStringView(line.text);
            const auto newline = shown.indexOf(u'\n');
            if (!prefs.multiline && newline >= 0)
                shown = shown.left(newline);
            int leading = 0;
            if (prefs.trim) {
                while (leading < shown.size() && shown.at(leading).isSpace())
                    ++leading;
                shown = shown.trimmed();
            }
            textStarts.append(int(text.size()) - leading);
            text += shown;
            if (prefs.multiline)
                for (const auto &translation : line.translations)
                    text += '\n' + (prefs.trim ? translation.trimmed() : translation);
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
            if (start >= positions.at(line) && start + current.length <= end) {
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
        fitDialog(this, QSize(620, 620));
        auto *frame = new QVBoxLayout(this);
        auto *scroll = new QScrollArea;
        scroll->setFrameShape(QFrame::NoFrame);
        scroll->setWidgetResizable(true);
        frame->addWidget(scroll);
        auto *content = new QWidget;
        auto *layout = new QVBoxLayout(content);
        layout->setSizeConstraint(QLayout::SetMinAndMaxSize);
        layout->setContentsMargins(0, 0, 0, 0);
        label->setTextFormat(Qt::PlainText);
        label->setWordWrap(true);
        layout->addWidget(label);
        auto *header = new QHBoxLayout;
        auto *search = new QPushButton(tr("Search LRCLIB…"), this);
        search->setObjectName("searchOnlineLyrics");
        header->addWidget(search);
        header->addStretch();
        auto *settings = new QPushButton(tr("Reading settings…"), this);
        settings->setObjectName("lyricsSettings");
        header->addWidget(settings);
        layout->addLayout(header);
        layout->addWidget(tabs, 1);
        plain->setObjectName("plainLyrics");
        plain->setReadOnly(true);
        plain->setAccessibleName(tr("Song lyrics"));
        editor->setObjectName("lyricsEditor");
        editor->setAccessibleName(tr("Lyrics editor"));
        editor->setPlaceholderText(tr("Type lyrics or paste timed LRC text here."));
        tabs->addTab(timed, tr("Follow"));
        tabs->addTab(plain, tr("Read"));
        tabs->addTab(editor, tr("Edit"));
        auto *tools = new QHBoxLayout;
        layout->addLayout(tools);
        auto *actions = new QHBoxLayout;
        layout->addLayout(actions);
        auto *save = new QPushButton(tr("Save to profile"), this);
        save->setObjectName("primary");
        auto *share = new QPushButton(tr("Share"), this);
        stamp->setObjectName("stampLyrics");
        reset->setObjectName("resetLyrics");
        tools->addWidget(stamp);
        tools->addWidget(reset);
        tools->addStretch();
        tools->addWidget(compactLyricsButton(this, app, localItem(track)));
        tools->addWidget(share);
        actions->addStretch();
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
        scroll->setWidget(content);
        const auto privacy = [this, settings, save, search] {
            const bool enabled = canWrite();
            settings->setEnabled(enabled);
            save->setEnabled(enabled);
            search->setEnabled(enabled);
            reset->setEnabled(enabled && !saved.isEmpty());
        };
        privacy();
        connect(settings, &QPushButton::clicked, this, [this] {
            if (this->current())
                lyricPreferences(this, this->app, id)->open();
        });
        connect(search, &QPushButton::clicked, this, [this] {
            if (!this->current()) {
                label->setText(tr("The song has changed. Reopen the lyrics."));
                return;
            }
            emit PlaybackSources::forApp(this->app).lyricsRequested(localItem(this->track));
        });
        connect(&app.store(), &Store::settingChanged, this, [this, privacy](const QString &changed) {
            if (changed == "incognito")
                privacy();
            if (!isVisible())
                return;
            const bool appearance = changed == sizeKey || changed == alignmentKey ||
                                    changed == multilineKey || changed == trimKey || changed == timingKey(id);
            if (appearance && !appearancePending) {
                appearancePending = true;
                QTimer::singleShot(0, this, [this] {
                    appearancePending = false;
                    if (isVisible() && this->current())
                        render(false);
                });
            }
            if (changed != key || !this->current())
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
            if (!playing(state) || !state.seekable || !this->current())
                return;
            at = qMax<qint64>(0, at + prefs.delay);
            if (state.durationMs > 0 && at > state.durationMs) {
                label->setText(tr("This line starts after the end of the song."));
                return;
            }
            emit this->app.seekRequested(at);
        };
        connect(stamp, &QPushButton::clicked, this, [this] {
            const auto &state = this->app.state();
            if (!playing(state) || !this->current())
                return;
            if (!stampLyricLine(editor, state.positionMs - prefs.delay))
                label->setText(tr("Choose a lyric line and check the file offset and song delay."));
        });
        connect(save, &QPushButton::clicked, this, [this] {
            if (!isVisible() || !canWrite())
                return;
            const auto text = checkedText();
            if (text.isEmpty() || !unchanged(saved))
                return;
            writeCopy(text == originalText ? QVariant() : QVariant(text));
        });
        connect(reset, &QPushButton::clicked, this, [this] {
            if (!isVisible() || !canWrite())
                return;
            const auto expected = saved;
            QPointer<Lyrics> guard(this);
            const auto confirm = QMessageBox::question(
                this, tr("Reset lyrics"), tr("Discard profile edits and reload the original lyrics?"),
                QMessageBox::Reset | QMessageBox::Cancel, QMessageBox::Cancel);
            if (guard && isVisible() && confirm == QMessageBox::Reset && canWrite() && this->current() &&
                unchanged(expected))
                writeCopy({});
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
    LyricAppearance prefs;
    bool appearancePending = false;

    bool playing(const PlayerState &state) const {
        if (state.status != PlaybackStatus::Playing && state.status != PlaybackStatus::Paused)
            return false;
        return state.item.id == id ||
               (state.item.id == app.source().item.id &&
                app.source().extra.value("localTrack").toObject().value("id").toString() == id);
    }

    bool canWrite() const { return !app.store().setting("incognito").toBool(); }

    void writeCopy(const QVariant &text) {
        QPointer<Lyrics> guard(this);
        app.store().setSetting(key, text);
        if (guard && isVisible() && current())
            load();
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
        editor->setPlainText(text);
        reset->setEnabled(canWrite() && !saved.isEmpty());
        label->setText(!saved.isEmpty()          ? tr("Saved in this profile")
                       : !source.error.isEmpty() ? source.error
                       : text.isEmpty()          ? tr("No file lyrics found. Add your own for this profile.")
                                                 : source.source);
        render(true);
    }

    void render(bool selectTab) {
        prefs = lyricAppearance(app.store(), id);
        prefs.applyTo(timed);
        prefs.applyTo(plain);
        const auto text = saved.isEmpty() ? originalText : saved;
        const auto lines = saved.isEmpty() ? source.lines : parseTimedLyrics(saved, "lrc");
        timed->display(lines, prefs);
        if (lines.isEmpty()) {
            plain->setPlainText(prefs.formatText(text));
        } else if (prefs.multiline) {
            plain->setPlainText(timed->toPlainText());
        } else {
            QStringList rows;
            for (const auto &line : lines) {
                rows.append(line.voice.isEmpty() ? line.text : line.voice + " · " + line.text);
                rows.append(line.translations);
            }
            plain->setPlainText(prefs.formatText(rows.join('\n')));
        }
        const bool readable = !plain->document()->isEmpty() && !text.trimmed().isEmpty();
        tabs->setTabVisible(0, !lines.isEmpty());
        tabs->setTabVisible(1, readable);
        if (selectTab)
            tabs->setCurrentIndex(!lines.isEmpty() ? 0 : readable ? 1 : 2);
        sync(app.state());
    }

    void sync(const PlayerState &state) {
        const bool active = playing(state);
        stamp->setEnabled(active && state.positionMs >= 0 && state.positionMs <= maxLyricTimeMs);
        stamp->setVisible(tabs->currentWidget() == editor);
        if (tabs->currentWidget() == timed)
            timed->follow(active ? state.positionMs - prefs.delay : -1);
    }
};

}

void LyricAppearance::applyTo(QPlainTextEdit *view) const {
    auto font = view->font();
    font.setPixelSize(textSize);
    view->setFont(font);
    view->setLineWrapMode(multiline ? QPlainTextEdit::WidgetWidth : QPlainTextEdit::NoWrap);
    auto options = view->document()->defaultTextOption();
    options.setAlignment(centered ? Qt::AlignHCenter : Qt::AlignLeading);
    view->document()->setDefaultTextOption(options);
}

QString LyricAppearance::formatText(const QString &text) const {
    if (!trim)
        return text;
    auto rows = text.split('\n');
    for (auto &row : rows)
        row = row.trimmed();
    return rows.join('\n');
}

bool stampLyricLine(QPlainTextEdit *editor, qint64 positionMs) {
    if (editor->document()->characterCount() - 1 > maxLyricLength)
        return false;
    const auto at = lyricStampPosition(editor->toPlainText(), positionMs);
    if (!at)
        return false;
    static const QRegularExpression time(R"(^\s*\[\d{1,5}:[0-5]\d(?:[.:]\d{1,3})?\])");
    static const QRegularExpression metadata(R"(^\s*\[[a-zA-Z]+\s*:)");
    auto cursor = editor->textCursor();
    cursor.movePosition(QTextCursor::StartOfBlock);
    const auto line = cursor.block().text();
    if (metadata.match(line).hasMatch())
        return false;
    const auto existing = time.match(line);
    if (existing.hasMatch())
        cursor.setPosition(cursor.position() + existing.capturedLength(), QTextCursor::KeepAnchor);
    cursor.insertText(lyricTimestamp(*at));
    cursor.movePosition(QTextCursor::NextBlock);
    editor->setTextCursor(cursor);
    editor->setFocus();
    return true;
}

LyricAppearance lyricAppearance(const Store &store, const QString &recording) {
    LyricAppearance value;
    const auto size = store.setting(sizeKey).toString();
    value.textSize = size == "large" ? 26 : size == "small" ? 16 : 20;
    value.centered = store.setting(alignmentKey).toString() == "center";
    value.multiline = store.setting(multilineKey, true).toBool();
    value.trim = store.setting(trimKey, false).toBool();
    const auto delay = store.setting(timingKey(recording)).toInt();
    value.delay = delay >= -maxDelayMs && delay <= maxDelayMs ? delay : 0;
    return value;
}

QDialog *lyricPreferences(QWidget *parent, App &app, const QString &recording) {
    auto *dialog = new QDialog(parent);
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    QObject::connect(&app, &QObject::destroyed, dialog, &QDialog::reject);
    QObject::connect(&app.store(), &Store::profileAboutToChange, dialog, &QDialog::reject);
    QObject::connect(&app.store(), &Store::settingChanged, dialog, [dialog](const QString &key) {
        if (key == "incognito")
            dialog->reject();
    });
    dialog->setObjectName("lyricsAppearance");
    dialog->setWindowTitle(QObject::tr("Reading preferences"));
    auto *frame = new QVBoxLayout(dialog);
    auto *scroll = new QScrollArea;
    scroll->setFrameShape(QFrame::NoFrame);
    scroll->setWidgetResizable(true);
    frame->addWidget(scroll, 1);
    auto *content = new QWidget;
    auto *layout = new QFormLayout(content);
    layout->setContentsMargins(0, 0, 0, 0);
    layout->setSizeConstraint(QLayout::SetMinAndMaxSize);
    const auto prefs = lyricAppearance(app.store(), recording);
    auto *size = new QComboBox;
    size->setObjectName("lyricsTextSize");
    size->addItem(QObject::tr("Small"), "small");
    size->addItem(QObject::tr("Medium"), "medium");
    size->addItem(QObject::tr("Large"), "large");
    size->setCurrentIndex(prefs.textSize == 16 ? 0 : prefs.textSize == 26 ? 2 : 1);
    layout->addRow(QObject::tr("Text size"), size);
    auto *center = new QCheckBox(QObject::tr("Center text"));
    center->setObjectName("centerLyrics");
    center->setChecked(prefs.centered);
    layout->addRow(center);
    auto *multiline = new QCheckBox(QObject::tr("Wrap lines and show translations"));
    multiline->setObjectName("lyricsMultiline");
    multiline->setToolTip(QObject::tr("Show continuation lines in timed lyrics and wrap long lines."));
    multiline->setChecked(prefs.multiline);
    layout->addRow(multiline);
    auto *trim = new QCheckBox(QObject::tr("Trim spaces at line edges"));
    trim->setChecked(prefs.trim);
    layout->addRow(trim);
    auto *row = new QHBoxLayout;
    auto *offset = new QSpinBox;
    offset->setRange(-maxDelayMs, maxDelayMs);
    offset->setSingleStep(delayStepMs);
    offset->setSuffix(QObject::tr(" ms"));
    offset->setObjectName("lyricsOffset");
    offset->setAccessibleName(QObject::tr("Lyrics delay for this song"));
    offset->setValue(prefs.delay);
    auto *reset = new QPushButton(QObject::tr("Reset"));
    reset->setAutoDefault(false);
    row->addWidget(offset);
    row->addWidget(reset);
    layout->addRow(QObject::tr("Song delay"), row);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Cancel | QDialogButtonBox::Save);
    scroll->setWidget(content);
    frame->addWidget(buttons);
    fitDialog(dialog, QSize(340, 300));
    QObject::connect(reset, &QPushButton::clicked, offset, [offset] { offset->setValue(0); });
    QObject::connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    QObject::connect(buttons, &QDialogButtonBox::accepted, dialog, [=, &app] {
        auto &store = app.store();
        if (!dialog->isVisible() || store.setting("incognito").toBool())
            return;
        const QList<QPair<QString, QVariant>> edits{
            {sizeKey, size->currentData()},
            {alignmentKey, center->isChecked() ? "center" : "start"},
            {multilineKey, multiline->isChecked()},
            {trimKey, trim->isChecked()},
            {timingKey(recording), offset->value() ? QVariant(offset->value()) : QVariant()}};
        QPointer<QDialog> active(dialog);
        for (const auto &[key, value] : edits) {
            store.setSetting(key, value);
            if (!active || !active->isVisible())
                return;
        }
        active->accept();
    });
    return dialog;
}

void showLyrics(QWidget *parent, App &app, const Track &track, LocalLyrics lyrics,
                std::function<bool()> current, EmbedLyrics embed) {
    auto *dialog = new Lyrics(parent, app, track, std::move(lyrics), std::move(current), std::move(embed));
    dialog->show();
}

}
