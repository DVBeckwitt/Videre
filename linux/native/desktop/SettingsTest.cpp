#include "Settings.h"
#include "Theme.h"
#include "core/app.h"
#include "core/community.h"
#include "platform/notification_target.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFormLayout>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QPushButton>
#include <QScrollArea>
#include <QScrollBar>
#include <QSignalSpy>
#include <QSystemTrayIcon>
#include <QTemporaryDir>
#include <QTest>

using namespace videre;

namespace {

struct Fixture {
    QTemporaryDir directory;
    Store store{directory.path()};
    App app{store};
    Settings settings{app};

    Fixture() {
        settings.resize(490, 310);
        settings.show();
    }

    template <typename T>
    T *control(const QString &name) const {
        return settings.findChild<T *>(name);
    }

    QDialog *open(const QString &name) {
        if (auto *button = control<QPushButton>(name))
            button->click();
        for (auto *dialog : settings.findChildren<QDialog *>())
            if (dialog->isVisible())
                return dialog;
        return nullptr;
    }
};

QListWidgetItem *row(QListWidget *list, const QString &id) {
    for (int i = 0; i < list->count(); ++i)
        if (list->item(i)->data(Qt::UserRole).toString() == id)
            return list->item(i);
    return nullptr;
}

}

class SettingsTest final : public QObject {
    Q_OBJECT
private slots:
    void init() { applyTheme("dark"); }

    void spoilerCoverPreservesTheIndependentCommentPreference() {
        Fixture f;
        auto *visible = f.control<QCheckBox>("showComments");
        auto *cover = f.control<QCheckBox>("hideCommentsByDefault");
        QVERIFY(visible && cover);
        QVERIFY(visible->isChecked() && !cover->isChecked());
        cover->click();
        QVERIFY(f.store.setting("hideCommentsByDefault").toBool());
        visible->click();
        QVERIFY(!cover->isEnabled());
        visible->click();
        QVERIFY(cover->isEnabled() && cover->isChecked());
        auto *search = f.control<QLineEdit>("settingsSearch");
        search->setText("spoiler");
        QVERIFY(cover->isVisible());
    }

    void searchFindsControlsAndTheirHelp() {
        Fixture f;
        auto *search = f.control<QLineEdit>("settingsSearch");
        auto *empty = f.control<QLabel>("noMatchingSettings");
        auto *palette = f.control<QComboBox>("palette");
        auto *incognito = f.control<QCheckBox>("incognito");
        auto *suggestions = f.control<QCheckBox>("searchSuggestions");
        auto *music = f.control<QPushButton>("musicSections");
        QVERIFY(search && empty && palette && incognito && suggestions && music);
        QSignalSpy writes(&f.store, &Store::settingChanged);
        QSignalSpy queries(&f.app, &App::queryRequested);
        QTRY_VERIFY(f.settings.isActiveWindow());
        auto *results = f.control<QScrollArea>("settingsResults");
        QVERIFY(results);
        results->verticalScrollBar()->setValue(results->verticalScrollBar()->maximum());
        f.settings.focusSearch();
        QVERIFY(search->hasFocus());
        QVERIFY(f.settings.rect().contains(search->mapTo(&f.settings, search->rect().center())));
        search->setText("  PURPLE   appearance ");
        QVERIFY(palette->isVisible());
        QVERIFY(!incognito->isVisible());
        QVERIFY(!empty->isVisible());
        search->setText("sends search");
        QVERIFY(suggestions->isVisible());
        QVERIFY(!palette->isVisible());
        search->setText("rediscover");
        QVERIFY(music->isVisible());
        QVERIFY(!suggestions->isVisible());
        search->setText("profile settings nobody has");
        QVERIFY(empty->isVisible());
        QVERIFY(!music->isVisible());
        QTest::keyClick(search, Qt::Key_Escape);
        QCOMPARE(search->text(), QString());
        QVERIFY(incognito->isVisible() && music->isVisible() && palette->isVisible());
        QVERIFY(!empty->isVisible());
        QVERIFY(writes.isEmpty() && queries.isEmpty());
    }

