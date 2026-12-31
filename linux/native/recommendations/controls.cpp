// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#include "controls.h"
#include "choices.h"
#include "core/app.h"

#include <QCheckBox>
#include <QComboBox>
#include <QCoreApplication>
#include <QDialog>
#include <QDialogButtonBox>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QMainWindow>
#include <QMessageBox>
#include <QPlainTextEdit>
#include <QPointer>
#include <QPushButton>
#include <QScreen>
#include <QScrollArea>
#include <QTabWidget>
#include <QVBoxLayout>

namespace videre {
namespace {

QLabel *plain(const QString &text) {
    auto *label = new QLabel(text);
    label->setTextFormat(Qt::PlainText);
    label->setWordWrap(true);
    return label;
}

QWidget *scrolled(QWidget *page) {
    auto *area = new QScrollArea;
    area->setFrameShape(QFrame::NoFrame);
    area->setWidgetResizable(true);
    area->setWidget(page);
    return area;
}

class RecommendationDialog final : public QDialog {
    Q_DECLARE_TR_FUNCTIONS(RecommendationDialog)
public:
    RecommendationDialog(Store &database, QWidget *parent)
        : QDialog(parent), store(database), profile(database.profileId()) {
        setWindowTitle(tr("Local recommendations"));
        setObjectName("recommendationSettings");
        setAttribute(Qt::WA_DeleteOnClose);
        auto *layout = new QVBoxLayout(this);
        status = plain({});
        layout->addWidget(status);
        tabs = new QTabWidget;
        tabs->setObjectName("preferenceTabs");
        tabs->addTab(scrolled(learning(false)), tr("Watch"));
        tabs->addTab(scrolled(learning(true)), tr("Music"));
        tabs->addTab(scrolled(starterArtists()), tr("Starter artists"));
        tabs->addTab(scrolled(exclusions()), tr("Exclusions"));
        layout->addWidget(tabs, 1);
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close);
        connect(buttons, &QDialogButtonBox::rejected, this, &QDialog::reject);
        layout->addWidget(buttons);
        connect(&store, &Store::settingChanged, this, [this](const QString &key) {
            if (key == "recommendations" || key == "rememberHistory")
                updateStatus();
        });
        updateStatus();
        resize(QSize(620, 530).boundedTo(screen()->availableGeometry().size() * 0.9));
    }

    void showStarters() { tabs->setCurrentIndex(2); }

private:
    bool current() const {
        return store.profileId() == profile && !store.setting("incognito", false).toBool();
    }

    void updateStatus() {
        if (!store.setting("recommendations", true).toBool() || !store.setting("rememberHistory", true).toBool())
            status->setText(tr("Personalization is off. Enable recommendations and history in Settings to use these preferences."));
        else
            status->setText(tr("Learning and ranking stay on this device. New suggestions come through your Invidious instance."));
    }

