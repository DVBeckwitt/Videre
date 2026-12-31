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
#include <QScopedValueRollback>
#include <QScrollArea>
#include <QTabWidget>
#include <QVBoxLayout>
#include <utility>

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

class Interests final : public QWidget {
    Q_DECLARE_TR_FUNCTIONS(Interests)
public:
    Interests(App &app, bool forMusic)
        : store(app.store()), profile(store.profileId()), music(forMusic),
          personalKey(music ? "musicInterests" : "interests"), importedKey(preferences::importedKey(music)) {
        auto *layout = new QVBoxLayout(this);
        layout->setContentsMargins(0, 0, 0, 0);
        auto field = [this, layout](const QString &key, const QString &title) {
            auto *label = plain(title);
            auto *editor = new QPlainTextEdit;
            editor->setObjectName(key);
            editor->setPlaceholderText(tr("Enter one keyword or phrase per line."));
            editor->setTabChangesFocus(true);
            editor->setMinimumHeight(3 * editor->fontMetrics().lineSpacing() + 12);
            editor->setMaximumHeight(6 * editor->fontMetrics().lineSpacing() + 12);
            label->setBuddy(editor);
            layout->addWidget(label);
            layout->addWidget(editor, 1);
            connect(editor, &QPlainTextEdit::textChanged, this, [this] {
                if (!stale)
                    notice->clear();
            });
            return editor;
        };
        personal = field(personalKey, music ? tr("My music interests") : tr("My video interests"));
        keywords = field(importedKey, tr("Keywords from subscriptions"));
        layout->addWidget(plain(tr("Save up to %1 terms in each list. If you enable extra searches, Videre can send these terms to your chosen instance.")
                                    .arg(preferences::keywordCount)));
        auto *actions = new QHBoxLayout;
        suggest = new QPushButton(tr("Use my subscriptions"));
        suggest->setObjectName(music ? "suggestMusic" : "suggestWatch");
        reload = new QPushButton(tr("Reload saved"));
        reload->setObjectName(music ? "reloadMusic" : "reloadWatch");
        save = new QPushButton(tr("Save keywords"));
        save->setObjectName(music ? "saveMusic" : "saveWatch");
        actions->addWidget(suggest);
        actions->addWidget(reload);
        actions->addWidget(save);
        layout->addLayout(actions);
        notice->setObjectName(music ? "musicNotice" : "watchNotice");
        layout->addWidget(notice);
        connect(suggest, &QPushButton::clicked, this, &Interests::suggestKeywords);
        connect(reload, &QPushButton::clicked, this, &Interests::load);
        connect(save, &QPushButton::clicked, this, &Interests::commit);
        connect(&store, &Store::settingChanged, this, [this](const QString &key) {
            if (preview && (key == "blockedTopics" || key == "recommendations" || key == "rememberHistory"
                            || key == preferences::timelineKey(music) || key == preferences::enabledKey(music)))
                invalidatePreview();
            if (saving || (key != personalKey && key != importedKey))
                return;
            if (personal->toPlainText() == originalPersonal && keywords->toPlainText() == originalImported)
                load();
            else
                invalidate(tr("Your interests changed elsewhere. Reload the saved lists before editing."));
        });
        connect(&store, &Store::collectionChanged, this, [this](const QString &name) {
            if (name == "subscriptions" || name == "blockedChannels" || name == "hidden"
                || (music && name == preferences::ignored))
                invalidatePreview();
        });
        if (music)
            connect(&store, &Store::musicHistoryErased, this, &Interests::invalidatePreview);
        else
            connect(&store, &Store::historyErased, this, &Interests::invalidatePreview);
        connect(&store, &Store::instancesChanged, this, &Interests::invalidatePreview);
        connect(&app, &App::accountSessionChanged, this, &Interests::invalidatePreview);
        load();
    }

    void focusPersonal() { personal->setFocus(Qt::ShortcutFocusReason); }

    void reset() {
        load();
        notice->setText(tr("Preferences reset"));
    }

private:
    bool current() const {
        return store.profileId() == profile && !store.setting("incognito", false).toBool();
    }

    void load() {
        if (!current())
            return;
        stale = preview = false;
        originalPersonal = store.setting(personalKey).toStringList().join('\n');
        originalImported = store.setting(importedKey).toStringList().join('\n');
        personal->setPlainText(originalPersonal);
        keywords->setPlainText(originalImported);
        reload->hide();
        save->setEnabled(true);
        suggest->setEnabled(true);
        notice->clear();
    }

    void invalidate(const QString &message) {
        stale = true;
        reload->show();
        suggest->setEnabled(false);
        save->setEnabled(false);
        notice->setText(message);
    }

    void invalidatePreview() {
        if (preview)
            invalidate(tr("Suggestions changed. Reload saved keywords to review new suggestions."));
    }