    void categoriesAndSearchStayInReach() {
        Fixture f;
        auto *category = f.control<QComboBox>("settingsCategory");
        auto *search = f.control<QLineEdit>("settingsSearch");
        auto *results = f.control<QScrollArea>("settingsResults");
        auto *palette = f.control<QComboBox>("palette");
        auto *incognito = f.control<QCheckBox>("incognito");
        auto *notes = f.control<QPushButton>("release-notes");
        QVERIFY(category && search && results && palette && incognito && notes);
        QSignalSpy writes(&f.store, &Store::settingChanged);
        QSignalSpy actions(&f.app, &App::windowRequested);
        QTRY_VERIFY(f.settings.isActiveWindow());
        auto *scroll = results->verticalScrollBar();
        QTRY_VERIFY(scroll->maximum() > 0);
        scroll->setValue(scroll->maximum());
        QVERIFY(f.settings.rect().contains(category->mapTo(&f.settings, category->rect().center())));
        QVERIFY(f.settings.rect().contains(search->mapTo(&f.settings, search->rect().center())));
        const int privacy = category->findText("History & privacy");
        QVERIFY(privacy > 0);
        category->setCurrentIndex(privacy);
        QVERIFY(incognito->isVisible() && !palette->isVisible() && !notes->isVisible());
        QCOMPARE(scroll->value(), 0);
        f.settings.focusSearch();
        search->setText("What’s new");
        QCOMPARE(category->currentIndex(), 0);
        QVERIFY(notes->isVisible() && !incognito->isVisible());
        QTest::keyClick(search, Qt::Key_Return);
        QVERIFY(notes->hasFocus());
        auto *viewport = results->viewport();
        QTRY_VERIFY(viewport->rect().contains(notes->mapTo(viewport, notes->rect().center())));
        QCOMPARE(notes->accessibleDescription(), QStringLiteral("What’s new"));
        auto *form = qobject_cast<QFormLayout *>(notes->parentWidget()->layout());
        QVERIFY(form && !form->labelForField(notes));
        category->setCurrentIndex(category->findText("Appearance"));
        QVERIFY(search->text().isEmpty());
        QVERIFY(palette->isVisible() && !incognito->isVisible() && !notes->isVisible());
        category->setCurrentIndex(0);
        QVERIFY(palette->isVisible() && incognito->isVisible() && notes->isVisible());
        f.settings.resize(1350, 680);
        auto *title = f.control<QLabel>("title");
        auto *card = f.control<QFrame>("settingsCard");
        QVERIFY(title && card);
        QTRY_COMPARE(title->mapTo(&f.settings, QPoint()).x(), card->mapTo(&f.settings, QPoint()).x());
        QTRY_COMPARE(results->width(), title->parentWidget()->width());
        QVERIFY(results->width() < f.settings.width());
        QVERIFY(qAbs(results->geometry().center().x() - f.settings.rect().center().x()) <= 1);
        f.settings.resize(490, 310);
        QTRY_COMPARE(results->width(), f.settings.width());
        QTRY_COMPARE(results->horizontalScrollBar()->maximum(), 0);
        QCOMPARE(title->mapTo(&f.settings, QPoint()).x(), card->mapTo(&f.settings, QPoint()).x());
        QVERIFY(writes.isEmpty() && actions.isEmpty());
    }