    QWidget *learning(bool music) {
        auto *page = new QWidget;
        auto *layout = new QVBoxLayout(page);
        const auto key = preferences::enabledKey(music);
        auto *enabled = new QCheckBox(tr("Learn from my activity"));
        enabled->setObjectName(key);
        enabled->setChecked(preferences::enabled(store, music));
        layout->addWidget(enabled);
        layout->addWidget(plain(music
            ? tr("Use listens, saves, playlist adds and early skips. Repeated searches count when search history is on.")
            : tr("Use watched videos and favorites to find more videos you may like.")));
        connect(enabled, &QCheckBox::clicked, this, [this, key](bool on) {
            if (current())
                store.setSetting(key, on);
        });
        auto *heading = plain(tr("Keywords from subscriptions"));
        layout->addWidget(heading);
        auto *keywords = new QPlainTextEdit;
        const auto imported = preferences::importedKey(music);
        keywords->setObjectName(imported);
        keywords->setPlaceholderText(tr("Enter one keyword or phrase per line."));
        keywords->setPlainText(store.setting(imported).toStringList().join('\n'));
        heading->setBuddy(keywords);
        layout->addWidget(keywords, 1);
        layout->addWidget(plain(tr("Review up to %1 keywords before saving. Videre may use these keywords to search your selected instance.")
                                    .arg(preferences::keywordCount)));
        auto *actions = new QHBoxLayout;
        auto *suggest = new QPushButton(tr("Use my subscriptions"));
        suggest->setObjectName(music ? "suggestMusic" : "suggestWatch");
        auto *save = new QPushButton(tr("Save keywords"));
        save->setObjectName(music ? "saveMusic" : "saveWatch");
        actions->addWidget(suggest);
        actions->addWidget(save);
        layout->addLayout(actions);
        auto *notice = plain({});
        notice->setObjectName(music ? "musicNotice" : "watchNotice");
        layout->addWidget(notice);
        connect(keywords, &QPlainTextEdit::textChanged, notice, &QLabel::clear);
        connect(suggest, &QPushButton::clicked, this, [this, music, keywords, notice] {
            if (!current())
                return;
            const auto choices = preferences::subscriptionSuggestions(store, music);
            if (choices.isEmpty()) {
                notice->setText(tr("No topics found in your subscriptions. You can still add your own keywords."));
                return;
            }
            auto lines = keywords->toPlainText().split('\n', Qt::SkipEmptyParts);
            const auto previous = lines.size();
            for (const auto &term : choices) {
                if (lines.size() >= preferences::keywordCount)
                    break;
                if (!lines.contains(term, Qt::CaseInsensitive))
                    lines.append(term);
            }
            if (lines.size() > previous) {
                keywords->setPlainText(lines.join('\n'));
                notice->setText(tr("Review the suggestions and save the keywords you want."));
            } else if (lines.size() >= preferences::keywordCount) {
                notice->setText(tr("Remove a keyword to make room for more suggestions."));
            } else {
                notice->setText(tr("These suggestions are already in your keywords."));
            }
        });
        connect(save, &QPushButton::clicked, this, [this, music, imported, keywords, notice] {
            if (!current())
                return;
            if (preferences::saveImport(store, music, keywords->toPlainText().split('\n'))) {
                keywords->setPlainText(store.setting(imported).toStringList().join('\n'));
                notice->setText(tr("Keywords saved."));
            } else {
                notice->setText(tr("Use up to %1 keywords of %2 characters each. Leave out links and contact details.")
                                    .arg(preferences::keywordCount).arg(preferences::keywordLength));
            }
        });
        auto *reset = new QPushButton(tr("Reset learned preferences"));
        reset->setObjectName(music ? "resetMusic" : "resetWatch");
        layout->addWidget(reset, 0, Qt::AlignLeft);
        connect(reset, &QPushButton::clicked, this, [this, music, keywords, notice] {
            auto *confirm = new QMessageBox(QMessageBox::Question,
                music ? tr("Reset Music preferences?") : tr("Reset Watch preferences?"),
                tr("Clear this mode’s keywords, learned preferences and feedback. Your history, library and explicit exclusions stay saved."),
                QMessageBox::Yes | QMessageBox::Cancel, this);
            confirm->setAttribute(Qt::WA_DeleteOnClose);
            confirm->setDefaultButton(QMessageBox::Cancel);
            connect(confirm, &QMessageBox::finished, this, [this, music, keywords, notice](int choice) {
                if (choice == QMessageBox::Yes && current() && isVisible()) {
                    preferences::resetLearning(store, music, QDateTime::currentMSecsSinceEpoch());
                    keywords->clear();
                    notice->setText(tr("Preferences reset"));
                }
            });
            confirm->open();
        });
        return page;
    }

