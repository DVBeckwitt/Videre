#include "reader.h"

#include "library/CompactLyrics.h"
#include "library/LyricsDialog.h"
#include <QDialog>
#include <QDialogButtonBox>
#include <QLabel>
#include <QPlainTextEdit>
#include <QPushButton>
#include <QScreen>
#include <QStyle>
#include <QVBoxLayout>

namespace videre::lyrics {
namespace {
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
        status = new QLabel;
        status->setWordWrap(true);
        status->setTextFormat(Qt::PlainText);
        layout->addWidget(status);
        edit = new QPlainTextEdit;
        edit->setAccessibleName(tr("Lyrics editor"));
        edit->setPlainText(text);
        layout->addWidget(edit, 1);
        stamp = new QPushButton(tr("Stamp current line"));
        stamp->setObjectName("stampLyrics");
        stamp->setAutoDefault(false);
        layout->addWidget(stamp, 0, Qt::AlignLeft);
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
                            : tr("Type or paste lyrics. Prefix a line with a time such as [00:12.500] to "
                                 "sync it. Only your profile copy changes."));
    }

    void playback(const PlayerState &state) {
        stamp->setEnabled(
            (state.status == PlaybackStatus::Playing || state.status == PlaybackStatus::Paused) &&
            state.item.key() == recording && library::lyricTimingAvailable(state.item));
    }

    void stampLine() {
        const auto &state = app.state();
        if (state.item.key() != recording || !library::lyricTimingAvailable(state.item) ||
            state.positionMs < 0 || state.positionMs > library::maxLyricTimeMs)
            return;
        if (!library::stampLyricLine(edit, state.positionMs - delay))
            status->setText(tr("Choose a lyric line and check the file offset and song delay."));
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

QDialog *editLyrics(QWidget *parent, App &app, const MediaItem &item, const QString &key,
                    const QString &previous, const QString &text, int delay) {
    return new Editor(parent, app, item, key, previous, text, delay);
}

}