    void homeShortcutAndSettingsShareDefaultsAndOverrides() {
        Fixture f;
        const QStringList defaults{"topics", "subscriptions"};
        QCOMPARE(Settings::defaultHomeSections(), defaults);
        auto *dialog = f.open("homeSections");
        QVERIFY(dialog);
        auto *list = dialog->findChild<QListWidget *>();
        QVERIFY(list && list->count() >= 2);
        QCOMPARE(list->item(0)->data(Qt::UserRole).toString(), defaults.first());
        QCOMPARE(list->item(1)->data(Qt::UserRole).toString(), defaults.last());
        QCOMPARE(list->item(1)->text(), "Subscriptions");
        QCOMPARE(list->item(1)->checkState(), Qt::Checked);
        list->item(1)->setCheckState(Qt::Unchecked);
        dialog->accept();
        QCOMPARE(f.store.setting("homeSections").toStringList(), QStringList{"topics"});
        QWidget home;
        Settings::customizeHome(f.app, &home);
        dialog = home.findChild<QDialog *>();
        QVERIFY(dialog);
        list = dialog->findChild<QListWidget *>();
        auto *buttons = dialog->findChild<QDialogButtonBox *>();
        QVERIFY(list && row(list, "subscriptions") && buttons);
        QCOMPARE(row(list, "subscriptions")->checkState(), Qt::Unchecked);
        buttons->button(QDialogButtonBox::RestoreDefaults)->click();
        dialog->accept();
        QCOMPARE(f.store.setting("homeSections").toStringList(), defaults);
    }

    void blackOnlyChangesTheDarkWindow() {
        Fixture f;
        auto *theme = f.control<QComboBox>("theme");
        auto *palette = f.control<QComboBox>("palette");
        auto *black = f.control<QCheckBox>("blackBackground");
        QVERIFY(theme && palette && black);
        QCOMPARE(theme->currentData().toString(), "dark");
        QCOMPARE(palette->currentData().toString(), "purple");
        QVERIFY(!black->isChecked() && black->isEnabled());
        black->click();
        QVERIFY(f.store.setting("blackBackground").toBool());
        for (const QString name : {"purple", "neutral", "gruvbox"}) {
            applyTheme("dark", name);
            const auto dark = qApp->palette();
            QVERIFY(dark.window().color() != QColor(Qt::black));
            applyTheme("dark", name, true);
            QCOMPARE(qApp->palette().window().color(), QColor(Qt::black));
            QCOMPARE(qApp->palette().highlight().color(), dark.highlight().color());
            QCOMPARE(qApp->palette().alternateBase().color(), dark.alternateBase().color());
            applyTheme("light", name, true);
            QVERIFY(qApp->palette().window().color().lightness() > 128);
        }
        theme->setCurrentIndex(theme->findData("light"));
        QVERIFY(!black->isEnabled() && black->isChecked());
        f.store.setSetting("theme", "dark");
        QVERIFY(black->isEnabled());
    }

    void reduceMotionReflectsTheProfilePreference() {
        Fixture f;
        auto *search = f.control<QLineEdit>("settingsSearch");
        auto *motion = f.control<QCheckBox>("reduceMotion");
        QVERIFY(search && motion);
        search->setText("appearance motion");
        QVERIFY(motion->isVisible() && !motion->isChecked());
        motion->click();
        QVERIFY(f.store.setting("reduceMotion").toBool());
        f.store.setSetting("reduceMotion", false);
        QVERIFY(!motion->isChecked());
    }

    void videoSkipControlsUseSecondsAndFollowPreferences() {
        Fixture f;
        auto *step = f.control<QComboBox>("skipStep");
        auto *accelerate = f.control<QCheckBox>("skipExponentially");
        QVERIFY(step && accelerate);
        QCOMPARE(step->currentData().toInt(), 10);
        QVERIFY(accelerate->isChecked());
        QVERIFY(!f.store.setting("skipStep").isValid());
        QVERIFY(!f.store.setting("skipExponentially").isValid());
        const QList<int> seconds{5, 10, 15, 20, 30, 60};
        QCOMPARE(step->count(), seconds.size());
        for (int i = 0; i < seconds.size(); ++i) {
            step->setCurrentIndex(i);
            QCOMPARE(QJsonValue::fromVariant(f.store.setting("skipStep")), QJsonValue(seconds.at(i)));
        }
        accelerate->click();
        QCOMPARE(QJsonValue::fromVariant(f.store.setting("skipExponentially")), QJsonValue(false));
        f.store.setSetting("skipStep", 15);
        f.store.setSetting("skipExponentially", true);
        QCOMPARE(step->currentData().toInt(), 15);
        QVERIFY(accelerate->isChecked());
        f.store.setSetting("skipStep", 90);
        QCOMPARE(step->currentData().toInt(), 10);
        QCOMPARE(f.store.setting("skipStep").toInt(), 90);
    }