    QWidget *starterArtists() {
        auto *page = new QWidget;
        auto *layout = new QVBoxLayout(page);
        layout->addWidget(plain(tr("Choose up to three artists to find matching songs on Music Home.")));
        layout->addWidget(plain(tr("Choose an artist from this profile or type a name. Leave a field empty to clear it.")));
        const auto picks = preferences::starterArtists(store);
        const auto suggestions = preferences::artistSuggestions(store);
        QList<QComboBox *> editors;
        for (int i = 0; i < preferences::starterCount; ++i) {
            auto *editor = new QComboBox;
            editor->setObjectName(QStringLiteral("starterArtist%1").arg(i));
            editor->setEditable(true);
            editor->setInsertPolicy(QComboBox::NoInsert);
            editor->lineEdit()->setClearButtonEnabled(true);
            editor->lineEdit()->setPlaceholderText(tr("Artist name"));
            editor->setAccessibleName(tr("Artist %1").arg(i + 1));
            editor->addItem({});
            auto add = [editor](const StarterArtist &artist) {
                editor->addItem(artist.name, artist.id);
                if (!artist.id.isEmpty())
                    editor->setItemData(editor->count() - 1, artist.id, Qt::ToolTipRole);
            };
            if (i < picks.size())
                add(picks.at(i));
            for (const auto &artist : suggestions)
                if (i >= picks.size() || artist != picks.at(i))
                    add(artist);
            editor->setCurrentIndex(i < picks.size() ? 1 : 0);
            layout->addWidget(editor);
            editors.append(editor);
        }
        auto *buttons = new QHBoxLayout;
        auto *save = new QPushButton(tr("Save artists"));
        save->setObjectName("saveStarters");
        auto *clear = new QPushButton(tr("Clear artists"));
        buttons->addWidget(save);
        buttons->addWidget(clear);
        layout->addLayout(buttons);
        auto *notice = plain({});
        notice->setObjectName("starterNotice");
        layout->addWidget(notice);
        layout->addStretch();
        connect(clear, &QPushButton::clicked, this, [editors, notice] {
            for (auto *editor : editors) {
                editor->setCurrentIndex(0);
                editor->clearEditText();
            }
            notice->setText(tr("Save artists to remove your choices."));
        });
        connect(save, &QPushButton::clicked, this, [this, editors, notice] {
            if (!current())
                return;
            QList<StarterArtist> artists;
            for (const auto *editor : editors) {
                const auto name = editor->currentText().simplified();
                if (name.isEmpty())
                    continue;
                const auto selected = editor->itemText(editor->currentIndex());
                const auto id = name == selected ? editor->currentData().toString() : QString{};
                artists.append({name, id});
            }
            if (preferences::saveStarterArtists(store, artists))
                notice->setText(tr("Starter artists saved."));
            else
                notice->setText(tr("Choose different artists. Each name can have up to %1 characters.")
                                    .arg(preferences::artistLength));
        });
        return page;
    }

