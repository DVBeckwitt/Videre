#include "RecoveryDialog.h"

#include "core/app.h"
#include "recovery.h"

#include <QApplication>
#include <QDialog>
#include <QHeaderView>
#include <QLabel>
#include <QLineEdit>
#include <QLocale>
#include <QPointer>
#include <QPushButton>
#include <QSignalBlocker>
#include <QTableWidget>
#include <QTimer>
#include <QVBoxLayout>
#include <algorithm>
#include <limits>

namespace videre::library {
namespace {

class RecoveryDialog final : public QDialog {
public:
    RecoveryDialog(App &application, QWidget *parent)
        : QDialog(parent), app(&application), profile(application.store().profileId()) {
        setObjectName("deletedPlaylistsDialog");
        setWindowTitle(tr("Deleted playlists"));
        setAttribute(Qt::WA_DeleteOnClose);
        resize(720, 420);
        auto *layout = new QVBoxLayout(this);
        layout->setContentsMargins(20, 20, 20, 20);
        layout->setSpacing(12);
        auto *heading = new QLabel(tr("Deleted playlists"));
        heading->setObjectName("title");
        layout->addWidget(heading);

        table = new QTableWidget(0, 4);
        table->setObjectName("deletedPlaylists");
        table->setAccessibleName(tr("Recently deleted playlists in this profile"));
        table->setHorizontalHeaderLabels({tr("Playlist"), tr("Tracks"), tr("Deleted"), tr("Expires")});
        table->setSelectionMode(QAbstractItemView::SingleSelection);
        table->setSelectionBehavior(QAbstractItemView::SelectRows);
        table->setEditTriggers(QAbstractItemView::NoEditTriggers);
        table->setShowGrid(false);
        table->setAlternatingRowColors(true);
        table->setWordWrap(false);
        table->verticalHeader()->hide();
        table->horizontalHeader()->setSectionResizeMode(0, QHeaderView::Stretch);
        for (int column : {1, 2, 3})
            table->horizontalHeader()->setSectionResizeMode(column, QHeaderView::ResizeToContents);
        layout->addWidget(table, 1);

        empty = new QLabel(tr("No deleted playlists to restore in this profile."));
        empty->setObjectName("playlistRecoveryEmpty");
        empty->setAlignment(Qt::AlignCenter);
        empty->setWordWrap(true);
        layout->addWidget(empty, 1);

        auto *form = new QHBoxLayout;
        caption = new QLabel(tr("Restore as"));
        name = new QLineEdit;
        name->setObjectName("restorePlaylistName");
        name->setAccessibleName(caption->text());
        caption->setBuddy(name);
        form->addWidget(caption);
        form->addWidget(name, 1);
        layout->addLayout(form);

        error = new QLabel;
        error->setObjectName("playlistRecoveryError");
        error->setTextFormat(Qt::PlainText);
        error->setWordWrap(true);
        error->setTextInteractionFlags(Qt::TextSelectableByMouse);
        error->hide();
        layout->addWidget(error);

        auto *buttons = new QHBoxLayout;
        buttons->addStretch();
        auto *close = new QPushButton(tr("Close"));
        close->setAutoDefault(false);
        restore = new QPushButton(tr("Restore"));
        restore->setObjectName("restorePlaylist");
        restore->setAutoDefault(false);
        buttons->addWidget(close);
        buttons->addWidget(restore);
        layout->addLayout(buttons);

        expiry.setSingleShot(true);
        expiry.setTimerType(Qt::PreciseTimer);
        connect(&expiry, &QTimer::timeout, this, [this] { purgeExpired(); });
        connect(&application, &QObject::destroyed, this, &QDialog::reject);
        connect(&application.store(), &Store::profileAboutToChange, this, &QDialog::reject);
        connect(&application.store(), &Store::collectionChanged, this, [this](const QString &collection) {
            if (collection == "deletedPlaylists" && !changingArchive && isVisible()) refresh();
        });
        connect(table, &QTableWidget::itemSelectionChanged, this, [this] { selectPlaylist(); });
        connect(name, &QLineEdit::textChanged, this, [this] {
            error->hide();
            restore->setEnabled(!selectedId.isEmpty() && !name->text().trimmed().isEmpty());
        });
        connect(close, &QPushButton::clicked, this, &QDialog::reject);
        connect(restore, &QPushButton::clicked, this, [this] { restoreSelected(); });
        refresh();
    }

