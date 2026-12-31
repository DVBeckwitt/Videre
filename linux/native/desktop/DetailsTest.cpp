#include "Details.h"
#include "Theme.h"
#include "core/sources.h"
#include "core/watch.h"
#include <QComboBox>
#include <QDialogButtonBox>
#include <QInputDialog>
#include <QJsonArray>
#include <QLabel>
#include <QLineEdit>
#include <QListView>
#include <QListWidget>
#include <QMenu>
#include <QMessageBox>
#include <QPlainTextEdit>
#include <QPushButton>
#include <QSignalSpy>
#include <QTabWidget>
#include <QTemporaryDir>
#include <QTest>
#include <QTextBrowser>
#include <QToolButton>

using namespace videre;

namespace {

MediaItem video(const QString &id = "testvideo01") {
    MediaItem item;
    item.id = id;
    item.title = "A <b>title</b> & friends";
    item.author = "Artist & co.";
    item.authorId = "channel01";
    item.instanceId = "fixture";
    item.durationMs = 240000;
    return item;
}

QPushButton *button(QWidget &view, const QString &label) {
    for (auto *candidate : view.findChildren<QPushButton *>())
        if (candidate->isVisible() && candidate->text() == label)
            return candidate;
    return nullptr;
}

template <typename T>
T *control(QWidget &view, const QString &name) {
    for (auto *candidate : view.findChildren<T *>())
        if (candidate->accessibleName() == name)
            return candidate;
    return nullptr;
}

struct Fixture {
    QTemporaryDir root;
    Store store{root.path()};
    App app{store};
    Details view{app};
    QSignalSpy queries{&app, &App::queryRequested};
    QSignalSpy cancelled{&app, &App::cancelRequested};
    QTabWidget *tabs = view.findChild<QTabWidget *>();

    Fixture() {
        view.resize(850, 520);
        view.show();
    }

    Query query() const { return queries.last().last().value<Query>(); }
    quint64 id() const { return queries.last().first().toULongLong(); }
    void respond(const Result &result) { emit app.queryFinished(id(), result); }
};

}

class DetailsTest : public QObject {
    Q_OBJECT
private slots:
    void initTestCase() { applyTheme("dark"); }