    QWidget *exclusions() {
        auto *page = new QWidget;
        auto *layout = new QVBoxLayout(page);
        layout->addWidget(plain(tr("Ignored songs")));
        auto *ignored = new QListWidget;
        ignored->setObjectName("ignoredSongs");
        layout->addWidget(ignored);
        auto *restore = new QPushButton(tr("Allow for recommendations"));
        restore->setObjectName("allowRecording");
        restore->setEnabled(false);
        layout->addWidget(restore, 0, Qt::AlignLeft);
        auto refreshIgnored = [this, ignored] {
            ignored->clear();
            for (const auto &track : store.items(preferences::ignored)) {
                auto *row = new QListWidgetItem(track.title + " · " + track.author, ignored);
                row->setData(Qt::UserRole, QVariant::fromValue(track));
            }
        };
        refreshIgnored();
        connect(ignored, &QListWidget::currentRowChanged, restore, [restore](int index) {
            restore->setEnabled(index >= 0);
        });
        connect(restore, &QPushButton::clicked, this, [this, ignored] {
            if (current() && ignored->currentItem())
                setMusicIgnored(store, ignored->currentItem()->data(Qt::UserRole).value<MediaItem>(), false);
        });
        layout->addWidget(plain(tr("Exclude plays from these playlists")));
        auto *lists = new QListWidget;
        lists->setObjectName("excludedPlaylists");
        layout->addWidget(lists);
        auto refreshLists = [this, lists] {
            const QSignalBlocker block(lists);
            lists->clear();
            const auto exclusions = store.setting(preferences::excluded).toStringList();
            for (const auto &playlist : store.items("playlists")) {
                if (!playlist.id.startsWith("playlist:"))
                    continue;
                const auto id = recommendationPlaylistId(playlist);
                auto *row = new QListWidgetItem(playlist.title, lists);
                row->setData(Qt::UserRole, id);
                row->setCheckState(exclusions.contains(preferences::playlistKey(id)) ? Qt::Checked : Qt::Unchecked);
            }
        };
        refreshLists();
        connect(lists, &QListWidget::itemChanged, this, [this](QListWidgetItem *row) {
            if (current())
                preferences::setPlaylistExclusion(store, row->data(Qt::UserRole).toString(),
                                                  row->checkState() == Qt::Checked);
        });
        connect(&store, &Store::collectionChanged, this, [this, refreshLists, refreshIgnored](const QString &key) {
            if (current()) {
                if (key == preferences::ignored)
                    refreshIgnored();
                if (key == "playlists")
                    refreshLists();
            }
        });
        return page;
    }

    Store &store;
    const QString profile;
    QLabel *status;
    QTabWidget *tabs;
};

class Controls final : public QObject {
    Q_DECLARE_TR_FUNCTIONS(Controls)
public:
    Controls(App &app, QMainWindow &parent) : QObject(&parent), store(app.store()), window(parent) {
        connect(&app, &App::windowRequested, this, [this, &app](const QString &action) {
            if (action != "recommendation-settings" && action != "starter-artists")
                return;
            if (store.setting("incognito", false).toBool()) {
                app.notice(tr("Leave private browsing to edit recommendation preferences."));
                return;
            }
            if (!dialog) {
                dialog = new RecommendationDialog(store, &window);
                connect(dialog, &QDialog::finished, this, [this] { dialog.clear(); });
            }
            if (action == "starter-artists")
                dialog->showStarters();
            dialog->show();
            dialog->raise();
            dialog->activateWindow();
        });
        connect(&store, &Store::profileAboutToChange, this, &Controls::close);
        connect(&store, &Store::profileChanged, this, &Controls::restoreLearningWindows);
        restoreLearningWindows();
        connect(&store, &Store::settingChanged, this, [this](const QString &key) {
            if (key == "incognito") {
                if (store.setting(key, false).toBool())
                    close();
                else
                    restoreLearningWindows();
                return;
            }
            for (const bool music : {false, true})
                if (key == "recommendations" || key == "rememberHistory" || key == preferences::enabledKey(music))
                    preferences::updateLearningWindow(store, music, QDateTime::currentMSecsSinceEpoch());
        });
    }

private:
    void restoreLearningWindows() {
        if (store.setting("incognito", false).toBool())
            return;
        for (const bool music : {false, true}) {
            const auto key = preferences::timelineKey(music);
            auto state = store.setting(key).toMap();
            if (preferences::learningAllowed(store, music)) {
                if (state.contains("pause"))
                    preferences::updateLearningWindow(store, music, QDateTime::currentMSecsSinceEpoch());
            } else if (!state.contains("pause")) {
                state.insert("pause", preferences::earliestEventMs);
                if (!state.contains("reset"))
                    state.insert("reset", preferences::earliestEventMs);
                store.setSetting(key, state);
            }
        }
    }

    void close() {
        if (dialog)
            dialog->reject();
    }

    Store &store;
    QMainWindow &window;
    QPointer<RecommendationDialog> dialog;
};

}

void installRecommendationControls(App &app, QMainWindow &window) {
    new Controls(app, window);
}

}
