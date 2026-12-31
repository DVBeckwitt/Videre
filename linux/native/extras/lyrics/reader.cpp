#include "reader.h"

#include "library/LocalLyrics.h"
#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFormLayout>
#include <QLabel>
#include <QPlainTextEdit>
#include <QPushButton>
#include <QRegularExpression>
#include <QScreen>
#include <QSpinBox>
#include <QStyle>
#include <QTextBlock>
#include <QVBoxLayout>

namespace videre::lyrics {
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

void bindProfile(QDialog *dialog, App &app) {
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    QObject::connect(&app, &QObject::destroyed, dialog, &QDialog::reject);
    QObject::connect(&app.store(), &Store::profileAboutToChange, dialog, &QDialog::reject);
    QObject::connect(&app.store(), &Store::settingChanged, dialog, [dialog](const QString &key) {
        if (key == "incognito")
            dialog->reject();
    });
}

class Editor final : public QDialog {
public:
    Editor(QWidget *parent, App &app, const MediaItem &item, const QString &key, const QString &previous,
           const QString &text, int delay)
        : QDialog(parent), app(app), recording(item.key()), key(key), previous(previous), delay(delay) {
        bindProfile(this, app);
        setWindowTitle(tr("Edit lyrics · %1").arg(item.title));
        setObjectName("editSongLyrics");
        auto available = screen()->availableGeometry().size();
        available.rheight() -= style()->pixelMetric(QStyle::PM_TitleBarHeight);
        resize(QSize(520, 470).boundedTo(available));
        auto *layout = new QVBoxLayout(this);
        auto *hint = new QLabel(tr("Type or paste lyrics. For synced lines, put a time such as [00:12.500] "
                                   "before the text. Only your profile copy changes."));
        hint->setWordWrap(true);
        layout->addWidget(hint);
        edit = new QPlainTextEdit;
        edit->setAccessibleName(tr("Lyrics editor"));
        edit->setPlainText(text);
        layout->addWidget(edit, 1);
        stamp = new QPushButton(tr("Stamp current line"));
        stamp->setObjectName("stampLyrics");
        stamp->setAutoDefault(false);
        layout->addWidget(stamp, 0, Qt::AlignLeft);
        status = new QLabel;
        status->setWordWrap(true);
        status->setTextFormat(Qt::PlainText);
        layout->addWidget(status);
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Cancel);
        save = buttons->addButton(previous.isEmpty() ? tr("Save offline") : tr("Replace copy"),
                                  QDialogButtonBox::AcceptRole);
        save->setObjectName("saveEditedLyrics");
        layout->addWidget(buttons);
        connect(buttons, &QDialogButtonBox::rejected, this, &QDialog::reject);
        connect(buttons, &QDialogButtonBox::accepted, this, &Editor::commit);
        connect(edit, &QPlainTextEdit::textChanged, this, &Editor::validate);
        connect(&app, &App::stateChanged, this, &Editor::playback);
        connect(stamp, &QPushButton::clicked, this, &Editor::stampLine);
        playback(app.state());
        validate();
        edit->setFocus();
    }

private:
    App &app;
    QString recording;
    QString key;
    QString previous;
    int delay;
    QPlainTextEdit *edit;
    QLabel *status;
    QPushButton *save;
    QPushButton *stamp;

    void validate() {
        const auto count = edit->document()->characterCount() - 1;
        save->setEnabled(count > 0 && count <= library::maxLyricLength);
        status->setText(count > library::maxLyricLength
                            ? tr("Keep lyrics within %1 characters.").arg(library::maxLyricLength)
                            : QString());
    }

    void playback(const PlayerState &state) {
        stamp->setEnabled(
            (state.status == PlaybackStatus::Playing || state.status == PlaybackStatus::Paused) &&
            state.item.key() == recording);
    }

    void stampLine() {
        const auto &state = app.state();
        if (state.item.key() != recording || state.positionMs < 0 ||
            state.positionMs > library::maxLyricTimeMs)
            return;
        const auto at = qMax<qint64>(0, state.positionMs - delay);
        static const QRegularExpression time(R"(^\[\d{1,5}:[0-5]\d(?:[.:]\d{1,3})?\])");
        auto cursor = edit->textCursor();
        cursor.movePosition(QTextCursor::StartOfBlock);
        const auto existing = time.match(cursor.block().text());
        if (existing.hasMatch())
            cursor.setPosition(cursor.position() + existing.capturedLength(), QTextCursor::KeepAnchor);
        cursor.insertText(library::lyricTimestamp(at));
        cursor.movePosition(QTextCursor::NextBlock);
        edit->setTextCursor(cursor);
        edit->setFocus();
    }

    void commit() {
        auto &store = app.store();
        if (!isVisible() || store.setting("incognito").toBool())
            return;
        const auto text = edit->toPlainText();
        if (text.trimmed().isEmpty() || text.contains(QChar::Null) || text.size() > library::maxLyricLength) {
            status->setText(tr("Enter valid lyrics before saving."));
            return;
        }
        if (store.setting(key).toString() != previous) {
            status->setText(tr("This copy changed elsewhere. Copy your draft and reopen the song."));
            return;
        }
        store.setSetting(key, text);
        accept();
    }
};
}

Appearance appearance(const Store &store, const QString &recording) {
    Appearance value;
    const auto size = store.setting(sizeKey).toString();
    value.textSize = size == "large" ? 26 : size == "small" ? 16 : 20;
    value.centered = store.setting(alignmentKey).toString() == "center";
    value.multiline = store.setting(multilineKey, true).toBool();
    value.trim = store.setting(trimKey, false).toBool();
    const auto delay = store.setting(timingKey(recording)).toInt();
    value.delay = delay >= -maxDelayMs && delay <= maxDelayMs ? delay : 0;
    return value;
}

QDialog *readerSettings(QWidget *parent, App &app, const QString &recording) {
    auto *dialog = new QDialog(parent);
    bindProfile(dialog, app);
    dialog->setObjectName("lyricsAppearance");
    dialog->setWindowTitle(QObject::tr("Reading preferences"));
    auto *layout = new QFormLayout(dialog);
    const auto prefs = appearance(app.store(), recording);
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
    auto *multiline = new QCheckBox(QObject::tr("Wrap long lines"));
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
    row->addWidget(offset);
    row->addWidget(reset);
    layout->addRow(QObject::tr("Song delay"), row);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Cancel | QDialogButtonBox::Save);
    layout->addRow(buttons);
    QObject::connect(reset, &QPushButton::clicked, offset, [offset] { offset->setValue(0); });
    QObject::connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    QObject::connect(buttons, &QDialogButtonBox::accepted, dialog, [=, &app] {
        auto &store = app.store();
        if (!dialog->isVisible() || store.setting("incognito").toBool())
            return;
        store.setSetting(sizeKey, size->currentData());
        store.setSetting(alignmentKey, center->isChecked() ? "center" : "start");
        store.setSetting(multilineKey, multiline->isChecked());
        store.setSetting(trimKey, trim->isChecked());
        store.setSetting(timingKey(recording), offset->value() ? QVariant(offset->value()) : QVariant());
        dialog->accept();
    });
    return dialog;
}

QDialog *editLyrics(QWidget *parent, App &app, const MediaItem &item, const QString &key,
                    const QString &previous, const QString &text, int delay) {
    return new Editor(parent, app, item, key, previous, text, delay);
}

}
