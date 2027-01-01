#include "Details.h"
#include "Theme.h"
#include "core/community.h"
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
#include <QScrollArea>
#include <QScrollBar>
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

PlayerState playingSponsorCut(MediaItem item) {
    item.extra["sponsorSegmentsRemoved"] = true;
    item.extra["downloaded"] = true;
    item.durationMs -= 30000;
    PlayerState state;
    state.item = item;
    state.status = PlaybackStatus::Playing;
    state.seekable = state.hasVideo = true;
    state.durationMs = item.durationMs;
    state.positionMs = 12345;
    return state;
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

    Fixture() {
        view.resize(850, 520);
        view.show();
    }

    Query query() const { return queries.last().last().value<Query>(); }
    quint64 id() const { return queries.last().first().toULongLong(); }
    void respond(const Result &result) { emit app.queryFinished(id(), result); }

    bool sectionVisible(const QString &name) {
        auto *toggle = control<QToolButton>(view, name);
        return toggle && toggle->isVisible();
    }

    bool toggleSection(const QString &name) {
        auto *toggle = control<QToolButton>(view, name);
        if (!toggle || !toggle->isVisible() || !toggle->isEnabled())
            return false;
        const bool wasOpen = toggle->isChecked();
        toggle->click();
        return toggle->isChecked() != wasOpen;
    }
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
        auto *results = f.view.findChild<QListView *>("catalogResults");
        QVERIFY(results && results->isVisible());
        QCOMPARE(results->model()->rowCount(), 1);
        QCOMPARE(results->model()->index(0, 0).data(Qt::DisplayRole).toString(), response.items.at(1).title);
    }

    void creatorSubscriptionKeepsOnlyPublicCatalogOrigins() {
        Fixture f;
        QSignalSpy subscriptions(&f.view, &Details::subscribe);
        auto item = video("catalog-recording");
        item.author = "A different display name";
        item.authorId = "UCabcdefghijklmnopqrstuv";
        item.isPublic = true;
        auto check = [&](const MediaItem &source, bool publicCreator) {
            f.view.showVideo(source);
            auto *subscribe = button(f.view, "Subscribe");
            QVERIFY(subscribe);
            subscribe->click();
            QCOMPARE(subscriptions.size(), 1);
            const auto creator = subscriptions.takeFirst().first().value<MediaItem>();
            QCOMPARE(creator.kind, source.isAudio() ? Kind::Artist : Kind::Channel);
            QCOMPARE(creator.id, item.authorId);
            QCOMPARE(creator.title, item.author);
            QCOMPARE(creator.instanceId, item.instanceId);
            QCOMPARE(creator.isPublic, publicCreator);
            QVERIFY(creator.url.isEmpty());
        };
        check(item, true);
        item.kind = Kind::Song;
        check(item, true);
        item.kind = Kind::Video;
        item.isPublic = false;
        check(item, false);
        item.isPublic = true;
        for (const auto key : {"authenticated", "isListed", "private", "isUnlisted", "openedFile", "libraryPath"}) {
            item.extra = {{key, QString::fromLatin1(key) != "isListed"}};
            check(item, false);
        }
        item.extra = {};
        item.url = QUrl::fromLocalFile("/fixture/video.mp4");
        check(item, false);
        item.url = QUrl("https://fixture.invalid/stream");
        check(item, false);
        item.url.clear();
        item.kind = Kind::LocalAudio;
        check(item, false);
    }

    void publicMetadataCannotPromotePinnedOrRestrictedCreators() {
        Fixture f;
        QSignalSpy subscriptions(&f.view, &Details::subscribe);
        auto item = video();
        item.authorId = "UCabcdefghijklmnopqrstuv";
        auto detail = item;
        detail.isPublic = true;
        detail.title = "Public metadata";
        Result metadata;
        metadata.items = {detail};
        auto check = [&](const MediaItem &source, const Result &response, bool isPublic) {
            f.queries.clear();
            f.view.showVideo(source);
            QTRY_COMPARE(f.queries.size(), 1);
            QVERIFY(!f.query().options.contains("knownPublic"));
            f.respond(response);
            auto *subscribe = button(f.view, "Subscribe");
            QVERIFY(subscribe);
            subscribe->click();
            QCOMPARE(subscriptions.size(), 1);
            const auto creator = subscriptions.takeFirst().first().value<MediaItem>();
            QCOMPARE(creator.id, source.authorId);
            QCOMPARE(creator.instanceId, detail.instanceId);
            QCOMPARE(creator.isPublic, isPublic);
            if (source.extra.value("isUnlisted").toBool() || source.extra.value("private").toBool())
                QCOMPARE(creator.extra.value("isListed"), QJsonValue(false));
        };
        check(item, metadata, false);
        auto mismatch = metadata;
        mismatch.instanceId = "another";
        mismatch.items.first().instanceId = mismatch.instanceId;
        mismatch.items.first().authorId = "UCabcdefghijklmnopqrstu0";
        check(item, mismatch, false);
        mismatch.instanceId.clear();
        check(item, mismatch, false);
        item.instanceId.clear();
        check(item, metadata, true);
        item.instanceId = detail.instanceId;
        item.isPublic = true;
        for (const auto key : {"private", "isUnlisted", "openedFile", "libraryPath"}) {
            item.extra = {{key, true}};
            check(item, metadata, false);
        }
    }

    void restrictedRelatedResultsStayOnTheirOriginalInstance() {
        Fixture f;
        auto item = video();
        item.extra["authenticated"] = true;
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        Result page;
        auto related = video("testvideo02");
        related.isPublic = true;
        related.instanceId.clear();
        page.items = {item, related};
        f.respond(page);
        auto *list = f.view.findChild<QListView *>("catalogResults");
        QVERIFY(list && list->isVisible());
        QCOMPARE(list->model()->rowCount(), 1);
        QSignalSpy activated(&f.view, &Details::activated);
        list->setCurrentIndex(list->model()->index(0, 0));
        QTest::keyClick(list, Qt::Key_Return);
        QCOMPARE(activated.size(), 1);
        const auto result = activated.first().first().value<MediaItem>();
        QCOMPARE(result.instanceId, item.instanceId);
        QVERIFY(!result.isPublic && result.extra.value("authenticated").toBool());

        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 2);
        page.items.last().instanceId = "another";
        f.respond(page);
        QCOMPARE(list->model()->rowCount(), 0);
        auto *description = control<QTextBrowser>(f.view, "Description");
        QVERIFY(description && description->toPlainText().contains("different instance"));
    }

    void restrictedDetailsRequireTheirOriginalInstance() {
        Fixture f;
        f.store.setInstances({{"other", "Other", QUrl("https://fixture.invalid"), {}}});
        QSignalSpy images(&f.app, &App::imageRequested);
        auto item = video();
        item.isPublic = true;
        item.instanceId.clear();
        item.thumbnail = QUrl("https://fixture.invalid/image");
        item.extra = {{"authenticated", true}, {"captions", QJsonArray{QJsonObject{{"label", "English"}}}}};
        f.view.showVideo(item);
        QCoreApplication::processEvents();
        QCOMPARE(f.queries.size(), 0);
        QCOMPARE(images.size(), 0);
        QVERIFY(!button(f.view, "Play") && !button(f.view, "Subscribe"));
        QVERIFY(!f.sectionVisible("Comments"));
        QVERIFY(!f.sectionVisible("Transcript"));
        auto *description = control<QTextBrowser>(f.view, "Description");
        QVERIFY(description && description->toPlainText().contains("original instance"));
        item.kind = Kind::Channel;
        item.extra = {{"isListed", false}};
        f.view.showChannel(item);
        QCoreApplication::processEvents();
        QCOMPARE(f.queries.size(), 0);
        QVERIFY(!button(f.view, "Subscribe"));
        f.view.showVideo(video());
        QTRY_COMPARE(f.queries.size(), 1);
        QVERIFY(button(f.view, "Play") && button(f.view, "Subscribe"));
        auto *more = control<QToolButton>(f.view, "More actions");
        QVERIFY(more && more->isVisible());
    }

    void onlyChannelsUseTabsAndSwitchingPagesClearsTheVideo() {
        Fixture f;
        auto item = video();
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        auto *tabs = f.view.findChild<QTabWidget *>();
        QVERIFY(!tabs || !tabs->isVisible());
        auto *flow = f.view.findChild<QScrollArea *>("flowWatch");
        QVERIFY(flow && flow->isVisible());
        QVERIFY(f.toggleSection("Comments"));
        QTRY_COMPARE(f.queries.size(), 2);
        const auto pending = f.id();
        auto channel = video("channel-id");
        channel.kind = Kind::Channel;
        channel.description = "About the channel";
        f.view.showChannel(channel);
        QTRY_COMPARE(f.queries.size(), 3);
        QCOMPARE(f.query().type, QueryType::Channel);
        QVERIFY(f.cancelled.contains({QVariant::fromValue(pending)}));
        QVERIFY(!f.sectionVisible("Comments"));
        tabs = f.view.findChild<QTabWidget *>();
        QVERIFY(tabs && tabs->isVisible());
        QCOMPARE(tabs->tabText(tabs->currentIndex()), "Browse");
        Result channelPage;
        channelPage.extra["channel"] = channel.toJson();
        channelPage.items = {item};
        f.respond(channelPage);
        tabs->setCurrentIndex(0);
        auto *description = control<QTextBrowser>(f.view, "Description");
        QVERIFY(description && description->isVisible());
        QCOMPARE(description->toPlainText(), channel.description);
        f.view.showVideo(video("testvideo02"));
        QTRY_COMPARE(f.queries.size(), 4);
        QVERIFY(flow->isVisible() && !tabs->isVisible());
        QVERIFY(!description->toPlainText().contains(channel.description));
        QVERIFY(f.toggleSection("Comments"));
        QTRY_COMPARE(f.queries.size(), 5);
        QCOMPARE(f.query().id, "testvideo02");
        MediaItem comment;
        comment.kind = Kind::Comment;
        comment.description = "Old discussion";
        Result stale;
        stale.items = {comment};
        emit f.app.queryFinished(pending, stale);
        auto *comments = control<QTextBrowser>(f.view, "Comments");
        QVERIFY(comments && comments->isVisible());
        QVERIFY(!comments->toPlainText().contains(comment.description));
    }

    void playingVideoShowsDescriptionChaptersAndCommentsTogether() {
        Fixture f;
        QSignalSpy seeks(&f.app, &App::seekRequested);
        QSignalSpy resolves(&f.app, &App::resolveRequested);
        QSignalSpy images(&f.app, &App::imageRequested);
        auto item = video();
        item.thumbnail = QUrl("https://fixture.invalid/art");
        item.description = QString("A line of the description\n").repeated(10) + "Last line";
        item.extra["chapters"] = QJsonArray{QJsonObject{{"startMs", 0}, {"title", "Intro"}},
                                            QJsonObject{{"startMs", 30000}, {"title", "Demo"}}};
        PlayerState state;
        state.item = item;
        state.status = PlaybackStatus::Loading;
        state.durationMs = item.durationMs;
        f.app.updateState(state);
        f.view.showVideo(item, true);
        QCoreApplication::processEvents();
        QVERIFY(f.queries.isEmpty());
        QVERIFY(images.isEmpty());
        QVERIFY(!button(f.view, "Play"));
        auto *artwork = f.view.findChild<QWidget *>("detailArtwork");
        QVERIFY(artwork && !artwork->isVisible());
        state.status = PlaybackStatus::Playing;
        state.seekable = state.hasVideo = true;
        f.app.updateState(state);
        QTRY_COMPARE(f.queries.size(), 1);
        QCOMPARE(f.query().type, QueryType::Comments);
        QCOMPARE(f.query().id, item.id);
        QCOMPARE(f.query().instanceId, item.instanceId);
        MediaItem comment;
        comment.kind = Kind::Comment;
        comment.title = "Viewer";
        comment.description = "See 0:42";
        Result result;
        result.items = {comment};
        f.respond(result);
        auto *flow = f.view.findChild<QScrollArea *>("flowWatch");
        QVERIFY(flow && flow->isVisible());
        auto *description = control<QTextBrowser>(*flow, "Description");
        auto *chapters = flow->findChild<QListWidget *>("watchChapters");
        auto *preview = flow->findChild<QLabel *>("watchCommentPreview");
        QVERIFY(description && description->isVisible());
        QCOMPARE(description->toPlainText(), item.description);
        QVERIFY(chapters && chapters->isVisible());
        QCOMPARE(chapters->count(), 2);
        QVERIFY(preview && preview->isVisible());
        QVERIFY(preview->text().contains(comment.description));
        const int collapsed = description->height();
        QVERIFY(f.toggleSection("Description"));
        QTRY_VERIFY(description->height() > collapsed);
        QVERIFY(chapters->isVisible() && preview->isVisible());
        QVERIFY(f.toggleSection("Description"));
        QTRY_COMPARE(description->height(), collapsed);
        flow->ensureWidgetVisible(chapters);
        const auto target = chapters->visualItemRect(chapters->item(1)).center();
        QVERIFY(chapters->viewport()->rect().contains(target));
        QTest::mouseClick(chapters->viewport(), Qt::LeftButton, {}, target);
        QCOMPARE(seeks.size(), 1);
        QCOMPARE(seeks.last().first().toLongLong(), 30000);
        state.positionMs = 30000;
        f.app.updateState(state);
        auto *current = flow->findChild<QLabel *>("watchCurrentChapter");
        QVERIFY(current && current->text().contains("Demo"));
        chapters->setCurrentRow(0);
        chapters->setFocus();
        QTest::keyClick(chapters, Qt::Key_Return);
        QCOMPARE(seeks.size(), 2);
        QCOMPARE(seeks.last().first().toLongLong(), 0);
        flow->ensureWidgetVisible(preview);
        QTest::mouseClick(preview, Qt::LeftButton);
        QVERIFY(!preview->isVisible());
        auto *comments = control<QTextBrowser>(*flow, "Comments");
        QVERIFY(comments && comments->isVisible());
        QVERIFY(description->isVisible() && chapters->isVisible());
        const auto href = comments->document()->find("0:42").charFormat().anchorHref();
        QCOMPARE(href, "timestamp:42000");
        emit comments->anchorClicked(QUrl(href));
        QCOMPARE(seeks.size(), 3);
        QCOMPARE(seeks.last().first().toLongLong(), 42000);
        state.status = PlaybackStatus::Paused;
        f.app.updateState(state);
        QCoreApplication::processEvents();
        QVERIFY(resolves.isEmpty());
        QCOMPARE(f.queries.size(), 1);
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
        QVERIFY(f.toggleSection("Comments"));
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
        QVERIFY(f.toggleSection("Comments"));
        QVERIFY(!comments->isVisible());
        QVERIFY(f.toggleSection("Comments"));
        QVERIFY(comments->isVisible());
        QCoreApplication::processEvents();
        QCOMPARE(f.id(), replyId);
        auto *sort = control<QComboBox>(f.view, "Sort comments");
        QVERIFY(sort);
        QTest::keyClick(sort, Qt::Key_Down);
        QTRY_COMPARE(f.queries.size(), 6);
        QCOMPARE(f.query().options.value("sort").toString(), "new");
        QVERIFY(f.query().continuation.isEmpty());
    }

    void timedCommentsIndexLoadedTopPagesAndFollowOnlyMatchingPlayback() {
        Fixture f;
        f.store.setInstances({{"fixture", "Fixture", QUrl("https://fixture.invalid/iv"), {}}});
        auto item = video();
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        Result metadata;
        metadata.items = {item};
        f.respond(metadata);
        QVERIFY(f.toggleSection("Comments"));
        QTRY_COMPARE(f.queries.size(), 2);
        auto *sort = control<QComboBox>(f.view, "Sort comments");
        auto *panel = control<QTextBrowser>(f.view, "Comments");
        QVERIFY(sort && panel);
        const int timed = sort->findData("timed");
        QVERIFY(timed >= 0);
        auto comment = [](const QString &id, const QString &body) {
            MediaItem row;
            row.kind = Kind::Comment;
            row.id = id;
            row.title = id;
            row.description = body;
            return row;
        };
        Result page;
        page.items = {comment("Later", "3:40 then 0:30"),
                      comment("Earlier", "https://fixture.invalid/iv/watch?v=testvideo01&t=10"),
                      comment("Bad", "0:61 1:62:03 -0:05 +0:06 0:07.50 x0:04 4:00"),
                      comment("Wrong", "https://youtu.be/testvideo02?t=9 https://example.org/path/0:30"),
                      comment("Malformed", "https://youtu.be/testvideo01?t=2s1s")};
        page.continuation = "next";
        f.respond(page);
        sort->setCurrentIndex(timed);
        emit sort->activated(timed);
        const auto text = panel->toPlainText();
        QVERIFY(text.contains("Earlier"));
        QVERIFY(text.indexOf("Earlier") < text.indexOf("Later"));
        QVERIFY(!text.contains("Bad") && !text.contains("Wrong") && !text.contains("Malformed"));
        auto *follow = button(f.view, "Follow playback");
        QVERIFY(follow && !follow->isEnabled());
        QVERIFY(!panel->document()->find("0:10").charFormat().isAnchor());
        QSignalSpy seek(&f.app, &App::seekRequested);
        QSignalSpy resolve(&f.app, &App::resolveRequested);
        emit panel->anchorClicked(QUrl("timestamp:10000"));
        QVERIFY(seek.isEmpty() && resolve.isEmpty());
        auto *more = button(f.view, "Load more");
        QVERIFY(more);
        more->click();
        QTRY_COMPARE(f.queries.size(), 3);
        QCOMPARE(f.query().options.value("sort").toString(), "top");
        QCOMPARE(f.query().continuation, "next");
        page.items = {comment(" Later ", "0:05 duplicate"), comment("Tie", "0:30"),
                      comment("Final", "https://youtu.be/testvideo01?t=1m2s.")};
        page.continuation.clear();
        f.respond(page);
        QVERIFY(!panel->toPlainText().contains("duplicate"));
        QVERIFY(panel->toPlainText().contains("Final"));
        PlayerState state;
        state.status = PlaybackStatus::Paused;
        state.seekable = state.hasVideo = true;
        state.item = item;
        state.positionMs = 30000;
        state.durationMs = item.durationMs;
        f.app.updateState(state);
        QVERIFY(follow->isEnabled());
        QCOMPARE(panel->document()->find("0:10").charFormat().anchorHref(), "timestamp:10000");
        follow->click();
        auto active = [panel] {
            return panel->extraSelections().value(0).cursor.selectedText();
        };
        QVERIFY(active().contains("Tie"));
        state.positionMs = 29999;
        f.app.updateState(state);
        QVERIFY(active().contains("Earlier"));
        state.positionMs = 9999;
        f.app.updateState(state);
        QVERIFY(panel->extraSelections().isEmpty());
        state.positionMs = 62000;
        f.app.updateState(state);
        QVERIFY(active().contains("Final"));
        emit panel->anchorClicked(QUrl("timestamp:10000"));
        QCOMPARE(seek.size(), 1);
        QCOMPARE(seek.first().first().toLongLong(), 10000);
        panel->verticalScrollBar()->triggerAction(QAbstractSlider::SliderPageStepSub);
        QVERIFY(!follow->isChecked());
        QVERIFY(panel->extraSelections().isEmpty());
        state.positionMs = 0;
        f.app.updateState(state);
        panel->verticalScrollBar()->setValue(panel->verticalScrollBar()->maximum());
        follow->click();
        QCOMPARE(panel->verticalScrollBar()->value(), 0);
        f.app.updateState(playingSponsorCut(item));
        QVERIFY(!follow->isEnabled() && !follow->isChecked());
        QVERIFY(panel->extraSelections().isEmpty());
        QVERIFY(!panel->document()->find("0:10").charFormat().isAnchor());
        emit panel->anchorClicked(QUrl("timestamp:10000"));
        QCOMPARE(seek.size(), 1);
        QVERIFY(resolve.isEmpty());
        f.app.updateState(state);
        QVERIFY(follow->isEnabled());
        follow->click();
        state.item.id = "testvideo02";
        f.app.updateState(state);
        QVERIFY(!follow->isEnabled() && !follow->isChecked());
        QVERIFY(panel->extraSelections().isEmpty());
        emit panel->anchorClicked(QUrl("timestamp:10000"));
        QCOMPARE(seek.size(), 1);
        QVERIFY(resolve.isEmpty());
        sort->setCurrentIndex(0);
        emit sort->activated(0);
        QVERIFY(panel->toPlainText().contains("Bad"));
        QVERIFY(follow->isHidden());
        QCOMPARE(f.queries.size(), 3);
    }

    void timedCommentsNeverRequestAnUnsupportedSort() {
        Fixture f;
        f.view.showVideo(video());
        QTRY_COMPARE(f.queries.size(), 1);
        QVERIFY(f.toggleSection("Comments"));
        QTRY_COMPARE(f.queries.size(), 2);
        auto *sort = control<QComboBox>(f.view, "Sort comments");
        QVERIFY(sort);
        sort->setCurrentIndex(1);
        emit sort->activated(1);
        QTRY_COMPARE(f.queries.size(), 3);
        const auto newest = f.id();
        const int timed = sort->findData("timed");
        QVERIFY(timed >= 0);
        sort->setCurrentIndex(timed);
        emit sort->activated(timed);
        QTRY_COMPARE(f.queries.size(), 4);
        QVERIFY(f.cancelled.contains({QVariant::fromValue(newest)}));
        QCOMPARE(f.query().options.value("sort").toString(), "top");
        f.respond({});
        auto *panel = control<QTextBrowser>(f.view, "Comments");
        QVERIFY(panel && panel->toPlainText().contains("No valid timestamps"));
        auto live = video("testvideo02");
        live.live = true;
        f.view.showVideo(live);
        QVERIFY(f.toggleSection("Comments"));
        QCOMPARE(sort->findData("timed"), -1);
        QVERIFY(!button(f.view, "Follow playback"));
    }

    void originalTimestampsOpenOriginalDuringSponsorCut_data() {
        QTest::addColumn<QString>("panelName");
        QTest::newRow("description") << QString("Description");
        QTest::newRow("chapter") << QString("Chapters");
        QTest::newRow("transcript") << QString("Transcript");
    }

    void originalTimestampsOpenOriginalDuringSponsorCut() {
        QFETCH(QString, panelName);
        Fixture f;
        auto item = video();
        item.description = "0:40 Intro";
        item.extra["chapters"] = QJsonArray{QJsonObject{{"startMs", 40000}, {"title", "Intro"}}};
        item.extra["captions"] = QJsonArray{QJsonObject{{"label", "English"}}};
        f.app.updateState(playingSponsorCut(item));
        QCOMPARE(f.app.state().item.key(), item.key());
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        Result metadata;
        metadata.items = {item};
        f.respond(metadata);
        if (panelName == "Transcript") {
            QVERIFY(f.toggleSection("Transcript"));
            QTRY_COMPARE(f.queries.size(), 2);
            QCOMPARE(f.query().type, QueryType::Lyrics);
            Result transcript;
            transcript.extra["lines"] = QJsonArray{QJsonObject{{"startMs", 40000}, {"text", "Intro"}}};
            f.respond(transcript);
        }
        QSignalSpy seek(&f.app, &App::seekRequested);
        QSignalSpy resolve(&f.app, &App::resolveRequested);
        QSignalSpy play(&f.app, &App::playRequested);
        if (panelName == "Chapters") {
            auto *chapters = f.view.findChild<QListWidget *>("watchChapters");
            QVERIFY(chapters && chapters->isVisible());
            QCOMPARE(chapters->count(), 1);
            QTest::mouseClick(chapters->viewport(), Qt::LeftButton, {}, chapters->visualItemRect(chapters->item(0)).center());
        } else {
            auto *panel = control<QTextBrowser>(f.view, panelName);
            QVERIFY(panel && panel->isVisible());
            const auto href = panel->document()->find("0:40").charFormat().anchorHref();
            QCOMPARE(href, "timestamp:40000");
            emit panel->anchorClicked(QUrl(href));
        }
        QVERIFY(seek.isEmpty());
        QTRY_COMPARE(resolve.size(), 1);
        Source source;
        source.item = resolve.first().at(1).value<MediaItem>();
        QCOMPARE(source.item.key(), item.key());
        QVERIFY(!source.item.extra.value("sponsorSegmentsRemoved").toBool());
        QVERIFY(!source.item.extra.value("downloaded").toBool());
        source.url = QUrl("https://fixture.invalid/original");
        emit f.app.resolved(resolve.first().first().toULongLong(), source);
        QCOMPARE(play.size(), 1);
        QCOMPARE(play.first().at(1).toLongLong(), 40000);
        QVERIFY(seek.isEmpty());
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
        auto *chapters = f.view.findChild<QListWidget *>("watchChapters");
        QVERIFY(chapters && chapters->isVisible());
        QCOMPARE(chapters->count(), 1);
        QVERIFY(chapters->item(0)->text().contains("0:03"));
        QVERIFY(chapters->item(0)->text().contains("Part 1"));
        QTRY_COMPARE(f.queries.size(), 3);
        QVERIFY(f.toggleSection("Transcript"));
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
        QVERIFY(f.toggleSection("Comments"));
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
        QVERIFY(f.toggleSection("Transcript"));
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

    void communityMatchesLabelExplicitDetailsWithoutHidingOrReloadingThem() {
        Fixture f;
        auto &service = CommunityServices::forApp(f.app);
        QSignalSpy settings(&service, &CommunityServices::itemSettingsRequested);
        QString label = "Community warning";
        service.lookup = [&](const MediaItem &item, bool music) {
            CommunityView match;
            if (music == (item.kind == Kind::Song || item.kind == Kind::Artist) && !label.isEmpty()) {
                match.hidden = true;
                match.labels = {label};
            }
            return match;
        };
        auto *more = control<QToolButton>(f.view, "More actions");
        auto *stats = f.view.findChild<QLabel *>("muted");
        QVERIFY(more && more->menu() && stats);
        const auto filters = [menu = more->menu()]() -> QAction * {
            menu->popup(menu->mapToGlobal(QPoint{}));
            menu->hide();
            for (auto *action : menu->actions())
                if (action->text() == "Community filters…")
                    return action;
            return nullptr;
        };
        auto item = video();
        item.isPublic = true;
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        QVERIFY(stats->text().contains(label));
        QVERIFY(button(f.view, "Play"));
        auto *action = filters();
        QVERIFY(action);
        action->trigger();
        QCOMPARE(settings.size(), 1);
        QCOMPARE(settings.first().first().value<MediaItem>().id, item.id);
        QVERIFY(!settings.first().last().toBool());
        label.clear();
        emit service.changed();
        QVERIFY(!stats->text().contains("Community warning"));
        QVERIFY(!filters());
        QCoreApplication::processEvents();
        QCOMPARE(f.queries.size(), 1);

        item.kind = Kind::Channel;
        item.id = "fixtureChannel";
        label = "Listed channel";
        f.view.showChannel(item);
        QVERIFY(stats->text().contains(label));
        action = filters();
        QVERIFY(action);
        action->trigger();
        QCOMPARE(settings.size(), 2);
        QCOMPARE(settings.last().first().value<MediaItem>().kind, Kind::Channel);

        label = "Listed in Music";
        for (const auto kind : {Kind::Song, Kind::Artist}) {
            item.kind = kind;
            if (kind == Kind::Song) {
                item.id = "fixtureSong";
                f.view.showVideo(item);
                QVERIFY(button(f.view, "Play"));
            } else {
                item.id = "fixtureArtist";
                f.view.showChannel(item);
            }
            QVERIFY(stats->text().contains(label));
            action = filters();
            QVERIFY(action);
            const int before = settings.size();
            action->trigger();
            QCOMPARE(settings.size(), before + 1);
            QCOMPARE(settings.last().first().value<MediaItem>().kind, kind);
            QVERIFY(settings.last().last().toBool());
        }
        QPointer<QAction> stale(action);
        item.kind = Kind::LocalVideo;
        item.url = QUrl::fromLocalFile("/fixture/unopened.mkv");
        f.view.showVideo(item);
        QVERIFY(!stats->text().contains(label));
        if (stale)
            stale->trigger();
        QCOMPARE(settings.size(), 4);
        QVERIFY(!filters());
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
        item.extra["playlistOccurrence"] = 2;
        auto detail = video();
        detail.isPublic = true;
        detail.title = "Refreshed recording";
        detail.extra["playlistOccurrence"] = 7;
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
        QCOMPARE(refreshed.extra.value("playlistOccurrence"), QJsonValue(2));

        item.extra["playlistId"] = "IVPprivate";
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 2);
        f.respond(metadata);
        play->click();
        QCOMPARE(actions.size(), 2);
        QVERIFY(!actions.last().last().value<MediaItem>().extra.contains("playlistId"));
        QVERIFY(!actions.last().last().value<MediaItem>().extra.contains("playlistOccurrence"));
        item.extra["playlistId"] = "local:example";
        f.store.setSetting("incognito", true);
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 3);
        f.respond(metadata);
        play->click();
        QCOMPARE(actions.size(), 3);
        QVERIFY(!actions.last().last().value<MediaItem>().extra.contains("playlistId"));
        QVERIFY(!actions.last().last().value<MediaItem>().extra.contains("playlistTitle"));
        QVERIFY(!actions.last().last().value<MediaItem>().extra.contains("playlistOccurrence"));

        f.store.setSetting("incognito", false);
        item.extra["playlistId"] = "PLexample";
        for (const QJsonValue &ordinal : {QJsonValue(0), QJsonValue(-1), QJsonValue(1.5),
                                         QJsonValue("2"), QJsonValue(QJsonValue::Undefined)}) {
            item.extra["playlistOccurrence"] = ordinal;
            f.queries.clear();
            actions.clear();
            f.view.showVideo(item);
            QTRY_COMPARE(f.queries.size(), 1);
            f.respond(metadata);
            play->click();
            QCOMPARE(actions.size(), 1);
            const auto extra = actions.first().last().value<MediaItem>().extra;
            QCOMPARE(extra.value("playlistId").toString(), "PLexample");
            if (ordinal == QJsonValue(0))
                QCOMPARE(extra.value("playlistOccurrence"), ordinal);
            else
                QVERIFY(!extra.contains("playlistOccurrence"));
        }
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
        auto *tabs = f.view.findChild<QTabWidget *>();
        QVERIFY(tabs && tabs->isVisible());
        QCOMPARE(tabs->count(), 2);
        QCOMPARE(tabs->tabText(0), "About");
        QCOMPARE(tabs->tabText(1), "Browse");
        QCOMPARE(tabs->currentIndex(), 1);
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

    void privateNotesAndCreatorsStayOutOfPortableProfiles() {
        Fixture f;
        QSignalSpy subscriptions(&f.view, &Details::subscribe);
        const auto note = [&](const MediaItem &item, bool edit) {
            f.view.showVideo(item);
            QVERIFY(f.toggleSection("Notes"));
            if (edit) {
                auto *panel = control<QTextBrowser>(f.view, "Video notes");
                QVERIFY(panel);
                emit panel->anchorClicked(QUrl("edit:0"));
            } else {
                auto *add = button(f.view, "Add note");
                QVERIFY(add);
                add->click();
            }
            auto *dialog = QApplication::activeModalWidget();
            QVERIFY(dialog);
            dialog->findChild<QPlainTextEdit *>()->setPlainText("Note for " + item.id);
            dialog->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Save)->click();
        };
        auto item = video();
        item.isPublic = true;
        note(item, false);
        item.id = "testvideo02";
        item.extra["authenticated"] = true;
        note(item, false);
        auto *follow = button(f.view, "Subscribe");
        QVERIFY(follow);
        follow->click();
        QCOMPARE(subscriptions.size(), 1);
        const auto creator = subscriptions.first().first().value<MediaItem>();
        QVERIFY(creator.extra.value("authenticated").toBool());
        QVERIFY(!creator.isPublic);
        item.id = "testvideo03";
        item.extra = {};
        note(item, false);
        item.extra["isListed"] = false;
        note(item, true);
        item.extra = {};
        note(item, true);
        QCOMPARE(f.store.count("notes"), 3);
        const auto rows = f.store.exportProfile().value("collections").toObject().value("notes").toArray();
        QCOMPARE(rows.size(), 1);
        QCOMPARE(MediaItem::fromJson(rows.first().toObject()).extra.value("videoId").toString(), "testvideo01");
    }

    void originalNotesOmitSponsorCutPosition() {
        Fixture f;
        const auto item = video();
        f.app.updateState(playingSponsorCut(item));
        f.view.showVideo(item);
        QVERIFY(f.toggleSection("Notes"));
        auto *add = button(f.view, "Add note");
        QVERIFY(add);
        add->click();
        auto *dialog = QApplication::activeModalWidget();
        QVERIFY(dialog);
        auto *editor = dialog->findChild<QPlainTextEdit *>();
        auto *buttons = dialog->findChild<QDialogButtonBox *>();
        QVERIFY(editor && buttons);
        editor->setPlainText("Original video note");
        buttons->button(QDialogButtonBox::Save)->click();
        QCOMPARE(f.store.count("notes"), 1);
        const auto note = f.store.items("notes").first();
        QCOMPARE(note.extra.value("videoId").toString(), item.id);
        QVERIFY(!note.extra.contains("positionMs"));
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
        QVERIFY(f.toggleSection("Notes"));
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
        QVERIFY(f.toggleSection("Notes"));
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

    void preferencesSuppressArtworkAndOptionalSections() {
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
        QCOMPARE(f.queries.size(), 1);
        QVERIFY(!f.sectionVisible("Related"));
        QVERIFY(!f.sectionVisible("Comments"));
        auto *description = control<QTextBrowser>(f.view, "Description");
        QVERIFY(description && description->isVisible());
        PlayerState state;
        state.item = item;
        state.status = PlaybackStatus::Paused;
        state.hasVideo = true;
        f.app.updateState(state);
        f.view.showVideo(item, true);
        QCoreApplication::processEvents();
        QCOMPARE(f.queries.size(), 1);
        QVERIFY(!f.sectionVisible("Comments"));
        QVERIFY(!f.sectionVisible("Related"));
        QVERIFY(images.isEmpty());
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
        auto *profiles = showProfiles(f.app, &f.view);
        auto *list = profiles->findChild<QListWidget *>();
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
