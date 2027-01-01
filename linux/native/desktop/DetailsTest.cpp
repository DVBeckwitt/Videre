#include "Details.h"
#include "Theme.h"
#include "TouchScroll.h"
#include "core/community.h"
#include "core/sources.h"
#include "core/watch.h"
#include <QClipboard>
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
#include <QTextBlock>
#include <QTextBrowser>
#include <QToolButton>
#include <QWheelEvent>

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

    bool openTranscriptFromMore() {
        auto *more = control<QToolButton>(view, "More actions");
        if (!more || !more->menu())
            return false;
        more->menu()->popup(more->mapToGlobal(QPoint{}));
        more->menu()->hide();
        for (auto *action : more->menu()->actions()) {
            if (action->objectName() == "showTranscript") {
                action->trigger();
                auto *dialog = view.findChild<QDialog *>("transcriptDialog");
                return dialog && dialog->isVisible() && !dialog->isModal();
            }
        }
        return false;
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
        QVERIFY(QTest::qWaitForWindowActive(&f.view));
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
        auto *comments = control<QTextBrowser>(*flow, "Comments");
        auto *sort = control<QComboBox>(*flow, "Sort comments");
        QVERIFY(comments && comments->isVisible());
        QVERIFY(sort && sort->isVisible() && sort->isEnabled());
        QCOMPARE(sort->currentData().toString(), "top");
        QVERIFY(sort->findData("new") >= 0);
        QVERIFY(!button(f.view, "Reveal comments"));
        QVERIFY(comments->toPlainText().contains(comment.description));
        QCOMPARE(flow->verticalScrollBar()->value(), 0);
        QVERIFY(preview && !preview->isVisible());
        QVERIFY(f.toggleSection("Comments"));
        QVERIFY(preview && preview->isVisible());
        QVERIFY(!sort->isVisible());
        QVERIFY(preview->text().contains(comment.description));
        QCOMPARE(preview->text(), QString("Viewer\nSee 0:42"));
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
        QVERIFY(comments && comments->isVisible());
        QTRY_COMPARE(comments->height(), qCeil(comments->document()->size().height()));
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

    void watchActionsFollowThePlayingVideo() {
        Fixture f;
        f.store.setSetting("showComments", false);
        QSignalSpy actions(&f.view, &Details::actionRequested);
        PlayerState state;
        state.item = video();
        state.item.extra["captions"] = QJsonArray{QJsonObject{{"label", "English"}}};
        state.item.extra["subCount"] = 3520;
        state.item.extra["viewCount"] = 5123;
        state.hasVideo = true;
        state.status = PlaybackStatus::Playing;
        f.app.updateState(state);
        f.view.showVideo(state.item, true);
        auto *download = control<QToolButton>(f.view, "Download");
        auto *copy = control<QToolButton>(f.view, "Copy transcript");
        auto *open = control<QToolButton>(f.view, "Open transcript…");
        auto *more = control<QToolButton>(f.view, "More actions");
        auto *subscribe = button(f.view, "Subscribe");
        auto *creator = control<QPushButton>(f.view, state.item.author);
        QVERIFY(download && copy && open && more && subscribe && creator);
        for (const int width : {900, 665, 385, 665, 900}) {
            f.view.resize(width, 540);
            QCoreApplication::processEvents();
            for (auto *action : {download, copy, open, more}) {
                QVERIFY(action->isVisible() && action->isEnabled());
                const auto bounds = QRect(action->mapTo(&f.view, QPoint()), action->size());
                QVERIFY(f.view.rect().contains(bounds));
                QCOMPARE(action->height(), more->height());
                QCOMPARE(action->mapTo(&f.view, action->rect().center()).y(),
                         more->mapTo(&f.view, more->rect().center()).y());
                if (width >= 665)
                    QVERIFY(qAbs(bounds.center().y() - subscribe->mapTo(&f.view, subscribe->rect().center()).y()) <= 1);
            }
            QVERIFY(creator->width() > creator->fontMetrics().horizontalAdvance("Artist"));
        }
        QVERIFY(f.queries.isEmpty());
        QTest::mouseClick(download, Qt::LeftButton);
        QCOMPARE(actions.size(), 1);
        QCOMPARE(actions.first().first().toString(), "download");
        QCOMPARE(actions.first().last().value<MediaItem>().id, state.item.id);
        copy->setFocus();
        QTest::keyClick(copy, Qt::Key_Space);
        QTRY_COMPARE(f.queries.size(), 1);
        QCOMPARE(f.query().type, QueryType::Lyrics);
        QTest::mouseClick(open, Qt::LeftButton);
        auto *dialog = f.view.findChild<QDialog *>("transcriptDialog");
        QVERIFY(dialog && dialog->isVisible());
        QCOMPARE(f.queries.size(), 1);
        state.item = video("testvideo02");
        f.app.updateState(state);
        QVERIFY(!open->isVisible() && !copy->isVisible() && !download->isVisible());
        f.view.showVideo(state.item, true);
        QVERIFY(download->isVisible() && !open->isVisible() && !copy->isVisible());
        state.item.live = true;
        state.item.extra["captions"] = QJsonArray{QJsonObject{{"label", "  "}}};
        f.app.updateState(state);
        f.view.showVideo(state.item, true);
        QVERIFY(!download->isVisible() && !copy->isVisible() && !open->isVisible());
        more->menu()->popup(more->mapToGlobal(QPoint()));
        more->menu()->hide();
        for (auto *action : more->menu()->actions())
            QVERIFY(action->text() != "Download");
        state.item.live = false;
        state.item.url = QUrl::fromLocalFile(f.root.filePath("local.mp4"));
        f.app.updateState(state);
        f.view.showVideo(state.item, true);
        QVERIFY(!download->isVisible() && !copy->isVisible() && !open->isVisible());
    }

    void commentTotalsAndReplyLinksFollowProviderMetadata() {
        Fixture f;
        PlayerState state;
        state.item = video();
        state.status = PlaybackStatus::Playing;
        f.app.updateState(state);
        f.view.showVideo(state.item, true);
        QTRY_COMPARE(f.queries.size(), 1);
        auto *heading = control<QToolButton>(f.view, "Comments");
        auto *comments = control<QTextBrowser>(f.view, "Comments");
        QVERIFY(heading && comments);
        QCOMPARE(heading->text(), "Comments");

        MediaItem creator;
        creator.kind = Kind::Comment;
        creator.title = "Author";
        creator.description = "An update";
        creator.extra = {{"isPinned", true}, {"authorIsChannelOwner", true}, {"isEdited", true},
                         {"replies", QJsonObject{{"continuation", "one"}, {"replyCount", 1}}}};
        MediaItem viewer;
        viewer.kind = Kind::Comment;
        viewer.title = "Viewer";
        viewer.description = "Thanks";
        viewer.extra["replies"] = QJsonObject{{"replyCount", 9}};
        Result page;
        page.extra["commentCount"] = 2896;
        page.items = {creator, viewer};
        page.continuation = "more";
        f.respond(page);
        const auto total = QString("%1 Comments").arg(heading->locale().toString(2896));
        QCOMPARE(heading->text(), total);
        QCOMPARE(heading->accessibleName(), "Comments");
        const auto text = comments->toPlainText();
        const auto boundary = text.indexOf(viewer.title);
        QVERIFY(boundary > 0);
        for (const auto *label : {"Pinned", "Creator", "Edited"}) {
            QVERIFY(text.left(boundary).contains(label));
            QVERIFY(!text.mid(boundary).contains(label));
        }
        QVERIFY(!text.contains("9 replies"));
        auto *document = comments->document();
        QCOMPARE(document->find("1 reply").charFormat().anchorHref(), "replies:0");

        auto *more = button(f.view, "Load more");
        QVERIFY(more);
        more->click();
        QTRY_COMPARE(f.queries.size(), 2);
        QCOMPARE(f.query().continuation, "more");
        Result next;
        viewer.extra["replies"] = QJsonObject{{"continuation", "many"}, {"replyCount", 23}};
        next.items.append(viewer);
        viewer.extra["replies"] = QJsonObject{{"continuation", "unknown"}};
        next.items.append(viewer);
        f.respond(next);
        QCOMPARE(heading->text(), total);
        QCOMPARE(document->find("23 replies").charFormat().anchorHref(), "replies:1");
        QCOMPARE(document->find("View replies").charFormat().anchorHref(), "replies:2");

        state.item = video("testvideo02");
        f.app.updateState(state);
        f.view.showVideo(state.item, true);
        QCOMPARE(heading->text(), "Comments");
        QVERIFY(!comments->toPlainText().contains(creator.description));
    }


    void watchPreviewKeepsThreeDescriptionLinesAndScrollableComments() {
        Fixture f;
        f.view.resize(690, 300);
        auto item = video();
        item.description = QString("Description text\n").repeated(10);
        item.extra["viewCount"] = 5667;
        item.extra["chapters"] = QJsonArray{QJsonObject{{"startMs", 0}, {"title", "Intro"}},
                                            QJsonObject{{"startMs", 30000}, {"title", "Demo"}},
                                            QJsonObject{{"startMs", 60000}, {"title", "Recap"}},
                                            QJsonObject{{"startMs", 90000}, {"title", "Outro"}}};
        PlayerState state;
        state.item = item;
        state.status = PlaybackStatus::Playing;
        f.app.updateState(state);
        f.view.showVideo(item, true);
        QTRY_COMPARE(f.queries.size(), 1);
        MediaItem comment;
        comment.kind = Kind::Comment;
        comment.title = "Maya";
        comment.description = "The motion test at 0:22 shows the difference.";
        comment.extra["publishedText"] = "3 hours ago";
        comment.extra["likeCount"] = 12;
        comment.extra["replies"] = QJsonObject{{"continuation", "thread"}};
        Result page;
        page.items = {comment, comment, comment};
        f.respond(page);
        auto *flow = f.view.findChild<QScrollArea *>("flowWatch");
        auto *comments = control<QTextBrowser>(f.view, "Comments");
        auto *description = control<QTextBrowser>(f.view, "Description");
        auto *toggle = control<QToolButton>(f.view, "Description");
        QVERIFY(flow && comments && description && toggle && toggle->isVisible() && !toggle->isChecked());
        const auto body = comments->document()->find(comment.description);
        QVERIFY(!body.isNull());
        QTRY_COMPARE(comments->height(), qCeil(comments->document()->size().height()));
        QTRY_COMPARE(comments->verticalScrollBar()->maximum(), 0);
        QCOMPARE(comments->contentsMargins(), QMargins());
        QCOMPARE(description->contentsMargins(), QMargins());
        QCOMPARE(f.view.size(), QSize(690, 300));
        auto *chapters = f.view.findChild<QListWidget *>("watchChapters");
        QVERIFY(chapters);
        QCOMPARE(chapters->count(), 4);
        QTRY_VERIFY(chapters->viewport()->rect().contains(chapters->visualItemRect(chapters->item(3))));
        QVERIFY(!chapters->horizontalScrollBar()->isVisible());
        auto *heading = control<QToolButton>(f.view, "Comments");
        QVERIFY(heading && heading->isChecked());
        QTRY_VERIFY(flow->viewport()->rect().contains(heading->mapTo(flow->viewport(), heading->rect().bottomLeft())));
        QCOMPARE(flow->verticalScrollBar()->value(), 0);
        f.view.resize(690, 360);
        QTRY_VERIFY(flow->viewport()->rect().contains(
            comments->viewport()->mapTo(flow->viewport(), comments->cursorRect(body).bottomLeft())));
        const auto replies = comments->document()->find("View replies");
        QCOMPARE(replies.charFormat().anchorHref(), "replies:0");
        QVERIFY(comments->cursorRect(replies).top() > comments->cursorRect(body).top());
        QCOMPARE(flow->verticalScrollBar()->value(), 0);
        QCOMPARE(toggle->text(), "More");
        auto *doc = description->document();
        auto line = doc->firstBlock().next().next();
        QVERIFY(line.isValid() && line.next().isValid());
        QVERIFY(description->cursorRect(QTextCursor(line)).bottom() < description->viewport()->height());
        QVERIFY(description->cursorRect(QTextCursor(line.next())).bottom() >= description->viewport()->height());
        toggle->click();
        QCOMPARE(toggle->text(), "Show less");
        QTRY_COMPARE(description->height(), qCeil(doc->size().height()));
    }

    void tabKeepsCommentLinksVisibleInWatchScroll() {
        QScrollArea outer;
        Fixture f;
        outer.setObjectName("watchScroll");
        enableTouchScroll(&outer);
        outer.setVerticalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        outer.resize(800, 320);
        outer.setWidget(&f.view);
        outer.show();
        outer.activateWindow();
        PlayerState state;
        state.item = video();
        state.item.description = QString("A long description\n").repeated(20);
        QJsonArray entries;
        for (int i = 0; i < 12; ++i)
            entries.append(QJsonObject{{"startMs", i * 10000}, {"title", QString("Part %1").arg(i)}});
        state.item.extra["chapters"] = entries;
        state.status = PlaybackStatus::Playing;
        f.app.updateState(state);
        f.view.showVideo(state.item, true);
        QTRY_COMPARE(f.queries.size(), 1);
        Result page;
        for (int i = 1; i <= 20; ++i) {
            MediaItem row;
            row.kind = Kind::Comment;
            row.title = QString("Reader %1").arg(i);
            row.authorId = QString("author%1").arg(i);
            row.description = "Comment body";
            row.extra["replies"] = QJsonObject{{"continuation", QString::number(i)}};
            page.items.append(row);
        }
        f.respond(page);
        auto *comments = control<QTextBrowser>(f.view, "Comments");
        auto *flow = f.view.findChild<QScrollArea *>("flowWatch");
        QVERIFY(comments && flow);
        auto *description = control<QTextBrowser>(f.view, "Description");
        auto *chapters = f.view.findChild<QListWidget *>("watchChapters");
        QVERIFY(description && chapters && f.toggleSection("Chapters"));
        QTRY_VERIFY(comments->height() > outer.height());
        QTRY_VERIFY(f.view.watchBody()->minimumSizeHint().height() > outer.height());
        QTRY_VERIFY(f.view.watchBody()->minimumSizeHint().height() >= comments->height() + chapters->height());
        f.view.resize(outer.viewport()->width(), f.view.watchBody()->minimumSizeHint().height());
        QTRY_COMPARE(flow->verticalScrollBar()->maximum(), 0);
        QTRY_COMPARE(comments->verticalScrollBar()->maximum(), 0);
        QTRY_VERIFY(outer.verticalScrollBar()->maximum() > 0);
        auto *bar = outer.verticalScrollBar();
        description->setFocus(Qt::TabFocusReason);
        bar->setValue(0);
        QTest::keyClick(description, Qt::Key_PageDown);
        QCOMPARE(bar->value(), bar->pageStep());
        QCOMPARE(description->verticalScrollBar()->value(), 0);
        QCOMPARE(chapters->verticalScrollBar()->maximum(), 0);
        QVERIFY(chapters->viewport()->rect().contains(chapters->visualItemRect(chapters->item(11))));
        bar->setValue(comments->mapTo(&f.view, QPoint()).y());
        const auto offset = bar->value();
        auto *viewport = outer.viewport();
        const QPoint start(viewport->width() / 3, 3 * viewport->height() / 4);
        const QPoint end(start.x(), viewport->height() / 4);
        QVERIFY(comments->viewport()->rect().contains(comments->viewport()->mapFrom(viewport, start)));
        auto touch = QTest::touchEvent(viewport, QTest::createTouchDevice(), false);
        touch.press(0, start, viewport).commit();
        touch.move(0, (start + end) / 2, viewport).commit();
        touch.move(0, end, viewport).commit();
        QTRY_VERIFY(bar->value() > offset);
        touch.release(0, end, viewport).commit();
        QScroller::scroller(viewport)->stop();
        comments->setFocus(Qt::TabFocusReason);
        QTRY_VERIFY(comments->hasFocus());
        QTest::keyClick(comments, Qt::Key_Home);
        QCOMPARE(bar->value(), 0);
        QTest::keyClick(comments, Qt::Key_PageDown);
        QCOMPARE(bar->value(), bar->pageStep());
        QTest::keyClick(comments, Qt::Key_Down);
        QVERIFY(bar->value() > bar->pageStep());
        QTest::keyClick(comments, Qt::Key_End);
        QCOMPARE(bar->value(), bar->maximum());
        QTest::keyClick(comments, Qt::Key_Home);
        QCOMPARE(bar->value(), 0);
        const auto visible = [&] {
            return comments->viewport()->visibleRegion().contains(comments->cursorRect().center());
        };
        const auto last = page.items.last().title;
        for (int i = 0; i < 2 * page.items.size() && comments->textCursor().selectedText() != last; ++i) {
            QVERIFY(comments->hasFocus());
            QTest::keyClick(comments, Qt::Key_Tab);
        }
        QCOMPARE(comments->textCursor().selectedText(), last);
        QVERIFY(visible());
        QTest::keyClick(comments, Qt::Key_Tab);
        QCOMPARE(comments->textCursor().selectedText(), "View replies");
        QVERIFY(visible());
        QTest::keyClick(comments, Qt::Key_Return);
        QTRY_COMPARE(f.queries.size(), 2);
        QCOMPARE(f.query().continuation, QString::number(page.items.size()));
    }

    void loadedCommentsScrollWithThePageUntilTimedMode() {
        Fixture f;
        f.view.resize(690, 360);
        PlayerState state;
        state.item = video();
        state.status = PlaybackStatus::Playing;
        f.app.updateState(state);
        f.view.showVideo(state.item, true);
        QTRY_COMPARE(f.queries.size(), 1);
        auto *flow = f.view.findChild<QScrollArea *>("flowWatch");
        auto *comments = control<QTextBrowser>(f.view, "Comments");
        auto *sort = control<QComboBox>(f.view, "Sort comments");
        QVERIFY(flow && comments && sort);
        Result page;
        for (int i = 0; i < 20; ++i) {
            MediaItem comment;
            comment.kind = Kind::Comment;
            comment.title = QString("Viewer %1").arg(i);
            comment.description = QString("A note about 0:%1").arg(i, 2, 10, QChar('0'));
            page.items.append(comment);
        }
        page.items.last().extra["replies"] = QJsonObject{{"continuation", "thread"}};
        f.respond(page);
        const auto checkReselection = [&] {
            comments->setTextCursor(comments->document()->find(page.items.last().description));
            QSignalSpy changes(comments->document(), &QTextDocument::contentsChanged);
            emit sort->activated(sort->currentIndex());
            QCOMPARE(changes.size(), 0);
            QCOMPARE(comments->textCursor().selectedText(), page.items.last().description);
        };
        checkReselection();
        QTRY_VERIFY(comments->height() > 2 * f.view.height());
        QCOMPARE(comments->height(), qCeil(comments->document()->size().height()));
        QCOMPARE(comments->verticalScrollBar()->maximum(), 0);
        QTRY_VERIFY(flow->verticalScrollBar()->maximum() > 0);
        auto replies = comments->document()->find("View replies");
        QVERIFY(!replies.isNull());
        replies.setPosition(replies.selectionStart() + 2);
        flow->verticalScrollBar()->setValue(flow->verticalScrollBar()->maximum());
        QVERIFY(flow->viewport()->rect().contains(
            comments->viewport()->mapTo(flow->viewport(), comments->cursorRect(replies).center())));
        QTest::mouseClick(comments->viewport(), Qt::LeftButton, {}, comments->cursorRect(replies).center());
        QTRY_COMPARE(f.queries.size(), 2);
        QCOMPARE(f.query().continuation, "thread");
        auto *thread = f.view.findChild<QDialog *>();
        QVERIFY(thread && thread->height() < comments->height());
        thread->reject();
        const int timed = sort->findData("timed");
        QVERIFY(timed >= 0);
        sort->setCurrentIndex(timed);
        emit sort->activated(timed);
        QTRY_VERIFY(comments->verticalScrollBar()->maximum() > 0);
        QVERIFY(comments->height() <= 16 * comments->fontMetrics().lineSpacing());
        sort->setCurrentIndex(0);
        emit sort->activated(0);
        QTRY_COMPARE(comments->verticalScrollBar()->maximum(), 0);
        QCOMPARE(f.queries.size(), 2);
        QTest::keyClick(sort, Qt::Key_Down);
        QTRY_COMPARE(f.queries.size(), 3);
        QCOMPARE(f.query().options.value("sort").toString(), "new");
        f.respond(page);
        checkReselection();
        sort->setFocus(Qt::TabFocusReason);
        const auto point = sort->rect().center();
        for (int delta : {-120, 120}) {
            QWheelEvent wheel(point, sort->mapToGlobal(point), {}, {0, delta},
                              Qt::NoButton, Qt::NoModifier, Qt::NoScrollPhase, false);
            QApplication::sendEvent(sort, &wheel);
            QVERIFY(!wheel.isAccepted());
            QCOMPARE(sort->currentData().toString(), "new");
        }
        QCOMPARE(f.queries.size(), 3);
        QTRY_COMPARE(comments->height(), qCeil(comments->document()->size().height()));
        QCOMPARE(comments->verticalScrollBar()->maximum(), 0);
    }

    void repliesKeepTheCommentProviderAfterMetadataFallback_data() {
        QTest::addColumn<bool>("pending");
        QTest::addColumn<QString>("instance");
        QTest::newRow("loaded") << false << QString("fixture");
        QTest::newRow("pending") << true << QString("fixture");
        QTest::newRow("initially unpinned") << true << QString();
    }

    void repliesKeepTheCommentProviderAfterMetadataFallback() {
        QFETCH(bool, pending);
        QFETCH(QString, instance);
        Fixture f;
        auto item = video();
        item.isPublic = true;
        item.instanceId = instance;
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        const auto details = f.id();
        QVERIFY(f.toggleSection("Comments"));
        QTRY_COMPARE(f.queries.size(), 2);
        const auto request = f.id();
        MediaItem comment;
        comment.kind = Kind::Comment;
        comment.title = "Viewer";
        comment.description = "First";
        comment.extra["replies"] = QJsonObject{{"continuation", "thread"}};
        Result page;
        page.instanceId = "fixture";
        page.items = {comment};
        if (!pending) {
            page.extra["commentCount"] = 23;
            emit f.app.queryFinished(request, page);
        }
        item.instanceId = "fallback";
        item.extra["commentCount"] = 52;
        Result metadata;
        metadata.instanceId = item.instanceId;
        metadata.items = {item};
        emit f.app.queryFinished(details, metadata);
        if (pending)
            emit f.app.queryFinished(request, page);
        auto *heading = control<QToolButton>(f.view, "Comments");
        QVERIFY(heading);
        QCOMPARE(heading->text(), pending ? "52 Comments" : "23 Comments");
        auto *comments = control<QTextBrowser>(f.view, "Comments");
        QVERIFY(comments);
        const auto replies = comments->document()->find("View replies");
        QVERIFY(!replies.isNull());
        emit comments->anchorClicked(QUrl(replies.charFormat().anchorHref()));
        QTRY_COMPARE(f.queries.size(), 3);
        QCOMPARE(f.query().continuation, "thread");
        QCOMPARE(f.query().instanceId, page.instanceId);
    }

    void nextPlayingVideoReopensCommentsAndRetiresPreviousSort() {
        Fixture f;
        PlayerState state;
        state.item = video();
        state.status = PlaybackStatus::Playing;
        f.app.updateState(state);
        f.view.showVideo(state.item, true);
        QTRY_COMPARE(f.queries.size(), 1);
        auto *sort = control<QComboBox>(f.view, "Sort comments");
        auto *comments = control<QTextBrowser>(f.view, "Comments");
        QVERIFY(sort && comments && comments->isVisible());
        QCOMPARE(f.query().options.value("sort").toString(), "top");
        QTest::keyClick(sort, Qt::Key_Down);
        QTRY_COMPARE(f.queries.size(), 2);
        QCOMPARE(f.query().options.value("sort").toString(), "new");
        const auto previous = f.id();
        QVERIFY(f.toggleSection("Comments"));
        QVERIFY(!comments->isVisible());

        state.item = video("testvideo02");
        f.app.updateState(state);
        f.view.showVideo(state.item, true);
        QTRY_COMPARE(f.queries.size(), 3);
        QVERIFY(f.cancelled.contains({QVariant::fromValue(previous)}));
        QVERIFY(comments->isVisible() && sort->isVisible());
        QCOMPARE(sort->currentData().toString(), "top");
        QCOMPARE(f.query().id, state.item.id);
        QCOMPARE(f.query().options.value("sort").toString(), "top");
        MediaItem comment;
        comment.kind = Kind::Comment;
        comment.description = "Previous video";
        Result page;
        page.items = {comment};
        emit f.app.queryFinished(previous, page);
        QVERIFY(!comments->toPlainText().contains(comment.description));
        page.items.first().description = "Current video";
        f.respond(page);
        QVERIFY(comments->toPlainText().contains("Current video"));
    }

    void resolvingWatchVideoKeepsOnlyMatchingDrafts_data() {
        QTest::addColumn<QString>("resolvedId");
        QTest::addColumn<QString>("resolvedInstance");
        QTest::newRow("same video") << QString("testvideo01") << QString("fixture");
        QTest::newRow("different instance") << QString("testvideo01") << QString("another");
        QTest::newRow("different video") << QString("testvideo02") << QString("fixture");
    }

    void resolvingWatchVideoKeepsOnlyMatchingDrafts() {
        QFETCH(QString, resolvedId);
        QFETCH(QString, resolvedInstance);
        Fixture f;
        QSignalSpy requests(&f.app, &App::resolveRequested);
        auto item = video();
        item.description = QString("Preview line\n").repeated(35);
        item.extra["chapters"] = QJsonArray{QJsonObject{{"startMs", 0}, {"title", "Intro"}},
                                            QJsonObject{{"startMs", 30000}, {"title", "Demo"}}};
        f.app.play(item);
        QTRY_COMPARE(requests.size(), 1);
        QCOMPARE(f.app.state().status, PlaybackStatus::Loading);
        QVERIFY(f.app.source().url.isEmpty());
        f.view.showVideo(f.app.state().item, true);
        QCoreApplication::processEvents();
        QVERIFY(f.toggleSection("Description"));
        QVERIFY(f.toggleSection("Chapters"));
        QVERIFY(f.toggleSection("Comments"));
        QVERIFY(f.toggleSection("Notes"));
        auto *add = button(f.view, "Add note");
        auto *flow = f.view.findChild<QScrollArea *>("flowWatch");
        QVERIFY(add && flow);
        add->click();
        QPointer<QPlainTextEdit> draft = control<QPlainTextEdit>(f.view, "Note text");
        QVERIFY(draft && draft->isVisible());
        draft->setPlainText("An unfinished thought");
        auto *scroll = flow->verticalScrollBar();
        QTRY_VERIFY(scroll->maximum() > 1);
        const int offset = scroll->maximum() / 2;
        scroll->setValue(offset);

        Source source;
        source.item = video(resolvedId);
        source.item.instanceId = resolvedInstance;
        source.item.description = QString("Full description\n").repeated(40);
        source.item.extra["chapters"] = item.extra.value("chapters");
        source.instanceId = resolvedInstance;
        source.url = QUrl("https://fixture.invalid/stream");
        auto related = video("related0001");
        related.instanceId = resolvedInstance;
        source.extra["recommendations"] = QJsonArray{related.toJson()};
        emit f.app.resolved(requests.first().first().toULongLong(), source);
        f.view.showVideo(f.app.state().item, true);
        QCoreApplication::processEvents();
        auto *description = control<QTextBrowser>(f.view, "Description");
        auto *comments = control<QTextBrowser>(f.view, "Comments");
        auto *notes = control<QTextBrowser>(f.view, "Video notes");
        auto *chapters = control<QToolButton>(f.view, "Chapters");
        QVERIFY(description && comments && notes && chapters);
        QCOMPARE(description->toPlainText(), source.item.description);
        QVERIFY(f.view.relatedPane()->isVisible());
        QVERIFY(f.queries.isEmpty());
        if (item.id == resolvedId && item.instanceId == resolvedInstance) {
            QVERIFY(draft && draft->isVisible());
            QCOMPARE(draft->toPlainText(), "An unfinished thought");
            QVERIFY(notes->isVisible() && !comments->isVisible() && chapters->isChecked());
            QCOMPARE(scroll->value(), offset);
        } else {
            QVERIFY(!draft || !draft->isVisible());
            QVERIFY(!notes->isVisible() && comments->isVisible() && !chapters->isChecked());
            QCOMPARE(scroll->value(), 0);
        }
        auto state = f.app.state();
        state.status = PlaybackStatus::Playing;
        f.app.updateState(state);
        QTRY_COMPARE(f.queries.size(), 1);
        QCOMPARE(f.query().type, QueryType::Comments);
        QCOMPARE(f.query().id, resolvedId);
        QCOMPARE(f.query().instanceId, resolvedInstance);
    }

    void spoilerCoverRequiresRevealAndMatchingPlayback() {
        Fixture f;
        QVERIFY(QTest::qWaitForWindowActive(&f.view));
        f.store.setSetting("hideCommentsByDefault", true);
        auto item = video();
        PlayerState state;
        state.item = item;
        state.status = PlaybackStatus::Loading;
        f.app.updateState(state);
        f.view.showVideo(item, true);
        auto *reveal = button(f.view, "Reveal comments");
        auto *comments = control<QTextBrowser>(f.view, "Comments");
        auto *sort = control<QComboBox>(f.view, "Sort comments");
        auto *preview = f.view.findChild<QLabel *>("watchCommentPreview");
        QVERIFY(reveal && comments && sort && preview);
        QVERIFY(!comments->isVisible() && !sort->isVisible());
        QVERIFY(preview->text().isEmpty() && comments->toPlainText().isEmpty());
        state.status = PlaybackStatus::Playing;
        f.app.updateState(state);
        QCoreApplication::processEvents();
        QVERIFY(f.queries.isEmpty());
        QVERIFY(f.toggleSection("Comments"));
        QVERIFY(f.toggleSection("Comments"));
        QVERIFY(reveal->isVisible() && f.queries.isEmpty());
        QVERIFY(!sort->isVisible());
        reveal->setFocus();
        QTest::keyClick(reveal, Qt::Key_Space);
        QVERIFY(!reveal->isVisible() && comments->isVisible() && sort->isVisible());
        QTRY_COMPARE(f.queries.size(), 1);
        const auto pending = f.id();
        MediaItem row;
        row.kind = Kind::Comment;
        row.title = "Reader";
        row.description = "The ending";
        Result page;
        page.items = {row};
        f.respond(page);
        QVERIFY(comments->toPlainText().contains(row.description));
        auto next = video("testvideo02");
        f.view.showVideo(next, true);
        QVERIFY(reveal->isVisible() && !comments->isVisible());
        emit f.app.queryFinished(pending, page);
        QVERIFY(preview->text().isEmpty() && comments->toPlainText().isEmpty());
        reveal->click();
        QVERIFY(!sort->isEnabled());
        QCOMPARE(comments->toPlainText(), "Start playback to load comments.");
        auto *heading = control<QToolButton>(f.view, "Comments");
        QVERIFY(heading && heading->hasFocus());
        state.item = next;
        state.status = PlaybackStatus::Error;
        f.app.updateState(state);
        QCoreApplication::processEvents();
        QCOMPARE(f.queries.size(), 1);
        state.status = PlaybackStatus::Paused;
        f.app.updateState(state);
        QTRY_COMPARE(f.queries.size(), 2);
        QCOMPARE(f.query().id, next.id);
        const auto second = f.id();
        f.store.setSetting("showComments", false);
        QVERIFY(!f.sectionVisible("Comments") && !reveal->isVisible());
        QTRY_VERIFY(f.cancelled.contains({QVariant::fromValue(second)}));
        emit f.app.queryFinished(second, page);
        QVERIFY(preview->text().isEmpty() && comments->toPlainText().isEmpty());
        f.store.setSetting("showComments", true);
        QVERIFY(reveal->isVisible());
        f.store.setSetting("hideCommentsByDefault", false);
        QVERIFY(comments->isVisible() && !reveal->isVisible());
        QTRY_COMPARE(f.queries.size(), 3);
        f.respond(page);
        QVERIFY(comments->toPlainText().contains(row.description));
        f.store.setSetting("hideCommentsByDefault", true);
        QVERIFY(reveal->isVisible());
        QVERIFY(preview->text().isEmpty() && comments->toPlainText().isEmpty());
    }

    void browsingChaptersKeepsKeyboardTargetAcrossPlaybackBoundaries() {
        Fixture f;
        QSignalSpy seeks(&f.app, &App::seekRequested);
        auto item = video();
        item.extra["chapters"] = QJsonArray{QJsonObject{{"startMs", 0}, {"title", "Intro"}},
                                            QJsonObject{{"startMs", 30000}, {"title", "Demo"}},
                                            QJsonObject{{"startMs", 60000}, {"title", "Outro"}}};
        PlayerState state;
        state.item = item;
        state.status = PlaybackStatus::Playing;
        state.durationMs = item.durationMs;
        state.seekable = state.hasVideo = true;
        f.app.updateState(state);
        f.view.showVideo(item, true);
        auto *chapters = f.view.findChild<QListWidget *>("watchChapters");
        auto *current = f.view.findChild<QLabel *>("watchCurrentChapter");
        auto *toggle = control<QToolButton>(f.view, "Chapters");
        QVERIFY(chapters && current && toggle);
        QTRY_COMPARE(chapters->currentRow(), 0);
        for (const bool expanded : {false, true}) {
            toggle->setChecked(expanded);
            chapters->setFocus();
            QTRY_VERIFY(chapters->hasFocus());
            QTest::keyClick(chapters, Qt::Key_End);
            QCOMPARE(chapters->currentRow(), 2);
            state.positionMs = 30000;
            f.app.updateState(state);
            QVERIFY(current->text().contains("Demo"));
            QCOMPARE(chapters->currentRow(), 2);
            QVERIFY(seeks.isEmpty());
            QTest::keyClick(chapters, Qt::Key_Return);
            QCOMPARE(seeks.size(), 1);
            QCOMPARE(seeks.takeFirst().first().toLongLong(), 60000);
            toggle->setFocus();
            QTRY_COMPARE(chapters->currentRow(), 1);
            const auto intro = chapters->visualItemRect(chapters->item(0)).center();
            QVERIFY(chapters->viewport()->rect().contains(intro));
            QTest::mouseClick(chapters->viewport(), Qt::LeftButton, {}, intro);
            QCOMPARE(seeks.size(), 1);
            QCOMPARE(seeks.takeFirst().first().toLongLong(), 0);
            state.positionMs = 0;
            f.app.updateState(state);
            QCOMPARE(chapters->currentRow(), 0);
            state.positionMs = 30000;
            f.app.updateState(state);
            QCOMPARE(chapters->currentRow(), 1);
            state.positionMs = 0;
            f.app.updateState(state);
        }
    }

    void watchReadingSurfacesKeepPlainTextAndNativeActions_data() {
        QTest::addColumn<bool>("rtl");
        QTest::newRow("left to right") << false;
        QTest::newRow("right to left") << true;
    }

    void watchReadingSurfacesKeepPlainTextAndNativeActions() {
        QFETCH(bool, rtl);
        Fixture f;
        f.view.setLayoutDirection(rtl ? Qt::RightToLeft : Qt::LeftToRight);
        auto item = video();
        item.description = "A good place to start\n0:12 <b>First stop</b>";
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        Result metadata;
        metadata.items = {item};
        f.respond(metadata);
        auto *description = control<QTextBrowser>(f.view, "Description");
        QVERIFY(description);
        QCOMPARE(description->frameShape(), QFrame::NoFrame);
        QCOMPARE(description->toPlainText(), item.description);
        const auto timestamp = description->document()->find("0:12").charFormat();
        QCOMPARE(timestamp.anchorHref(), "timestamp:12000");
        QVERIFY(!timestamp.fontUnderline());
        QCOMPARE(timestamp.foreground().color(), description->palette().link().color());
        QVERIFY(f.toggleSection("Comments"));
        QTRY_COMPARE(f.queries.size(), 2);
        MediaItem comment;
        comment.kind = Kind::Comment;
        comment.title = rtl ? QStringLiteral("@ليلى") : QStringLiteral("@River");
        comment.authorId = "author-id";
        comment.description = "<img src='https://fixture.invalid/'> 0:13";
        comment.extra["publishedText"] = "Yesterday";
        comment.extra["likeCount"] = 17;
        comment.extra["replies"] = QJsonObject{{"continuation", "thread"}};
        Result page;
        page.items = {comment, comment};
        f.respond(page);
        auto *panel = control<QTextBrowser>(f.view, "Comments");
        QVERIFY(panel);
        QCOMPARE(panel->frameShape(), QFrame::NoFrame);
        QVERIFY(panel->toPlainText().contains(comment.description));
        auto *document = panel->document();
        const auto author = document->find(comment.title);
        const auto published = document->find("Yesterday");
        const auto body = document->find("<img");
        const auto replies = document->find("View replies");
        QCOMPARE(author.charFormat().anchorHref(), "author:0");
        QVERIFY(!author.charFormat().fontUnderline());
        QVERIFY(author.charFormat().fontWeight() > body.charFormat().fontWeight());
        QCOMPARE(published.charFormat().foreground().color(), panel->palette().placeholderText().color());
        QVERIFY(!body.charFormat().isAnchor());
        QCOMPARE(document->find("0:13").charFormat().anchorHref(), "timestamp:13000");
        QCOMPARE(replies.charFormat().anchorHref(), "replies:0");
        QVERIFY(!replies.charFormat().fontUnderline());
        const auto indent = [rtl](const QTextCursor &cursor) {
            return rtl ? cursor.blockFormat().rightMargin() : cursor.blockFormat().leftMargin();
        };
        QVERIFY(indent(author) > 0);
        QCOMPARE(indent(author), indent(body));
        QCOMPARE(indent(author), indent(replies));
        QVERIFY(document->find(comment.title, replies).blockFormat().topMargin() > body.blockFormat().topMargin());
        panel->setTextCursor(body);
        auto palette = panel->palette();
        palette.setColor(QPalette::Link, QColor("#54279a"));
        palette.setColor(QPalette::PlaceholderText, QColor("#645c72"));
        panel->setPalette(palette);
        QTRY_COMPARE(document->find("0:13").charFormat().foreground().color(), palette.link().color());
        QCOMPARE(document->find("Yesterday").charFormat().foreground().color(), palette.placeholderText().color());
        QCOMPARE(panel->textCursor().selectedText(), body.selectedText());
        QSignalSpy activated(&f.view, &Details::activated);
        auto *uploader = control<QPushButton>(f.view, item.author);
        QVERIFY(uploader && uploader->isVisible());
        QTest::mouseClick(uploader, Qt::LeftButton);
        QCOMPARE(activated.size(), 1);
        const auto creator = activated.takeFirst().first().value<MediaItem>();
        QCOMPARE(creator.kind, Kind::Channel);
        QCOMPARE(creator.id, item.authorId);
        QCOMPARE(creator.instanceId, item.instanceId);
        auto insideName = author;
        insideName.setPosition(author.selectionStart() + 2);
        QTRY_VERIFY(panel->viewport()->rect().contains(panel->cursorRect(insideName).center()));
        QTest::mouseClick(panel->viewport(), Qt::LeftButton, {}, panel->cursorRect(insideName).center());
        QCOMPARE(activated.size(), 1);
        const auto commenter = activated.takeFirst().first().value<MediaItem>();
        QCOMPARE(commenter.kind, Kind::Channel);
        QCOMPARE(commenter.id, comment.authorId);
        QCOMPARE(commenter.title, comment.title);
        QCOMPARE(commenter.instanceId, item.instanceId);
        const int radius = panel->fontMetrics().lineSpacing();
        const QPoint avatar(rtl ? panel->viewport()->width() - radius : radius,
                            panel->cursorRect(insideName).top() + radius);
        QTest::mouseClick(panel->viewport(), Qt::LeftButton, {}, avatar);
        QCOMPARE(activated.size(), 1);
        QCOMPARE(activated.takeFirst().first().value<MediaItem>().toJson(), commenter.toJson());
        QTest::mousePress(panel->viewport(), Qt::LeftButton, {}, avatar);
        QTest::mouseRelease(panel->viewport(), Qt::LeftButton, {}, panel->viewport()->rect().center());
        QVERIFY(activated.isEmpty());
        QVERIFY(f.toggleSection("Comments"));
        auto *preview = f.view.findChild<QLabel *>("watchCommentPreview");
        QVERIFY(preview && preview->isVisible());
        const QPoint previewAvatar(rtl ? preview->width() - radius : radius, radius);
        const QPoint previewBody(preview->width() / 2, preview->height() - 1);
        QTest::mousePress(preview, Qt::LeftButton, {}, previewBody);
        QTest::mouseRelease(preview, Qt::LeftButton, {}, previewAvatar);
        QTest::mousePress(preview, Qt::LeftButton, {}, previewAvatar);
        QTest::mouseRelease(preview, Qt::LeftButton, {}, previewBody);
        QVERIFY(activated.isEmpty());
        QVERIFY(preview->isVisible());
        QTest::mouseClick(preview, Qt::LeftButton, {}, previewAvatar);
        QCOMPARE(activated.size(), 1);
        QCOMPARE(activated.takeFirst().first().value<MediaItem>().toJson(), commenter.toJson());
        QVERIFY(preview->isVisible());
        QTest::mouseClick(preview, Qt::LeftButton, {}, previewBody);
        QVERIFY(panel->isVisible());
        QCOMPARE(f.queries.size(), 2);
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
                      comment("Bare link", "youtu.be/testvideo01?t=1m55s"),
                      comment("Plain", "Just a note. Thank you!"),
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
        QVERIFY(text.indexOf("Bare link") > text.indexOf("Later"));
        QVERIFY(!text.contains("Just a note."));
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
        QCOMPARE(panel->document()->find("1:55").charFormat().anchorHref(), "timestamp:115000");
        follow->click();
        auto active = [panel] {
            return panel->extraSelections().value(0).cursor.selectedText();
        };
        QVERIFY(active().contains("Tie"));
        emit sort->activated(timed);
        QVERIFY(follow->isChecked());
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
        QVERIFY(panel->toPlainText().contains("Just a note. Thank you!"));
        QVERIFY(!panel->document()->find("Just a note.").charFormat().isAnchor());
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
            QVERIFY(f.openTranscriptFromMore());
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
        QVERIFY(f.openTranscriptFromMore());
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

    void copyTranscriptSharesThePlayerDialogWithoutOpeningOrRefetching() {
        Fixture f;
        f.store.setSetting("showComments", false);
        QSignalSpy notices(&f.app, &App::notification);
        PlayerState state;
        state.status = PlaybackStatus::Playing;
        state.item = video();
        state.item.extra["captions"] = QJsonArray{QJsonObject{{"label", "English"}},
                                                  QJsonObject{{"label", "Français"}}};
        f.app.updateState(state);
        f.view.showVideo(state.item, true);
        QVERIFY(!control<QToolButton>(f.view, "Transcript"));
        auto *clipboard = QApplication::clipboard();
        clipboard->setText("Keep me");
        QCoreApplication::processEvents();
        QVERIFY(f.queries.isEmpty());
        emit f.app.windowRequested("copy-transcript");
        emit f.app.windowRequested("copy-transcript");
        QTRY_COMPARE(f.queries.size(), 1);
        QCOMPARE(f.query().type, QueryType::Lyrics);
        QCOMPARE(f.query().id, state.item.id);
        QCOMPARE(f.query().instanceId, state.item.instanceId);
        QCOMPARE(f.query().options.value("label").toString(), "English");
        const auto first = f.id();
        auto *dialog = f.view.findChild<QDialog *>("transcriptDialog");
        QVERIFY(dialog && !dialog->isVisible());
        emit f.app.windowRequested("show-transcript");
        QVERIFY(dialog->isVisible() && !dialog->isModal());
        auto *language = control<QComboBox>(*dialog, "Transcript language");
        QVERIFY(language);
        language->setCurrentIndex(1);
        QTRY_COMPARE(f.queries.size(), 2);
        QCOMPARE(f.query().options.value("label").toString(), "Français");
        Result transcript;
        transcript.extra["lines"] = QJsonArray{
            QJsonObject{{"startMs", 0}, {"text", " Bonjour  à tous "}},
            QJsonObject{{"startMs", 500}, {"text", "Bonjour à tous"}},
            QJsonObject{{"startMs", 1000}, {"text", "   "}},
            QJsonObject{{"startMs", 2200}, {"text", "A & B < C"}}};
        emit f.app.queryFinished(first, transcript);
        QCOMPARE(clipboard->text(), "Keep me");
        emit f.app.windowRequested("copy-transcript");
        dialog->close();
        transcript.extra["label"] = "Français";
        state.status = PlaybackStatus::Loading;
        f.app.updateState(state);
        f.respond(transcript);
        QCOMPARE(clipboard->text(), "Bonjour à tous\nA & B < C");
        QVERIFY(!notices.isEmpty());
        auto *panel = control<QTextBrowser>(f.view, "Transcript");
        QVERIFY(panel && panel->document()->isEmpty());
        state.status = PlaybackStatus::Playing;
        f.app.updateState(state);
        clipboard->setText("Again");
        emit f.app.windowRequested("copy-transcript");
        QCOMPARE(clipboard->text(), "Bonjour à tous\nA & B < C");
        emit f.app.windowRequested("show-transcript");
        QVERIFY(panel->toPlainText().contains("A & B < C"));
        auto *copy = button(*dialog, "Copy transcript");
        QVERIFY(copy && copy->isEnabled());
        clipboard->setText("Again");
        copy->click();
        QCOMPARE(clipboard->text(), "Bonjour à tous\nA & B < C");
        state.item = video("testvideo02");
        f.app.updateState(state);
        QVERIFY(!dialog->isVisible());
        QVERIFY(!copy->isEnabled());
        QVERIFY(panel->document()->isEmpty());
        QCoreApplication::processEvents();
        QCOMPARE(f.queries.size(), 2);
    }

    void copyTranscriptFromMiniPlayerIsBoundToCurrentVideoAndProfile() {
        Fixture f;
        f.store.setSetting("showComments", false);
        f.store.setSetting("playbackCaptions", QVariantMap{{"remember", true}, {"language", "es"}});
        PlayerState state;
        state.status = PlaybackStatus::Paused;
        state.item = video();
        state.item.extra["captions"] = QJsonArray{QJsonObject{{"label", "English"}, {"languageCode", "en"}},
                                                  QJsonObject{{"label", "Español"}, {"languageCode", "es"}}};
        f.app.updateState(state);
        auto *clipboard = QApplication::clipboard();
        clipboard->setText("Previous");
        emit f.app.windowRequested("copy-transcript");
        QTRY_COMPARE(f.queries.size(), 1);
        QCOMPARE(f.query().options.value("label").toString(), "Español");
        Result response;
        response.extra["lines"] = QJsonArray{QJsonObject{{"startMs", 0}, {"text", "Hola"}}};
        f.respond(response);
        QCOMPARE(clipboard->text(), "Hola");
        clipboard->setText("Unchanged");
        state.item.id = "testvideo02";
        f.app.updateState(state);
        emit f.app.windowRequested("copy-transcript");
        QTRY_COMPARE(f.queries.size(), 2);
        f.view.showVideo(state.item, true);
        emit f.app.windowRequested("show-transcript");
        QCoreApplication::processEvents();
        QCOMPARE(f.queries.size(), 2);
        f.respond(response);
        QCOMPARE(clipboard->text(), "Hola");
        auto *panel = control<QTextBrowser>(f.view, "Transcript");
        QVERIFY(panel && panel->toPlainText().contains("Hola"));
        f.view.clear();
        clipboard->setText("Unchanged");
        state.item.id = "testvideo03";
        f.app.updateState(state);
        emit f.app.windowRequested("copy-transcript");
        QTRY_COMPARE(f.queries.size(), 3);
        const auto stale = f.id();
        state.item.instanceId = "other";
        f.app.updateState(state);
        QVERIFY(f.cancelled.contains({QVariant::fromValue(stale)}));
        emit f.app.queryFinished(stale, response);
        QCOMPARE(clipboard->text(), "Unchanged");
        emit f.app.windowRequested("copy-transcript");
        QTRY_COMPARE(f.queries.size(), 4);
        const auto pending = f.id();
        QVERIFY(f.store.switchProfile(f.store.addProfile("Other")));
        QVERIFY(f.cancelled.contains({QVariant::fromValue(pending)}));
        emit f.app.queryFinished(pending, response);
        QCOMPARE(clipboard->text(), "Unchanged");
    }

    void openingDetailsTranscriptDoesNotTransferPendingPlayerCopy() {
        Fixture f;
        PlayerState state;
        state.status = PlaybackStatus::Playing;
        state.item = video();
        state.item.extra["captions"] = QJsonArray{QJsonObject{{"label", "English"}}};
        f.app.updateState(state);
        f.view.showVideo(state.item);
        QTRY_COMPARE(f.queries.size(), 1);
        Result metadata;
        metadata.items = {state.item};
        f.respond(metadata);
        auto *clipboard = QApplication::clipboard();
        clipboard->setText("Unchanged");
        emit f.app.windowRequested("copy-transcript");
        QTRY_COMPARE(f.queries.size(), 2);
        QVERIFY(f.openTranscriptFromMore());
        state.item = video("testvideo02");
        f.app.updateState(state);
        Result transcript;
        transcript.extra["lines"] = QJsonArray{QJsonObject{{"startMs", 0}, {"text", "First video"}}};
        f.respond(transcript);
        QCOMPARE(clipboard->text(), "Unchanged");
        auto *panel = control<QTextBrowser>(f.view, "Transcript");
        QVERIFY(panel && panel->isVisible() && panel->toPlainText().contains("First video"));
    }

    void copyTranscriptFailuresPreserveClipboard() {
        Fixture f;
        PlayerState state;
        state.status = PlaybackStatus::Playing;
        state.item = video();
        f.app.updateState(state);
        auto *clipboard = QApplication::clipboard();
        clipboard->setText("Previous");
        QSignalSpy notices(&f.app, &App::notification);
        emit f.app.windowRequested("copy-transcript");
        QVERIFY(!notices.isEmpty());
        state.item.extra["captions"] = QJsonArray{QJsonObject{{"label", "English"}}};
        state.item.url = QUrl::fromLocalFile("/tmp/example.mp4");
        f.app.updateState(state);
        emit f.app.windowRequested("copy-transcript");
        QCoreApplication::processEvents();
        QVERIFY(f.queries.isEmpty());
        state.item.url.clear();
        f.app.updateState(state);
        Result wrongLanguage;
        wrongLanguage.extra["label"] = "Other";
        wrongLanguage.extra["lines"] = QJsonArray{QJsonObject{{"startMs", 0}, {"text", "Wrong"}}};
        Result wrongInstance = wrongLanguage;
        wrongInstance.extra["label"] = "English";
        wrongInstance.instanceId = "other";
        Result offline;
        offline.error = "Offline";
        for (const auto &result : {wrongLanguage, wrongInstance, offline, Result{}}) {
            const auto next = f.queries.size() + 1;
            emit f.app.windowRequested("copy-transcript");
            QTRY_COMPARE(f.queries.size(), next);
            notices.clear();
            f.respond(result);
            QVERIFY(!notices.isEmpty());
            QCOMPARE(clipboard->text(), "Previous");
        }
    }

    void transcriptExportFollowsCurrentLanguageAndMedia() {
        Fixture f;
        QSignalSpy exports(&PlaybackSources::forApp(f.app), &PlaybackSources::transcriptExportRequested);
        auto item = video();
        item.extra["captions"] = QJsonArray{QJsonObject{{"label", "One"}}, QJsonObject{{"label", "Two"}}};
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        const auto details = f.id();
        QVERIFY(f.openTranscriptFromMore());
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
        QVERIFY(section && sort && sort->isVisible());
        QCOMPARE(section->currentData().toString(), "videos");
        QCOMPARE(sort->currentData().toString(), "newest");
        QVERIFY(!f.query().options.contains("tab"));
        Result page;
        page.extra["channel"] = channel.toJson();
        page.items = {video()};
        page.continuation = "next";
        f.respond(page);
        auto *more = button(f.view, "Load more");
        QVERIFY(more);
        more->click();
        QTRY_COMPARE(f.queries.size(), 2);
        QCOMPARE(f.query().options.value("tab").toString(), "videos");
        QCOMPARE(f.query().options.value("sort").toString(), "newest");
        QCOMPARE(f.query().continuation, "next");
        const auto pending = f.id();
        QTest::keyClick(sort, Qt::Key_Down);
        QTRY_COMPARE(f.queries.size(), 3);
        QVERIFY(f.cancelled.contains({QVariant::fromValue(pending)}));
        QCOMPARE(f.query().page, 1);
        QVERIFY(f.query().continuation.isEmpty());
        QCOMPARE(f.query().options.value("sort").toString(), "oldest");
        QTest::keyClick(sort, Qt::Key_End);
        QTRY_COMPARE(f.queries.size(), 4);
        QCOMPARE(f.query().options.value("sort").toString(), "popular");
        auto *search = control<QLineEdit>(f.view, "Search this channel");
        QVERIFY(search);
        QTest::keyClicks(search, "term");
        QTest::keyClick(search, Qt::Key_Return);
        QTRY_COMPARE(f.queries.size(), 5);
        QVERIFY(!sort->isVisible());
        QVERIFY(!f.query().options.contains("sort"));
        QTest::keyClick(section, Qt::Key_Down);
        QTRY_COMPARE(f.queries.size(), 6);
        QCOMPARE(f.query().options.value("tab").toString(), "shorts");
        QVERIFY(!f.query().options.contains("sort"));
    }

    void channelProfileArrivingAfterPlaylistSelectionKeepsSelection() {
        Fixture f;
        auto channel = video("channel-id");
        channel.kind = Kind::Channel;
        channel.extra["authenticated"] = true;
        f.view.showChannel(channel);
        QTRY_COMPARE(f.queries.size(), 1);
        const auto profile = f.id();
        auto *playlists = button(f.view, "Playlists");
        QVERIFY(playlists);
        QTest::mouseClick(playlists, Qt::LeftButton);
        QTRY_COMPARE(f.queries.size(), 2);
        QVERIFY(!f.cancelled.contains({QVariant::fromValue(profile)}));
        QCOMPARE(f.query().options.value("tab").toString(), "playlists");
        QVERIFY(!f.query().options.contains("sort"));
        MediaItem playlist;
        playlist.kind = Kind::Playlist;
        playlist.title = "Projects";
        playlist.id = "playlist-id";
        Result page;
        page.items = {playlist};
        f.respond(page);
        channel.description = "About this creator";
        Result metadata;
        metadata.extra["channel"] = channel.toJson();
        metadata.items = {video(), video("testvideo02")};
        emit f.app.queryFinished(profile, metadata);
        auto *tabs = f.view.findChild<QTabWidget *>();
        auto *list = f.view.findChild<QListView *>("catalogResults");
        QVERIFY(tabs && list);
        QCOMPARE(list->model()->rowCount(), 1);
        QCOMPARE(f.view.channelState().value("tab").toString(), "playlists");
        tabs->setCurrentIndex(0);
        auto *description = control<QTextBrowser>(f.view, "Description");
        QVERIFY(description && description->isVisible());
        QCOMPARE(description->toPlainText(), channel.description);
        tabs->setCurrentIndex(1);
        QSignalSpy activated(&f.view, &Details::activated);
        list->setCurrentIndex(list->model()->index(0, 0));
        QTest::keyClick(list, Qt::Key_Return);
        QCOMPARE(activated.size(), 1);
        const auto selected = activated.takeFirst().first().value<MediaItem>();
        QCOMPARE(selected.id, playlist.id);
        QCOMPARE(selected.instanceId, channel.instanceId);
        QVERIFY(selected.extra.value("authenticated").toBool());
        QVERIFY(selected.extra.value("fromChannel").toBool());
        auto *videos = button(f.view, "Videos");
        QVERIFY(videos);
        QTest::mouseClick(videos, Qt::LeftButton);
        QTRY_COMPARE(f.queries.size(), 3);
        QCOMPARE(f.query().options.value("tab").toString(), "videos");
        QCOMPARE(f.query().options.value("sort").toString(), "newest");
    }

    void channelStateRestoresSortAndSearchAndCancelsStaleProfile() {
        Fixture f;
        auto channel = video("channel-id");
        channel.kind = Kind::Channel;
        const QVariantMap selected{{"tab", "videos"}, {"sort", "popular"}, {"search", "live"}};
        f.view.showChannel(channel, selected);
        QTRY_COMPARE(f.queries.size(), 2);
        QCOMPARE(f.query().options.value("tab").toString(), "search");
        QCOMPARE(f.query().text, "live");
        QVERIFY(!f.query().options.contains("sort"));
        QCOMPARE(f.view.channelState(), selected);
        const auto profile = f.queries.first().first().toULongLong();
        auto *search = control<QLineEdit>(f.view, "Search this channel");
        QVERIFY(search);
        QCOMPARE(search->text(), "live");
        search->selectAll();
        QTest::keyClick(search, Qt::Key_Backspace);
        QTRY_COMPARE(f.queries.size(), 3);
        QCOMPARE(f.query().options.value("tab").toString(), "videos");
        QCOMPARE(f.query().options.value("sort").toString(), "popular");
        const auto state = f.view.channelState();
        f.view.showVideo(video());
        QVERIFY(f.view.channelState().isEmpty());
        QVERIFY(f.cancelled.contains({QVariant::fromValue(profile)}));
        QTRY_COMPARE(f.queries.size(), 4);
        f.view.showChannel(channel, state);
        QTRY_COMPARE(f.queries.size(), 6);
        QCOMPARE(f.query().options.value("tab").toString(), "videos");
        QCOMPARE(f.query().options.value("sort").toString(), "popular");
        QCOMPARE(f.view.channelState(), state);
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

    void artworkWaitsUntilVisibleAndUsesTheLatestMetadata() {
        Fixture f;
        QSignalSpy images(&f.app, &App::imageRequested);
        auto *artwork = f.view.findChild<QWidget *>("detailArtwork");
        QVERIFY(artwork);
        auto item = video();
        item.thumbnail = QUrl("https://fixture.invalid/preview");
        f.view.resize(280, 420);
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        QVERIFY(!artwork->isVisible());
        QCOMPARE(images.size(), 0);

        item.thumbnail = QUrl("https://fixture.invalid/updated");
        Result result;
        result.items = {item};
        f.respond(result);
        f.view.hide();
        f.view.resize(850, 520);
        QCoreApplication::processEvents();
        QCOMPARE(images.size(), 0);

        f.view.show();
        QTRY_VERIFY(artwork->isVisible());
        QTRY_COMPARE(images.size(), 1);
        QCOMPARE(images.first().at(1).value<MediaItem>().thumbnail, item.thumbnail);
        QCOMPARE(images.first().at(2).toSize(), QSize(640, 360));
        emit f.app.imageReady(images.first().first().toULongLong(), {});
        f.view.resize(280, 420);
        f.view.resize(850, 520);
        QCoreApplication::processEvents();
        QCOMPARE(images.size(), 1);
        f.store.setSetting("showThumbnails", false);
        QVERIFY(!artwork->isVisible());
        f.store.setSetting("showThumbnails", true);
        QTRY_COMPARE(images.size(), 2);
    }

    void artworkCannotCarryOverBetweenProviders() {
        Fixture f;
        QSignalSpy images(&f.app, &App::imageRequested);
        auto item = video();
        item.isPublic = true;
        item.thumbnail = QUrl("https://fixture.invalid/shared");
        f.view.showVideo(item);
        QTRY_COMPARE(f.queries.size(), 1);
        QTRY_COMPARE(images.size(), 1);
        const auto previous = images.first().first();
        item.instanceId = "other";
        Result result;
        result.instanceId = item.instanceId;
        result.items = {item};
        f.respond(result);
        QVERIFY(f.cancelled.contains({previous}));
        QTRY_COMPARE(images.size(), 2);
        QCOMPARE(images.last().at(1).value<MediaItem>().instanceId, item.instanceId);
        auto *artwork = f.view.findChild<QWidget *>("detailArtwork");
        QVERIFY(artwork && artwork->isVisible());
        const auto before = artwork->grab().toImage();
        QImage stale(64, 36, QImage::Format_RGB32);
        stale.fill(Qt::red);
        emit f.app.imageReady(previous.toULongLong(), stale);
        QCOMPARE(artwork->grab().toImage(), before);
        emit f.app.imageReady(images.last().first().toULongLong(), stale);
        QVERIFY(artwork->grab().toImage() != before);
        f.view.resize(280, 420);
        f.view.resize(850, 520);
        QCoreApplication::processEvents();
        QCOMPARE(images.size(), 2);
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