    void catalogControlsAndServiceShortcuts() {
        Fixture f;
        auto *mode = f.control<QComboBox>("catalogLayout");
        auto *density = f.control<QComboBox>("catalogDensity");
        auto *art = f.control<QCheckBox>("showThumbnails");
        QVERIFY(mode && density && art);
        QCOMPARE(mode->currentData().toString(), "auto");
        QCOMPARE(density->currentData().toString(), "standard");
        mode->setCurrentIndex(mode->findData("list"));
        density->setCurrentIndex(density->findData("compact"));
        QCOMPARE(f.store.setting("catalogLayout").toString(), "list");
        QCOMPARE(f.store.setting("catalogDensity").toString(), "compact");
        art->click();
        QVERIFY(!mode->isEnabled());
        f.store.setSetting("showThumbnails", true);
        QVERIFY(mode->isEnabled());
        QSignalSpy actions(&f.app, &App::windowRequested);
        for (const QString name : {"watch-services", "music-stats", "playback-sync", "playback-performance",
                                   "updates", "feedback"}) {
            auto *button = f.control<QPushButton>(name);
            QVERIFY(button);
            button->click();
            QCOMPARE(actions.size(), 1);
            QCOMPARE(actions.takeFirst().first().toString(), name);
        }
        auto *tray = f.control<QCheckBox>("closeToTray");
        QCOMPARE(tray != nullptr, QSystemTrayIcon::isSystemTrayAvailable());
        if (tray) {
            QVERIFY(!tray->isChecked());
            QVERIFY(tray->toolTip().contains("Quit"));
            QVERIFY(tray->toolTip().contains("not start automatically"));
        }
    }

    void supportActionsOpenOnlyOnRequest() {
        Fixture f;
        QSignalSpy actions(&f.app, &App::windowRequested);
        auto *search = f.control<QLineEdit>("settingsSearch");
        auto *notes = f.control<QPushButton>("release-notes");
        auto *diagnostics = f.control<QPushButton>("diagnostics");
        auto *installer = f.control<QPushButton>("install-videre");
        QVERIFY(search && notes && diagnostics && installer);
        QCOMPARE(installer->text(), "Install or remove Videre…");
        QCOMPARE(notes->text(), "Release notes");
        QCOMPARE(diagnostics->text(), "App diagnostics");
        search->setText("release notes");
        QVERIFY(notes->isVisible() && !diagnostics->isVisible());
        QVERIFY(actions.isEmpty());
        notes->click();
        QCOMPARE(actions.size(), 1);
        QCOMPARE(actions.takeFirst().first().toString(), "release-notes");
        search->setText("diagnostics");
        QVERIFY(diagnostics->isVisible() && !notes->isVisible());
        QVERIFY(actions.isEmpty());
        diagnostics->click();
        QCOMPARE(actions.size(), 1);
        QCOMPARE(actions.takeFirst().first().toString(), "diagnostics");
        search->setText("install or remove");
        QVERIFY(installer->isVisible() && !diagnostics->isVisible() && !notes->isVisible());
        QVERIFY(actions.isEmpty());
        installer->click();
        QCOMPARE(actions.size(), 1);
        QCOMPARE(actions.takeFirst().first().toString(), "install-videre");
    }