    void onlyApprovedPublicVideosCarryMetadataFallbackEvidence() {
        Fixture f;
        auto item = video();
        item.isPublic = true;
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        QCOMPARE(f.query().instanceId, item.instanceId);
        QVERIFY(f.query().options.value("knownPublic").toBool());
        QCOMPARE(f.query().options.value("knownPublicId").toString(), item.id);
        item.extra["authenticated"] = true;
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 2);
        QVERIFY(!f.query().options.contains("knownPublic"));
        item.extra = {};
        item.isPublic = false;
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 3);
        QVERIFY(!f.query().options.contains("knownPublicId"));
        item.isPublic = true;
        item.instanceId.clear();
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 4);
        QVERIFY(!f.query().options.contains("knownPublic"));
    }

    void keyboardActionsAndSafeMetadata() {
        Fixture f;
        QSignalSpy actions(&f.view, &Details::actionRequested);
        QSignalSpy subscription(&f.view, &Details::subscribe);
        auto item = video();
        item.title += QString(250, 'A');
        item.author += QString(250, 'B');
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        QCOMPARE(f.query().type, QueryType::Video);
        QCOMPARE(f.query().instanceId, item.instanceId);
        item.description = "<img src='https://fixture.invalid/tracker'>\n0:12 Intro";
        item.extra["viewCount"] = 12345;
        Result response;
        response.items = {item, video("testvideo02")};
        f.respond(response);
        auto *description = control<QTextBrowser>(f.view, "Description");
        QVERIFY(description);
        QCOMPARE(description->toPlainText(), item.description);
        auto *play = button(f.view, "Play");
        auto *subscribe = button(f.view, "Subscribe");
        QVERIFY(play && subscribe);
        for (const QSize size : {QSize(490, 310), QSize(1380, 890), QSize(420, 290)}) {
            f.view.resize(size);
            QCoreApplication::processEvents();
            QCOMPARE(f.view.size(), size);
            QVERIFY(f.view.rect().contains(subscribe->mapTo(&f.view, subscribe->rect().bottomRight())));
            QVERIFY(description->viewport()->height() > 0);
        }
        play->setFocus();
        QTest::keyClick(play, Qt::Key_Space);
        QCOMPARE(actions.size(), 1);
        QCOMPARE(actions.first().first().toString(), "play");
        QCOMPARE(actions.first().last().value<MediaItem>().description, item.description);
        QTest::mouseClick(subscribe, Qt::LeftButton);
        QCOMPARE(subscription.size(), 1);
        QVERIFY(subscription.first().last().toBool());
        auto creator = subscription.first().first().value<MediaItem>();
        QCOMPARE(creator.id, item.authorId);
        QCOMPARE(creator.kind, Kind::Channel);
        f.store.save("subscriptions", creator);
        QCOMPARE(subscribe->text(), "Unsubscribe");
        f.tabs->setCurrentIndex(1);
        auto *results = f.tabs->currentWidget()->findChild<QListView *>("catalogResults");
        QVERIFY(results && results->isVisible());
        QCOMPARE(results->model()->rowCount(), 1);
        QCOMPARE(results->model()->index(0, 0).data(Qt::DisplayRole).toString(), response.items.at(1).title);
    }

    void commentsAreLazyPaginatedAndRetryable() {
        Fixture f;
        auto item = video();
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        Result metadata;
        metadata.items = {item};
        f.respond(metadata);
        QTRY_COMPARE(f.queries.size(), 1);
        f.tabs->setCurrentIndex(2);
        QTRY_COMPARE(f.queries.size(), 2);
        QCOMPARE(f.query().type, QueryType::Comments);
        QCOMPARE(f.query().options.value("sort").toString(), "top");
        MediaItem comment;
        comment.kind = Kind::Comment;
        comment.title = "Reviewer";
        comment.authorId = "author-id";
        comment.description = "First <script> & 0:30";
        comment.extra["replies"] = QJsonObject{{"continuation", "thread"}};
        Result page;
        page.items = {comment};
        page.continuation = "second";
        f.respond(page);
        auto *comments = control<QTextBrowser>(f.view, "Comments");
        QVERIFY(comments);
        QVERIFY(comments->toPlainText().contains(comment.description));
        QVERIFY(comments->toPlainText().contains("View replies"));
        auto *more = button(f.view, "Load more");
        QVERIFY(more);
        more->click();
        QTRY_COMPARE(f.queries.size(), 3);
        QCOMPARE(f.query().continuation, "second");
        Result error;
        error.error = "Offline";
        f.respond(error);
        QCOMPARE(more->text(), "Try again");
        more->click();
        QTRY_COMPARE(f.queries.size(), 4);
        QCOMPARE(f.query().continuation, "second");
        page.continuation.clear();
        page.items.first().description = "Second response";
        f.respond(page);
        QVERIFY(comments->toPlainText().contains("Second response"));
        QVERIFY(comments->toPlainText().contains(comment.description));
        QVERIFY(more->isHidden());
        emit comments->anchorClicked(QUrl("replies:0"));
        QTRY_COMPARE(f.queries.size(), 5);
        QCOMPARE(f.query().continuation, "thread");
        auto *dialog = f.view.findChild<QDialog *>();
        QVERIFY(dialog);
        const auto replyId = f.id();
        dialog->reject();
        QVERIFY(f.cancelled.contains({QVariant::fromValue(replyId)}));
        f.tabs->setCurrentIndex(0);
        f.tabs->setCurrentIndex(2);
        QCOMPARE(f.id(), replyId);
        auto *sort = control<QComboBox>(f.view, "Sort comments");
        QVERIFY(sort);
        QTest::keyClick(sort, Qt::Key_Down);
        QTRY_COMPARE(f.queries.size(), 6);
        QCOMPARE(f.query().options.value("sort").toString(), "new");
        QVERIFY(f.query().continuation.isEmpty());
    }

    void transcriptAndStaleResponses() {
        Fixture f;
        auto item = video();
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        auto first = f.id();
        f.view.showVideo(video("testvideo02"));
        QTRY_COMPARE(f.queries.size(), 2);
        QVERIFY(f.cancelled.contains({QVariant::fromValue(first)}));
        Result page;
        page.items = {item};
        emit f.app.queryFinished(first, page);
        auto *description = control<QTextBrowser>(f.view, "Description");
        QVERIFY(description);
        QCOMPARE(description->toPlainText(), "Loading…");
        Result offline;
        offline.error = "Offline";
        f.respond(offline);
        QCOMPARE(description->toPlainText(), "Offline");
        auto *retry = button(f.view, "Try again");
        QVERIFY(retry);
        retry->click();
        QTRY_COMPARE(f.queries.size(), 3);
        item = video("testvideo02");
        item.extra["captions"] = QJsonArray{QJsonObject{{"label", "English"}}};
        item.extra["chapters"] = QJsonArray{QJsonObject{{"title", "Part 1"}, {"startMs", 3000}}};
        page.items = {item};
        f.respond(page);
        QVERIFY(description->toPlainText().contains("0:03"));
        QTRY_COMPARE(f.queries.size(), 3);
        QVERIFY(f.tabs->isTabVisible(3));
        f.tabs->setCurrentIndex(3);
        QTRY_COMPARE(f.queries.size(), 4);
        QCOMPARE(f.query().type, QueryType::Lyrics);
        QCOMPARE(f.query().options.value("label").toString(), "English");
        Result lyrics;
        lyrics.extra["lines"] = QJsonArray{QJsonObject{{"startMs", 4000}, {"text", "Generated words"}}};
        f.respond(lyrics);
        auto *panel = control<QTextBrowser>(f.view, "Transcript");
        QVERIFY(panel);
        QVERIFY(panel->toPlainText().contains("Generated words"));
        auto *save = button(f.view, "Export transcript…");
        QVERIFY(save && save->isEnabled());
        QSignalSpy exports(&PlaybackSources::forApp(f.app), &PlaybackSources::transcriptExportRequested);
        save->click();
        QCOMPARE(exports.size(), 1);
        QCOMPARE(exports.first().at(0).value<MediaItem>().id, item.id);
        QCOMPARE(exports.first().at(1).toJsonArray(), lyrics.extra.value("lines").toArray());
        QCOMPARE(exports.first().at(2).toString(), "English");
        f.tabs->setCurrentIndex(2);
        QTRY_COMPARE(f.queries.size(), 5);
        auto pending = f.id();
        QVERIFY(f.store.switchProfile(f.store.addProfile("Other")));
        QVERIFY(f.cancelled.contains({QVariant::fromValue(pending)}));
        emit f.app.queryFinished(pending, page);
        QVERIFY(panel->toPlainText().isEmpty());
        QVERIFY(description->toPlainText().isEmpty());
        QVERIFY(!save->isEnabled());
        save->click();
        QCOMPARE(exports.size(), 1);
    }

    void transcriptExportFollowsCurrentLanguageAndMedia() {
        Fixture f;
        QSignalSpy exports(&PlaybackSources::forApp(f.app), &PlaybackSources::transcriptExportRequested);
        auto item = video();
        item.extra["captions"] = QJsonArray{QJsonObject{{"label", "One"}}, QJsonObject{{"label", "Two"}}};
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        const auto details = f.id();
        f.tabs->setCurrentIndex(3);
        QTRY_COMPARE(f.queries.size(), 2);
        auto *language = control<QComboBox>(f.view, "Transcript language");
        auto *save = f.view.findChild<QPushButton *>("exportTranscript");
        QVERIFY(language && save && !save->isEnabled());
        const auto first = f.id();
        language->setCurrentIndex(1);
        QTRY_COMPARE(f.queries.size(), 3);
        QVERIFY(f.cancelled.contains({QVariant::fromValue(first)}));
        Result transcript;
        transcript.extra["lines"] = QJsonArray{QJsonObject{{"startMs", 0}, {"endMs", 300}, {"text", "Fixture"}}};
        emit f.app.queryFinished(first, transcript);
        QVERIFY(!save->isEnabled());
        f.respond(transcript);
        QVERIFY(save->isEnabled());
        Result page;
        page.items = {item};
        emit f.app.queryFinished(details, page);
        QCOMPARE(language->currentText(), "Two");
        save->click();
        QCOMPARE(exports.size(), 1);
        QCOMPARE(exports.first().last().toString(), "Two");

        language->setCurrentIndex(0);
        QVERIFY(!save->isEnabled());
        QTRY_COMPARE(f.queries.size(), 4);
        Result failed;
        failed.error = "Offline";
        f.respond(failed);
        QVERIFY(!save->isEnabled());
        auto *retry = button(f.view, "Try again");
        QVERIFY(retry);
        retry->click();
        QTRY_COMPARE(f.queries.size(), 5);
        f.respond({});
        QVERIFY(!save->isEnabled());
        language->setCurrentIndex(1);
        QTRY_COMPARE(f.queries.size(), 6);
        f.respond(transcript);
        QVERIFY(save->isEnabled());
        f.view.showVideo(video("testvideo02"));
        QVERIFY(!save->isEnabled());
        save->click();
        QCOMPARE(exports.size(), 1);
    }

    void songLyricsRequireExplicitAction() {
        Fixture f;
        QSignalSpy requests(&PlaybackSources::forApp(f.app), &PlaybackSources::lyricsRequested);
        auto *more = control<QToolButton>(f.view, "More actions");
        QVERIFY(more && more->menu());
        const auto lyricsAction = [menu = more->menu()]() -> QAction * {
            menu->popup(menu->mapToGlobal(QPoint{}));
            menu->hide();
            for (auto *action : menu->actions())
                if (action->text() == "Lyrics…")
                    return action;
            return nullptr;
        };
        f.view.showVideo(video());
        QVERIFY(!lyricsAction());
        auto song = video("testtrack01");
        song.kind = Kind::Song;
        f.view.showVideo(song);
        auto *action = lyricsAction();
        QVERIFY(action);
        QVERIFY(requests.isEmpty());
        action->trigger();
        QCOMPARE(requests.size(), 1);
        QCOMPARE(requests.first().first().value<MediaItem>().id, song.id);
    }

    void channelNotificationsRequireExplicitOptInOnTheSelectedInstance() {
        Fixture f;
        f.store.setInstances({{"fixture", "Fixture", QUrl("https://fixture.invalid"), {}}});
        auto *more = control<QToolButton>(f.view, "More actions");
        QVERIFY(more && more->menu());
        const auto bell = [menu = more->menu()]() -> QAction * {
            menu->popup(menu->mapToGlobal(QPoint{}));
            menu->hide();
            for (auto *action : menu->actions())
                if (action->text() == "Notify about new videos")
                    return action;
            return nullptr;
        };
        auto item = video("fixtureChannel");
        item.kind = Kind::Channel;
        f.view.showChannel(item);
        QVERIFY(!bell());
        item.isPublic = true;
        f.view.showChannel(item);
        auto *action = bell();
        QVERIFY(action && action->isCheckable() && !action->isChecked());
        QCOMPARE(f.store.count("notificationTargets"), 0);
        action->trigger();
        QCOMPARE(f.store.count("notificationTargets"), 1);
        action = bell();
        QVERIFY(action && action->isChecked());
        action->trigger();
        QCOMPARE(f.store.count("notificationTargets"), 0);
        item.instanceId = "unselected";
        f.view.showChannel(item);
        QVERIFY(!bell());
    }

    void channelVideoSortIsScopedAndRestartsPagination() {
        Fixture f;
        auto channel = video("channel-id");
        channel.kind = Kind::Channel;
        f.view.showChannel(channel);
        QTRY_COMPARE(f.queries.size(), 1);
        auto *section = control<QComboBox>(f.view, "Channel section");
        auto *sort = control<QComboBox>(f.view, "Sort videos by");
        QVERIFY(section && sort && !sort->isVisible());
        QTest::keyClick(section, Qt::Key_Down);
        QTRY_COMPARE(f.queries.size(), 2);
        QVERIFY(sort->isVisible());
        QCOMPARE(f.query().options.value("tab").toString(), "videos");
        QCOMPARE(f.query().options.value("sort").toString(), "newest");
        Result page;
        page.items = {video()};
        page.continuation = "next";
        f.respond(page);
        auto *more = button(f.view, "Load more");
        QVERIFY(more);
        more->click();
        QTRY_COMPARE(f.queries.size(), 3);
        const auto pending = f.id();
        QTest::keyClick(sort, Qt::Key_Down);
        QTRY_COMPARE(f.queries.size(), 4);
        QVERIFY(f.cancelled.contains({QVariant::fromValue(pending)}));
        QCOMPARE(f.query().page, 1);
        QVERIFY(f.query().continuation.isEmpty());
        QCOMPARE(f.query().options.value("sort").toString(), "oldest");
        QTest::keyClick(sort, Qt::Key_End);
        QTRY_COMPARE(f.queries.size(), 5);
        QCOMPARE(f.query().options.value("sort").toString(), "popular");
        auto *search = control<QLineEdit>(f.view, "Search this channel");
        QVERIFY(search);
        QTest::keyClicks(search, "term");
        QTest::keyClick(search, Qt::Key_Return);
        QTRY_COMPARE(f.queries.size(), 6);
        QVERIFY(!sort->isVisible());
        QVERIFY(!f.query().options.contains("sort"));
        QTest::keyClick(section, Qt::Key_Down);
        QTRY_COMPARE(f.queries.size(), 7);
        QCOMPARE(f.query().options.value("tab").toString(), "shorts");
        QVERIFY(!f.query().options.contains("sort"));
    }

    void playlistAttributionRequiresTheOriginalTrustedPlaybackContext() {
        Fixture f;
        QSignalSpy actions(&f.view, &Details::actionRequested);
        auto item = video();
        item.isPublic = true;
        item.extra["playlistId"] = "PLexample";
        item.extra["playlistTitle"] = "A & B";
        auto detail = video();
        detail.isPublic = true;
        detail.title = "Refreshed recording";
        Result metadata;
        metadata.items = {detail};
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        f.respond(metadata);
        auto *play = button(f.view, "Play");
        QVERIFY(play);
        play->click();
        QCOMPARE(actions.size(), 1);
        const auto refreshed = actions.last().last().value<MediaItem>();
        QCOMPARE(refreshed.title, detail.title);
        QCOMPARE(refreshed.extra.value("playlistId").toString(), "PLexample");
        QCOMPARE(refreshed.extra.value("playlistTitle").toString(), "A & B");

        item.extra["playlistId"] = "IVPprivate";
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 2);
        f.respond(metadata);
        play->click();
        QCOMPARE(actions.size(), 2);
        QVERIFY(!actions.last().last().value<MediaItem>().extra.contains("playlistId"));
        item.extra["playlistId"] = "local:example";
        f.store.setSetting("incognito", true);
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 3);
        f.respond(metadata);
        play->click();
        QCOMPARE(actions.size(), 3);
        QVERIFY(!actions.last().last().value<MediaItem>().extra.contains("playlistId"));
        QVERIFY(!actions.last().last().value<MediaItem>().extra.contains("playlistTitle"));
    }

    void metadataCannotDropPrivacyExclusionsForWatchServices() {
        Fixture f;
        QSignalSpy actions(&f.view, &Details::actionRequested);
        int lookups = 0;
        WatchServices::forApp(f.app).lookup = [&](const MediaItem &, bool, bool) {
            ++lookups;
            return WatchData{};
        };
        auto item = video();
        item.isPublic = true;
        Result metadata;
        metadata.items = {item};
        item.extra["authenticated"] = true;
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        f.respond(metadata);
        QCOMPARE(lookups, 0);
        auto *play = button(f.view, "Play");
        QVERIFY(play);
        play->click();
        QCOMPARE(actions.size(), 1);
        QVERIFY(!actions.last().last().value<MediaItem>().isPublic);
        item.extra = {{"isListed", false}};
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 2);
        f.respond(metadata);
        QCOMPARE(lookups, 0);
        play->click();
        QCOMPARE(actions.size(), 2);
        QVERIFY(!actions.last().last().value<MediaItem>().isPublic);
    }

    void watchServicesAffectOnlyVisiblePublicPresentation() {
        Fixture f;
        auto &service = WatchServices::forApp(f.app);
        int lookups = 0;
        bool thumbs = false;
        WatchData replacement;
        replacement.title = "Community title";
        replacement.thumbnail = QImage(32, 18, QImage::Format_RGB32);
        replacement.thumbnail.fill(Qt::red);
        replacement.dislikes = 11;
        replacement.estimatedLikes = 22;
        service.lookup = [&](const MediaItem &, bool details, bool images) {
            ++lookups;
            thumbs = details && images;
            return replacement;
        };
        auto item = video();
        f.view.showVideo(item);
        QCOMPARE(lookups, 0);
        item.isPublic = true;
        item.extra["authenticated"] = true;
        f.view.showVideo(item);
        QCOMPARE(lookups, 0);
        item.extra = {};
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        QVERIFY(thumbs);
        auto *title = f.view.findChild<QLabel *>("title");
        auto *stats = f.view.findChild<QLabel *>("muted");
        auto *art = f.view.findChild<QWidget *>("detailArtwork");
        QVERIFY(title && stats && art);
        QCOMPARE(title->text(), replacement.title);
        QVERIFY(stats->text().contains("11 estimated dislikes"));
        QVERIFY(stats->text().contains("22 estimated likes"));
        const auto image = art->grab().toImage();
        QCOMPARE(image.pixelColor(image.rect().center()), QColor(Qt::red));
        item.extra["likeCount"] = 7;
        Result details;
        details.items = {item};
        f.respond(details);
        QVERIFY(stats->text().contains("7 likes"));
        QVERIFY(!stats->text().contains("estimated likes"));
        QSignalSpy actions(&f.view, &Details::actionRequested);
        auto *play = button(f.view, "Play");
        QVERIFY(play);
        play->click();
        QCOMPARE(actions.size(), 1);
        QCOMPARE(actions.first().last().value<MediaItem>().title, item.title);
        replacement = {};
        emit service.changed("another");
        QCOMPARE(title->text(), "Community title");
        emit service.changed(item.id);
        QCOMPARE(title->text(), item.title);
        QVERIFY(!stats->text().contains("dislikes"));
        const auto restored = art->grab().toImage();
        QVERIFY(restored.pixelColor(restored.rect().center()) != QColor(Qt::red));
        f.view.hide();
        const int before = lookups;
        emit service.changed({});
        QCOMPARE(lookups, before);
        f.store.setSetting("showThumbnails", false);
        f.view.show();
        QVERIFY(!thumbs);
        QVERIFY(!art->isVisible());
        QCOMPARE(f.queries.size(), 1);
    }

    void artistSectionsAndSearch() {
        Fixture f;
        MediaItem artist;
        artist.kind = Kind::Artist;
        artist.id = "artist-id";
        artist.title = "Fixture artist";
        artist.description = "<p>Plain text</p>";
        f.view.showChannel(artist);
        QTRY_COMPARE(f.queries.size(), 1);
        QCOMPARE(f.query().type, QueryType::Artist);
        Result profile;
        profile.extra["channel"] = artist.toJson();
        profile.items = {video()};
        profile.continuation = "uploads";
        f.respond(profile);
        QVERIFY(!f.tabs->isTabVisible(2));
        QVERIFY(!button(f.view, "Play"));
        auto *next = button(f.view, "Load more");
        QVERIFY(next);
        next->click();
        QTRY_COMPARE(f.queries.size(), 2);
        QCOMPARE(f.query().continuation, "uploads");
        QCOMPARE(f.query().options.value("tab").toString(), "videos");
        auto *section = control<QComboBox>(f.view, "Channel section");
        QVERIFY(section);
        QTest::keyClick(section, Qt::Key_End);
        QTRY_COMPARE(f.queries.size(), 3);
        QCOMPARE(f.query().options.value("tab").toString(), "releases");
        auto *search = control<QLineEdit>(f.view, "Search this channel");
        QVERIFY(search);
        const auto old = f.id();
        QTest::keyClicks(search, "example");
        QTest::keyClick(search, Qt::Key_Return);
        QTRY_COMPARE(f.queries.size(), 4);
        QVERIFY(f.cancelled.contains({QVariant::fromValue(old)}));
        QCOMPARE(f.query().text, "example");
        QCOMPARE(f.query().options.value("tab").toString(), "search");
    }

    void notesCapturePositionAndFollowTheProfile() {
        Fixture f;
        PlayerState state;
        state.status = PlaybackStatus::Paused;
        state.item = video();
        state.positionMs = 12345;
        state.seekable = true;
        f.app.updateState(state);
        f.view.showVideo(state.item);
        f.tabs->setCurrentIndex(4);
        auto *add = button(f.view, "Add note");
        QVERIFY(add);
        add->click();
        auto *dialog = QApplication::activeModalWidget();
        QVERIFY(dialog);
        auto *editor = dialog->findChild<QPlainTextEdit *>();
        auto *buttons = dialog->findChild<QDialogButtonBox *>();
        QVERIFY(editor && buttons);
        auto *save = buttons->button(QDialogButtonBox::Save);
        QVERIFY(!save->isEnabled());
        editor->setPlainText("Check the transition");
        save->click();
        QCOMPARE(f.store.count("notes"), 1);
        auto note = f.store.items("notes").first();
        QCOMPARE(note.extra.value("videoId").toString(), state.item.id);
        QCOMPARE(note.extra.value("positionMs").toInteger(), 12345);
        auto *panel = control<QTextBrowser>(f.view, "Video notes");
        QVERIFY(panel);
        QVERIFY(panel->toPlainText().contains("Check the transition"));
        QSignalSpy seek(&f.app, &App::seekRequested);
        emit panel->anchorClicked(QUrl("timestamp:12345"));
        QCOMPARE(seek.size(), 1);
        QCOMPARE(seek.first().first().toLongLong(), 12345);
        emit panel->anchorClicked(QUrl("edit:0"));
        dialog = QApplication::activeModalWidget();
        QVERIFY(dialog);
        dialog->findChild<QPlainTextEdit *>()->setPlainText("Updated note");
        dialog->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Save)->click();
        QCOMPARE(f.store.count("notes"), 1);
        QCOMPARE(f.store.items("notes").first().id, note.id);
        const auto backup = f.store.exportProfile();
        QVERIFY(f.store.switchProfile(f.store.addProfile("Second")));
        QCOMPARE(f.store.count("notes"), 0);
        QVERIFY(panel->toPlainText().isEmpty());
        QString error;
        QVERIFY2(f.store.importProfile(backup, true, &error), qPrintable(error));
        f.view.showVideo(state.item);
        f.tabs->setCurrentIndex(4);
        QVERIFY(panel->toPlainText().contains("Updated note"));
        emit panel->anchorClicked(QUrl("edit:0"));
        dialog = QApplication::activeModalWidget();
        QVERIFY(dialog);
        auto *remove = button(*dialog, "Delete");
        QVERIFY(remove);
        remove->click();
        auto *confirm = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
        QVERIFY(confirm);
        confirm->button(QMessageBox::Cancel)->click();
        QCOMPARE(f.store.count("notes"), 1);
        remove->click();
        confirm = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
        QVERIFY(confirm);
        confirm->button(QMessageBox::Yes)->click();
        QCOMPARE(f.store.count("notes"), 0);
        QVERIFY(!panel->toPlainText().contains("Updated note"));
    }

    void preferencesSuppressArtworkAndOptionalTabs() {
        Fixture f;
        f.store.setSetting("showComments", false);
        f.store.setSetting("showRelated", false);
        f.store.setSetting("showThumbnails", false);
        QSignalSpy images(&f.app, &App::imageRequested);
        auto item = video();
        item.thumbnail = QUrl("https://fixture.invalid/art");
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        Result page;
        item.thumbnail = QUrl("https://fixture.invalid/other");
        page.items = {item, video("testvideo02")};
        f.respond(page);
        QCoreApplication::processEvents();
        QCOMPARE(images.size(), 0);
        QVERIFY(!f.tabs->isTabVisible(1));
        QVERIFY(!f.tabs->isTabVisible(2));
        QCOMPARE(f.tabs->currentIndex(), 0);
    }

    void profileEditorAddsRenamesAndRemoves() {
        Fixture f;
        auto *profiles = showProfiles(f.app, &f.view);
        auto *add = button(*profiles, "Add");
        auto *rename = button(*profiles, "Rename");
        auto *remove = button(*profiles, "Remove");
        QVERIFY(add && rename && remove);
        const auto initial = f.store.profileId();
        add->click();
        auto *input = qobject_cast<QInputDialog *>(QApplication::activeModalWidget());
        QVERIFY(input);
        input->setTextValue("New local profile");
        input->accept();
        QCOMPARE(f.store.profiles().size(), 2);
        const auto id = f.store.profiles().key("New local profile");
        QVERIFY(!id.isEmpty());
        QCOMPARE(f.store.profileId(), initial);
        rename->click();
        input = qobject_cast<QInputDialog *>(QApplication::activeModalWidget());
        QVERIFY(input);
        input->setTextValue("Renamed");
        input->accept();
        QCOMPARE(f.store.profiles().value(id), "Renamed");
        remove->click();
        auto *message = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
        QVERIFY(message);
        message->button(QMessageBox::Yes)->click();
        QCOMPARE(f.store.profiles().size(), 1);
        QCOMPARE(f.store.profileId(), initial);
        QVERIFY(!remove->isEnabled());
    }

    void profilesRequireRemovalConfirmation() {
        Fixture f;
        const auto initial = f.store.profileId();
        const auto other = f.store.addProfile("Other");
        f.store.save("favorites", video());
        showProfiles(f.app, &f.view);
        auto *list = f.view.findChild<QListWidget *>();
        QVERIFY(list);
        QCOMPARE(list->count(), 2);
        auto *remove = button(f.view, "Remove");
        QVERIFY(remove);
        QVERIFY(!remove->isEnabled());
        list->setCurrentRow(1 - list->currentRow());
        QVERIFY(remove->isEnabled());
        remove->click();
        auto *message = f.view.findChild<QMessageBox *>();
        QVERIFY(message);
        QCOMPARE(message->textFormat(), Qt::PlainText);
        QVERIFY(message->defaultButton() == message->button(QMessageBox::Cancel));
        QVERIFY(message->text().contains("downloads and cached podcasts"));
        QVERIFY(message->text().contains("permanently deleted"));
        QVERIFY(message->text().contains("Exported files and linked local music folders will remain untouched"));
        message->reject();
        QVERIFY(f.store.profiles().contains(other));
        auto *switchProfile = button(f.view, "Switch");
        QVERIFY(switchProfile);
        switchProfile->click();
        QCOMPARE(f.store.profileId(), other);
        QCOMPARE(f.store.count("favorites"), 0);
        QVERIFY(f.store.switchProfile(initial));
        QCOMPARE(f.store.count("favorites"), 1);
    }
};

QTEST_MAIN(DetailsTest)
#include "DetailsTest.moc"