    void suggestKeywords() {
        if (!current() || stale)
            return;
        const auto choices = preferences::subscriptionSuggestions(store, music);
        if (choices.isEmpty()) {
            notice->setText(tr("No topics found in your subscriptions. You can still add your own keywords."));
            return;
        }
        QSet<QString> seen;
        for (const auto &term : personal->toPlainText().split('\n'))
            seen.insert(term.simplified().toCaseFolded());
        auto lines = keywords->toPlainText().split('\n', Qt::SkipEmptyParts);
        for (const auto &term : std::as_const(lines))
            seen.insert(term.simplified().toCaseFolded());
        const auto previous = lines.size();
        for (const auto &term : choices) {
            if (lines.size() >= preferences::keywordCount)
                break;
            const auto normalized = term.toCaseFolded();
            if (!seen.contains(normalized)) {
                lines.append(term);
                seen.insert(normalized);
            }
        }
        if (lines.size() > previous) {
            preview = true;
            keywords->setPlainText(lines.join('\n'));
            notice->setText(tr("Review the suggestions and save the keywords you want."));
        } else if (lines.size() >= preferences::keywordCount) {
            notice->setText(tr("Remove a keyword to make room for more suggestions."));
        } else {
            notice->setText(tr("These suggestions are already in your keywords."));
        }
    }

    void commit() {
        if (!current() || stale)
            return;
        QScopedValueRollback guard(saving, true);
        if (preferences::saveInterests(store, music, personal->toPlainText().split('\n'),
                                        keywords->toPlainText().split('\n'))) {
            load();
            notice->setText(tr("Keywords saved."));
        } else {
            notice->setText(tr("Use up to %1 terms of %2 characters each. Leave links and contact details out of subscription keywords.")
                                .arg(preferences::keywordCount).arg(preferences::keywordLength));
        }
    }

    Store &store;
    const QString profile;
    const bool music;
    const QString personalKey;
    const QString importedKey;
    QPlainTextEdit *personal;
    QPlainTextEdit *keywords;
    QLabel *notice = plain({});
    QPushButton *suggest;
    QPushButton *reload;
    QPushButton *save;
    bool preview = false;
    bool stale = false;
    bool saving = false;
    QString originalPersonal;
    QString originalImported;
};

class RecommendationDialog final : public QDialog {
    Q_DECLARE_TR_FUNCTIONS(RecommendationDialog)
public:
    RecommendationDialog(App &app, QWidget *parent)
        : QDialog(parent), store(app.store()), profile(store.profileId()) {
        setWindowTitle(tr("Local recommendations"));
        setObjectName("recommendationSettings");
        setAttribute(Qt::WA_DeleteOnClose);
        auto *layout = new QVBoxLayout(this);
        status = plain({});
        layout->addWidget(status);
        tabs = new QTabWidget;
        tabs->setObjectName("preferenceTabs");
        tabs->addTab(scrolled(learning(app, false)), tr("Watch"));
        tabs->addTab(scrolled(learning(app, true)), tr("Music"));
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
    void showInterests(bool music) {
        tabs->setCurrentIndex(music ? 1 : 0);
        (music ? musicInterests : watchInterests)->focusPersonal();
    }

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

    QWidget *learning(App &app, bool music) {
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
        auto *editor = new Interests(app, music);
        if (music)
            musicInterests = editor;
        else
            watchInterests = editor;
        layout->addWidget(editor, 1);
        auto *reset = new QPushButton(tr("Reset learned preferences"));
        reset->setObjectName(music ? "resetMusic" : "resetWatch");
        layout->addWidget(reset, 0, Qt::AlignLeft);
        connect(reset, &QPushButton::clicked, this, [this, music, editor] {
            auto *confirm = new QMessageBox(QMessageBox::Question,
                music ? tr("Reset Music preferences?") : tr("Reset Watch preferences?"),
                tr("Clear this mode’s keywords, learned preferences and feedback. Your history, library and explicit exclusions stay saved."),
                QMessageBox::Yes | QMessageBox::Cancel, this);
            confirm->setAttribute(Qt::WA_DeleteOnClose);
            confirm->setDefaultButton(QMessageBox::Cancel);
            connect(confirm, &QMessageBox::finished, this, [this, music, editor](int choice) {
                if (choice == QMessageBox::Yes && current() && isVisible()) {
                    preferences::resetLearning(store, music, QDateTime::currentMSecsSinceEpoch());
                    editor->reset();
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
    Interests *watchInterests;
    Interests *musicInterests;
};

class Controls final : public QObject {
    Q_DECLARE_TR_FUNCTIONS(Controls)
public:
    Controls(App &app, QMainWindow &parent) : QObject(&parent), store(app.store()), window(parent) {
        connect(&app, &App::windowRequested, this, [this, &app](const QString &action) {
            const bool interests = action == "watch-interests" || action == "music-interests";
            if (!interests && action != "recommendation-settings" && action != "starter-artists")
                return;
            if (store.setting("incognito", false).toBool()) {
                app.notice(tr("Leave private browsing to edit recommendation preferences."));
                return;
            }
            if (!dialog) {
                dialog = new RecommendationDialog(app, &window);
                connect(dialog, &QDialog::finished, this, [this] { dialog.clear(); });
            }
            if (action == "starter-artists")
                dialog->showStarters();
            if (interests)
                dialog->showInterests(action == "music-interests");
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