    void compactLyricsFollowsIncognitoMode() {
        QTemporaryDir directory;
        Store store(directory.path());
        store.setSetting("incognito", true);
        App app(store);
        QSignalSpy actions(&app, &App::windowRequested);
        Settings settings(app);
        settings.show();
        auto *search = settings.findChild<QLineEdit *>("settingsSearch");
        auto *lyrics = settings.findChild<QPushButton *>("compact-lyrics");
        auto *incognito = settings.findChild<QCheckBox *>("incognito");
        QVERIFY(search && lyrics && incognito);
        search->setText("music lyrics");
        QVERIFY(lyrics->isVisible() && !lyrics->isEnabled());
        lyrics->click();
        QVERIFY(actions.isEmpty());
        store.setSetting("incognito", false);
        QVERIFY(lyrics->isEnabled());
        lyrics->click();
        QCOMPARE(actions.size(), 1);
        QCOMPARE(actions.takeFirst().first().toString(), "compact-lyrics");
        search->clear();
        incognito->click();
        QVERIFY(!lyrics->isEnabled());
        lyrics->click();
        QVERIFY(actions.isEmpty());
    }

    void additionalSearchesRequireConsentAndActiveLearning() {
        Fixture f;
        auto *search = f.control<QLineEdit>("settingsSearch");
        auto *topics = f.control<QCheckBox>("discoveryTopics");
        auto *subscriptions = f.control<QCheckBox>("discoverySubscriptions");
        auto *related = f.control<QCheckBox>("discoveryRelated");
        auto *music = f.control<QCheckBox>("discoveryMusic");
        QVERIFY(search && topics && subscriptions && related && music);
        QSignalSpy queries(&f.app, &App::queryRequested);
        QSignalSpy writes(&f.store, &Store::settingChanged);
        for (auto *control : {topics, subscriptions, related, music})
            QVERIFY(!control->isChecked() && control->isEnabled());
        search->setText("public subscriptions");
        QVERIFY(subscriptions->isVisible() && !topics->isVisible() && !music->isVisible());
        bool disclosed = false;
        for (auto *label : f.settings.findChildren<QLabel *>())
            disclosed |= label->isVisible() && label->text().contains("current instance")
                       && label->text().contains("video IDs");
        QVERIFY(disclosed);
        search->clear();
        QVERIFY(writes.isEmpty());
        for (auto *control : {topics, subscriptions, related, music}) {
            control->click();
            QVERIFY(f.store.setting(control->objectName()).toBool());
        }
        f.store.setSetting("watchLearningEnabled", false);
        QVERIFY(!topics->isEnabled() && !subscriptions->isEnabled() && !related->isEnabled());
        QVERIFY(music->isEnabled());
        f.store.setSetting("musicLearningEnabled", false);
        f.store.setSetting("watchLearningEnabled", true);
        QVERIFY(topics->isEnabled() && subscriptions->isEnabled() && related->isEnabled());
        QVERIFY(!music->isEnabled());
        f.store.setSetting("musicLearningEnabled", true);
        for (const QString key : {"incognito", "rememberHistory", "recommendations"}) {
            f.store.setSetting(key, key == "incognito");
            for (auto *control : {topics, subscriptions, related, music}) {
                QVERIFY(!control->isEnabled());
                control->click();
                QVERIFY(f.store.setting(control->objectName()).toBool());
            }
            f.store.setSetting(key, key != "incognito");
            for (auto *control : {topics, subscriptions, related, music})
                QVERIFY(control->isEnabled() && control->isChecked());
        }
        QCoreApplication::processEvents();
        QVERIFY(queries.isEmpty());
    }

    void communityListsRequireAnExplicitAction() {
        Fixture f;
        QSignalSpy requests(&CommunityServices::forApp(f.app), &CommunityServices::settingsRequested);
        QSignalSpy queries(&f.app, &App::queryRequested);
        QSignalSpy writes(&f.store, &Store::settingChanged);
        auto *search = f.control<QLineEdit>("settingsSearch");
        auto *community = f.control<QPushButton>("communityFilters");
        auto *personal = f.control<QPushButton>("manageFilters");
        QVERIFY(search && community && personal);
        search->setText("video filters");
        QVERIFY(personal->isVisible() && !community->isVisible());
        for (const QString term : {"AI content filters", "community channels", "AiSList", "Flow AI music"}) {
            search->setText(term);
            QVERIFY(community->isVisible() && !personal->isVisible());
        }
        QVERIFY(requests.isEmpty());
        community->click();
        QCOMPARE(requests.size(), 1);
        QVERIFY(queries.isEmpty());
        QVERIFY(writes.isEmpty());
    }