    bool belongsTo(App &application) const {
        return app == &application && profile == application.store().profileId();
    }

private:
    QPointer<App> app;
    const QString profile;
    QTableWidget *table;
    QLabel *empty;
    QLabel *caption;
    QLineEdit *name;
    QLabel *error;
    QPushButton *restore;
    QString selectedId;
    QTimer expiry;
    bool changingArchive = false;

    void showError(const QString &message) {
        error->setText(message);
        error->setVisible(!message.isEmpty());
    }

    void selectPlaylist() {
        const auto selected = table->selectionModel()->selectedRows();
        const auto entry = selected.isEmpty() ? QModelIndex{} : selected.first();
        selectedId = entry.data(Qt::UserRole).toString();
        name->setText(entry.data().toString());
        name->setEnabled(entry.isValid());
        restore->setEnabled(entry.isValid() && !name->text().trimmed().isEmpty());
        error->hide();
    }

    void refresh() {
        expiry.stop();
        if (!app || !belongsTo(*app)) return;
        const auto now = QDateTime::currentDateTimeUtc();
        const auto entries = deletedPlaylists(app->store(), now);
        QSignalBlocker block(table);
        table->clearContents();
        table->setRowCount(int(entries.size()));
        QDateTime earliest;
        int current = -1;
        for (int row = 0; row < entries.size(); ++row) {
            const auto &entry = entries.at(row);
            auto *title = new QTableWidgetItem(entry.title);
            title->setData(Qt::UserRole, entry.id);
            table->setItem(row, 0, title);
            table->setItem(row, 1, new QTableWidgetItem(locale().toString(entry.count)));
            auto date = [&](const QDateTime &value) {
                return new QTableWidgetItem(locale().toString(value.toLocalTime(), QLocale::ShortFormat));
            };
            table->setItem(row, 2, date(entry.deletedAt));
            table->setItem(row, 3, date(entry.expiresAt));
            if (!earliest.isValid() || entry.expiresAt < earliest) earliest = entry.expiresAt;
            if (entry.id == selectedId) current = row;
        }
        const bool hasRows = !entries.isEmpty();
        table->setVisible(hasRows);
        caption->setVisible(hasRows);
        name->setVisible(hasRows);
        restore->setVisible(hasRows);
        empty->setVisible(!hasRows);
        if (current >= 0) {
            table->selectRow(current);
        } else {
            if (selectedId.isEmpty() && hasRows) table->selectRow(0);
            selectPlaylist();
        }
        if (earliest.isValid()) {
            const auto remaining = QDateTime::currentDateTimeUtc().msecsTo(earliest);
            expiry.start(int(std::clamp<qint64>(remaining, 0, std::numeric_limits<int>::max())));
        }
    }

    bool active() const {
        return app && belongsTo(*app) && isVisible() && !changingArchive;
    }

    void purgeExpired() {
        if (!active()) return;
        QPointer<RecoveryDialog> guard(this);
        QString message;
        changingArchive = true;
        const bool purged = purgePlaylists(app->store(), &message);
        if (!guard) return;
        changingArchive = false;
        if (!active()) return;
        refresh();
        if (!purged) showError(message);
    }

    void restoreSelected() {
        if (!active() || selectedId.isEmpty()) return;
        const auto id = selectedId;
        const auto title = name->text().trimmed();
        QPointer<RecoveryDialog> guard(this);
        QString message;
        changingArchive = true;
        const bool restored = restorePlaylist(app->store(), id, title, &message);
        if (!guard) return;
        changingArchive = false;
        if (!active()) return;
        if (restored) selectedId.clear();
        refresh();
        if (restored) {
            app->notice(tr("Playlist restored."));
        } else {
            showError(message.isEmpty() ? tr("This playlist is no longer available.") : message);
            name->setFocus();
            name->selectAll();
        }
    }
};

}

void showDeletedPlaylists(App &app, QWidget *parent) {
    const auto windows = QApplication::topLevelWidgets();
    for (auto *window : windows) {
        auto *dialog = dynamic_cast<RecoveryDialog *>(window);
        if (dialog && dialog->isVisible() && dialog->belongsTo(app)) {
            if (dialog->isMinimized()) dialog->showNormal();
            dialog->raise();
            dialog->activateWindow();
            return;
        }
    }
    auto *dialog = new RecoveryDialog(app, parent);
    dialog->show();
}

}