    void segmentAndRecommendationSettingsRequireExplicitActions() {
        Fixture f;
        QSignalSpy services(&f.app, &App::windowRequested);
        auto *search = f.control<QLineEdit>("settingsSearch");
        auto *enabled = f.control<QCheckBox>("sponsorBlock");
        auto *segments = f.control<QPushButton>("sponsor-settings");
        auto *recommendations = f.control<QPushButton>("recommendation-settings");
        QVERIFY(search && enabled && segments && recommendations);
        QCOMPARE(enabled->text(), "Use SponsorBlock");
        QVERIFY(!enabled->isChecked());
        search->setText("SponsorBlock");
        QVERIFY(enabled->isVisible() && segments->isVisible() && segments->isEnabled());
        QVERIFY(!recommendations->isVisible());
        QVERIFY(services.isEmpty());
        segments->click();
        QCOMPARE(services.size(), 1);
        QCOMPARE(services.takeFirst().first().toString(), "sponsor-settings");
        QVERIFY(!f.store.setting("sponsorBlock", false).toBool());
        const QVariantMap policies{{"intro", "prompt"}, {"sponsor", "off"}};
        f.store.setSetting("sponsorBlockPolicies", policies);
        enabled->click();
        QVERIFY(f.store.setting("sponsorBlock").toBool());
        f.store.setSetting("sponsorBlock", false);
        QVERIFY(!enabled->isChecked());
        QCOMPARE(f.store.setting("sponsorBlockPolicies").toMap(), policies);
        search->setText("local recommendations");
        QVERIFY(recommendations->isVisible() && !segments->isVisible());
        recommendations->click();
        QCOMPARE(services.size(), 1);
        QCOMPARE(services.takeFirst().first().toString(), "recommendation-settings");
    }

    void sidebarEditorProtectsTheStartupPage() {
        Fixture f;
        auto *startup = f.control<QComboBox>("startupPage");
        QVERIFY(startup);
        QCOMPARE(startup->currentData().toString(), "home");
        QVERIFY(startup->findData("settings") < 0);
        startup->setCurrentIndex(startup->findData("music"));
        QCOMPARE(f.store.setting("startupPage").toString(), "music");
        auto *dialog = f.open("sidebarOrder");
        QVERIFY(dialog);
        auto *list = dialog->findChild<QListWidget *>();
        auto *up = dialog->findChild<QPushButton *>("moveUp");
        QVERIFY(list && up);
        auto *music = row(list, "music");
        auto *home = row(list, "home");
        QVERIFY(music && home);
        QVERIFY(!music->flags().testFlag(Qt::ItemIsUserCheckable));
        home->setCheckState(Qt::Unchecked);
        list->setCurrentItem(music);
        const auto position = list->currentRow();
        QVERIFY(position > 0);
        up->click();
        QCOMPARE(list->currentRow(), position - 1);
        dialog->accept();
        QCOMPARE(f.store.setting("sidebarOrder").toStringList().indexOf("music"), position - 1);
        QCOMPARE(f.store.setting("hiddenSidebarItems").toStringList(), QStringList{"home"});
        QVERIFY(startup->findData("home") < 0);
        dialog = f.open("sidebarOrder");
        QVERIFY(dialog);
        auto *buttons = dialog->findChild<QDialogButtonBox *>();
        QVERIFY(buttons);
        buttons->button(QDialogButtonBox::RestoreDefaults)->click();
        dialog->accept();
        QVERIFY(f.store.setting("hiddenSidebarItems").toStringList().isEmpty());
        QCOMPARE(startup->currentData().toString(), "music");
        QVERIFY(startup->findData("home") >= 0);
    }

    void sectionAndPlaylistChangesRequireSave() {
        Fixture f;
        auto *dialog = f.open("homeSections");
        QVERIFY(dialog);
        auto *list = dialog->findChild<QListWidget *>();
        QVERIFY(list && row(list, "topics") && row(list, "continueWatching") && row(list, "offline"));
        QCOMPARE(row(list, "topics")->checkState(), Qt::Checked);
        QCOMPARE(row(list, "continueWatching")->checkState(), Qt::Unchecked);
        row(list, "continueWatching")->setCheckState(Qt::Checked);
        dialog->reject();
        QVERIFY(!f.store.setting("homeSections").isValid());
        dialog = f.open("musicSections");
        QVERIFY(dialog);
        list = dialog->findChild<QListWidget *>();
        QVERIFY(list && row(list, "rediscover") && row(list, "playlists"));
        for (int i = 0; i < list->count(); ++i)
            list->item(i)->setCheckState(Qt::Unchecked);
        dialog->accept();
        QVERIFY(f.store.setting("musicSections").isValid());
        QVERIFY(f.store.setting("musicSections").toStringList().isEmpty());
        auto *shortcuts = f.control<QPushButton>("musicPlaylistShortcuts");
        QVERIFY(shortcuts && !shortcuts->isEnabled());
        dialog = f.open("musicSections");
        QVERIFY(dialog);
        list = dialog->findChild<QListWidget *>();
        QVERIFY(list && row(list, "playlists"));
        row(list, "playlists")->setCheckState(Qt::Checked);
        dialog->accept();
        QCOMPARE(f.store.setting("musicSections").toStringList(), QStringList{"playlists"});
        QVERIFY(shortcuts->isEnabled());
        MediaItem playlist;
        playlist.kind = Kind::Playlist;
        playlist.id = "playlist:Evening";
        playlist.title = "Evening";
        f.store.save("playlists", playlist);
        dialog = f.open("musicPlaylistShortcuts");
        QVERIFY(dialog);
        list = dialog->findChild<QListWidget *>();
        QVERIFY(list && row(list, playlist.id));
        row(list, playlist.id)->setCheckState(Qt::Checked);
        dialog->accept();
        QCOMPARE(f.store.setting("musicPlaylistShortcuts").toStringList(), QStringList{playlist.id});
        dialog = f.open("musicSections");
        QVERIFY(dialog);
        QVERIFY(f.store.switchProfile(f.store.addProfile("Second")));
        QVERIFY(!dialog->isVisible());
        QVERIFY(!f.store.setting("musicSections").isValid());
    }

    void removeInactiveAlertsWithoutReconnecting() {
        Fixture f;
        f.store.setInstances({{"fixture", "Fixture", QUrl("https://fixture.invalid"), {}}});
        MediaItem item;
        item.kind = Kind::Channel;
        item.id = "channel1";
        item.title = "Test & <channel>";
        item.instanceId = "fixture";
        item.isPublic = true;
        QVERIFY(setNotificationEnabled(f.store, item, true));
        f.store.setInstances({});
        QSignalSpy queries(&f.app, &App::queryRequested);
        auto *dialog = f.open("notificationTargets");
        QVERIFY(dialog);
        auto *list = dialog->findChild<QListWidget *>();
        auto *remove = dialog->findChild<QPushButton *>("removeAlert");
        QVERIFY(list && remove && remove->isEnabled());
        QCOMPARE(list->count(), 1);
        QVERIFY(list->item(0)->text().contains(item.title));
        QVERIFY(list->item(0)->text().contains("Paused"));
        remove->click();
        QCOMPARE(f.store.count("notificationTargets"), 0);
        QCOMPARE(list->count(), 0);
        QVERIFY(!remove->isEnabled());
        QVERIFY(queries.isEmpty());
    }
};

QTEST_MAIN(SettingsTest)
#include "SettingsTest.moc"
