#include "playback/transport.h"
#include "playback/engine.h"
#include "core/sources.h"

#include <QApplication>
#include <QEnterEvent>
#include <QHBoxLayout>
#include <QJsonArray>
#include <QKeyEvent>
#include <QLabel>
#include <QMouseEvent>
#include <QScopeGuard>
#include <QScrollArea>
#include <QScrollBar>
#include <QSignalSpy>
#include <QSlider>
#include <QStyle>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>
#include <QToolButton>
#include <QVariantAnimation>
#include <QWheelEvent>
#include <QWindow>

#include <utility>

using namespace videre;

namespace {
struct MusicPlayer {
    QTemporaryDir root;
    Store store{root.path()};
    App app{store};
    PlaybackTransport transport{app, true};
    PlayerState state;

    MusicPlayer() {
        state.item.id = "first";
        state.item.kind = Kind::Song;
        state.status = PlaybackStatus::Paused;
        state.positionMs = 25000;
        state.durationMs = 60000;
        state.seekable = true;
        auto second = state.item;
        second.id = "second";
        app.enqueue({state.item, second});
        app.updateState(state);
        transport.resize(920, 120);
        transport.show();
    }

    QToolButton *button(const QString &name) {
        return transport.findChild<QToolButton *>(name);
    }

    QRect bounds(const QWidget *widget) const {
        const QRect rect(widget->mapTo(&transport, QPoint()), widget->size());
        return QStyle::visualRect(transport.layoutDirection(), transport.rect(), rect);
    }
};
}

class GestureTest : public QObject {
    Q_OBJECT

private slots:
    void transcriptActionsStaySeparateFromVideoCaptions() {
        MusicPlayer p;
        auto *cc = p.button("playerCaptions");
        auto *copy = p.button("copyTranscript");
        auto *show = p.button("showTranscript");
        QVERIFY(cc && copy && show);
        QVERIFY(!copy->isVisible() && !show->isVisible());
        p.state.item.kind = Kind::Video;
        p.state.item.isPublic = true;
        p.state.item.id = "video000001";
        p.state.item.instanceId = "fixture";
        p.state.hasVideo = true;
        p.app.updateState(p.state);
        QVERIFY(cc->isVisible() && copy->isHidden() && show->isHidden());
        QVERIFY(!copy->isEnabled());
        QVERIFY(!copy->toolTip().isEmpty());
        p.state.item.extra["captions"] = QJsonArray{QJsonObject{{"label", "  "}}};
        p.app.updateState(p.state);
        QVERIFY(!copy->isEnabled());
        const QJsonArray tracks{QJsonObject{{"label", "English"}, {"languageCode", "en"}}};
        p.state.item.extra["captions"] = tracks;
        p.app.updateState(p.state);
        QVERIFY(copy->isEnabled());
        QCOMPARE(copy->accessibleName(), "Copy transcript");
        QCOMPARE(copy->toolTip(), copy->accessibleName());
        QCOMPARE(show->accessibleName(), "Open transcript…");
        QVERIFY(copy->isHidden() && show->isHidden() && show->isEnabled());
        QSignalSpy actions(&p.app, &App::windowRequested);
        QSignalSpy copies(&p.transport, &PlaybackTransport::copyTranscriptRequested);
        QSignalSpy captions(&p.transport, &PlaybackTransport::captionsRequested);
        copy->click();
        QTest::keyClick(copy, Qt::Key_Space);
        QTest::keyClick(copy, Qt::Key_Return);
        QTest::keyClick(copy, Qt::Key_Enter, Qt::KeypadModifier);
        QCOMPARE(copies.size(), 4);
        QVERIFY(actions.isEmpty() && captions.isEmpty());
        QTest::keyClick(show, Qt::Key_Return);
        QCOMPARE(actions.size(), 1);
        QCOMPARE(actions.first().first().toString(), "show-transcript");
        QCOMPARE(copies.size(), 4);
        QTest::keyClick(cc, Qt::Key_Space);
        QCOMPARE(captions.size(), 1);
        QCOMPARE(captions.first().first().value<QWidget *>(), cc);
        p.state.item.id = "video000002";
        p.state.item.extra = {};
        p.app.updateState(p.state);
        QVERIFY(!copy->isEnabled() && !show->isEnabled());
        show->click();
        QCOMPARE(actions.size(), 1);
        copy->click();
        QCOMPARE(copies.size(), 4);
        p.state.casting = true;
        p.app.updateState(p.state);
        QVERIFY(!cc->isVisible() && !copy->isVisible());
        p.state.casting = false;
        p.state.item.kind = Kind::LocalVideo;
        p.state.item.url = QUrl::fromLocalFile("/generated/video.mp4");
        p.state.item.extra["captions"] = tracks;
        p.app.updateState(p.state);
        QVERIFY(cc->isVisible() && !copy->isVisible() && !show->isVisible());
    }

    void downloadTargetsTheCurrentRemoteSongOrVideo() {
        MusicPlayer p;
        PlaybackTransport mini(p.app, false);
        mini.resize(920, mini.height());
        mini.show();
        auto *mainAction = p.button("downloadCurrent");
        auto *miniAction = mini.findChild<QToolButton *>("downloadCurrent");
        QVERIFY(mainAction && miniAction);
        QSignalSpy downloads(&p.app, &App::downloadRequested);
        p.state.item.isPublic = true;
        p.state.item.instanceId = "fixture";
        for (const auto kind : {Kind::Song, Kind::Video}) {
            p.state.item.kind = kind;
            p.state.item.id = kind == Kind::Song ? "audio000001" : "video000001";
            p.state.hasVideo = kind == Kind::Video;
            p.app.updateState(p.state);
            QCOMPARE(mainAction->isVisible(), kind == Kind::Song);
            QVERIFY(miniAction->isVisible());
            QCOMPARE(mainAction->accessibleName(), "Download");
            if (kind == Kind::Song)
                QTest::keyClick(mainAction, Qt::Key_Space);
            else
                mainAction->click();
            QTest::mouseClick(miniAction, Qt::LeftButton);
            QCOMPARE(downloads.size(), 2);
            for (const auto &request : std::as_const(downloads))
                QCOMPARE(request.first().value<MediaItem>().key(), p.state.item.key());
            downloads.clear();
        }
        mini.resize(300, mini.height());
        QVERIFY(!miniAction->isVisible());
        p.state.item.live = true;
        p.app.updateState(p.state);
        QVERIFY(!mainAction->isVisible());
        p.state.item.live = false;
        p.state.item.url = QUrl::fromLocalFile("/generated/video.mp4");
        p.app.updateState(p.state);
        QVERIFY(!mainAction->isVisible());
        p.state.item.url = QUrl{};
        p.state.status = PlaybackStatus::Stopped;
        p.app.updateState(p.state);
        QVERIFY(!mainAction->isVisible());
        mainAction->click();
        QVERIFY(downloads.isEmpty());
    }

    void videoSkipStepChangesLabelsAndTargetsTogether() {
        MusicPlayer p;
        p.state.item.kind = Kind::Video;
        p.state.hasVideo = true;
        p.app.updateState(p.state);
        p.store.setSetting("skipStep", 15);
        auto *back = p.button("backwardSeek");
        auto *forward = p.button("forwardSeek");
        QVERIFY(back && forward);
        QCOMPARE(back->accessibleName(), "Back 15 seconds");
        QCOMPARE(forward->toolTip(), "Forward 15 seconds");
        QVERIFY(back->isHidden() && forward->isHidden());
        p.state.hasVideo = false;
        p.app.updateState(p.state);
        QVERIFY(back->isVisible() && forward->isVisible());
        QSignalSpy seeks(&p.app, &App::seekRequested);
        QTest::keyClick(back, Qt::Key_Space);
        QCOMPARE(seeks.size(), 1);
        QCOMPARE(seeks.first().first().toLongLong(), 10000);
        QTest::keyClick(forward, Qt::Key_Space);
        QCOMPARE(seeks.size(), 2);
        QCOMPARE(seeks.last().first().toLongLong(), 25000);
        p.state.item.kind = Kind::Song;
        p.state.hasVideo = false;
        p.app.updateState(p.state);
        QCOMPARE(back->toolTip(), "Back 10 seconds");
        QCOMPARE(forward->toolTip(), "Forward 10 seconds");
    }

    void videoSeekLabelsFollowTheActiveProfile() {
        MusicPlayer p;
        const auto other = p.store.addProfile("Second");
        p.state.item.kind = Kind::Video;
        p.state.hasVideo = true;
        p.app.updateState(p.state);
        p.store.setSetting("skipStep", 15);
        auto *forward = p.button("forwardSeek");
        QVERIFY(forward);
        QCOMPARE(forward->toolTip(), "Forward 15 seconds");
        QVERIFY(p.store.switchProfile(other));
        p.app.updateState(p.state);
        QCOMPARE(forward->toolTip(), "Forward 10 seconds");
    }

    void reducedMotionStillProvidesImmediateHoverFeedback() {
        const auto original = qApp->property("reduceMotion");
        const auto restore = qScopeGuard([original] { qApp->setProperty("reduceMotion", original); });
        qApp->setProperty("reduceMotion", true);
        MusicPlayer p;
        auto *sound = p.button("audioSettings");
        QVERIFY(sound && sound->isVisible());
        QEvent leave(QEvent::Leave);
        QApplication::sendEvent(sound, &leave);
        const auto idle = sound->grab().toImage();
        const auto point = sound->rect().center();
        QEnterEvent enter(point, sound->mapTo(&p.transport, point), sound->mapToGlobal(point));
        QApplication::sendEvent(sound, &enter);
        QVERIFY(sound->grab().toImage() != idle);
        for (const auto *fade : sound->findChildren<QVariantAnimation *>())
            QCOMPARE(fade->state(), QAbstractAnimation::Stopped);
        QApplication::sendEvent(sound, &leave);
        QCOMPARE(sound->grab().toImage(), idle);
    }

    void theaterAndFullscreenUseDistinctVideoActions() {
        MusicPlayer p;
        auto *theater = p.button("theaterMode");
        auto *fullscreen = p.button("playerFullscreen");
        auto *pip = p.button("playerPip");
        QVERIFY(theater && fullscreen && pip);
        QVERIFY(!theater->isVisible() && !fullscreen->isVisible());
        p.state.item.kind = Kind::Video;
        p.state.hasVideo = true;
        p.app.updateState(p.state);
        QCoreApplication::processEvents();
        QVERIFY(theater->isVisible() && fullscreen->isVisible());
        QCOMPARE(theater->toolTip(), "Theater mode (T)");
        QCOMPARE(fullscreen->toolTip(), "Fullscreen video (F)");
        QCOMPARE(pip->toolTip(), "Picture in picture (Ctrl+Shift+P)");
        QCOMPARE(pip->nextInFocusChain(), theater);
        QCOMPARE(theater->nextInFocusChain(), fullscreen);
        QSignalSpy actions(&p.app, &App::windowRequested);
        QSignalSpy toggles(&p.transport, &PlaybackTransport::fullscreenRequested);
        QSignalSpy popouts(&p.transport, &PlaybackTransport::pipRequested);
        QTest::keyClick(pip, Qt::Key_Space);
        QCOMPARE(popouts.size(), 1);
        QVERIFY(toggles.isEmpty() && actions.isEmpty());
        QTest::keyClick(theater, Qt::Key_Return);
        QCOMPARE(actions.size(), 1);
        QCOMPARE(actions.first().first().toString(), "theater");
        QVERIFY(toggles.isEmpty());
        emit p.app.windowRequested("theater-on");
        QVERIFY(theater->isChecked());
        QCOMPARE(theater->accessibleName(), "Exit theater mode");
        QCOMPARE(theater->toolTip(), "Exit theater mode (T)");
        emit p.app.windowRequested("theater-off");
        QVERIFY(!theater->isChecked());
        QCOMPARE(theater->accessibleName(), "Theater mode");
        p.transport.setVideoDetached(true, false);
        QVERIFY(!theater->isVisible() && fullscreen->isVisible());
        QCOMPARE(fullscreen->accessibleName(), "Fullscreen video");
        p.transport.setVideoDetached(true, true);
        QCOMPARE(fullscreen->accessibleName(), "Exit fullscreen");
        QCOMPARE(fullscreen->toolTip(), "Exit fullscreen (F)");
        QTest::keyClick(fullscreen, Qt::Key_Space);
        QCOMPARE(toggles.size(), 1);
        p.transport.setVideoDetached(false);
        QVERIFY(theater->isVisible());
        p.transport.resize(210, 120);
        QVERIFY(theater->isVisible() && fullscreen->isVisible() && pip->isVisible());
    }

    void videoControlGroupsLeaveThePictureVisible() {
        MusicPlayer p;
        auto *gear = p.button("playbackOptions");
        auto *pip = p.button("playerPip");
        auto *elapsed = p.transport.findChild<QLabel *>("elapsedTime");
        auto *volume = p.transport.findChild<QSlider *>("playerVolume");
        QVERIFY(gear && pip && elapsed && volume);
        const auto background = [&] {
            QImage pixels(p.transport.size(), QImage::Format_ARGB32_Premultiplied);
            pixels.fill(Qt::transparent);
            p.transport.render(&pixels, {}, {}, {});
            return pixels;
        };
        const auto center = [&](QWidget *item) { return item->mapTo(&p.transport, item->rect().center()); };
        p.state.item.kind = Kind::Video;
        p.state.hasVideo = true;
        p.app.updateState(p.state);
        QCoreApplication::processEvents();
        const auto overlay = background();
        for (auto point : {center(gear), (center(gear) + center(pip)) / 2, center(elapsed), center(volume)}) {
            const auto shade = overlay.pixelColor(point);
            QVERIFY(shade.alpha() > 0 && shade.alpha() < 255);
            QVERIFY(shade.lightness() < 64);
        }
        QVERIFY(overlay.pixelColor(p.transport.width() / 2, center(gear).y()).alpha() == 0);
        QSignalSpy options(&p.transport, &PlaybackTransport::optionsRequested);
        p.transport.resize(210, p.transport.sizeHint().height());
        QCoreApplication::processEvents();
        QVERIFY(p.transport.childAt(center(gear)) == gear);
        QTest::mouseClick(gear, Qt::LeftButton);
        QCOMPARE(options.size(), 1);
        QCOMPARE(options.first().first().value<QWidget *>(), gear);
        p.state.item.kind = Kind::Song;
        p.state.hasVideo = false;
        p.app.updateState(p.state);
        p.transport.resize(920, 120);
        QCoreApplication::processEvents();
        QCOMPARE(background().pixelColor(center(gear)).alpha(), 0);
    }

    void narrowVideoPrioritizesDisplayModes() {
        MusicPlayer p;
        p.state.item.kind = Kind::Video;
        p.state.hasVideo = true;
        p.state.durationMs = 42723000;
        p.app.updateState(p.state);
        auto *volume = p.transport.findChild<QSlider *>("playerVolume");
        QVERIFY(volume);
        for (const auto *mode : {"theater-off", "theater-on"}) {
            emit p.app.windowRequested(mode);
            for (int width : {210, 240, 320, 390, 480, 620, 640, 660}) {
                p.transport.resize(width, p.transport.sizeHint().height());
                QCoreApplication::processEvents();
                QRect previous;
                for (const auto *name : {"playerPlay", "playbackOptions", "playerPip", "theaterMode", "playerFullscreen"}) {
                    auto *button = p.button(name);
                    QVERIFY2(button && button->isVisible(), name);
                    const auto bounds = p.bounds(button);
                    QVERIFY(p.transport.rect().contains(bounds));
                    QVERIFY(bounds.left() > previous.right());
                    previous = bounds;
                }
                if (width >= 390)
                    QVERIFY(volume->isVisible());
                if (width >= 620) {
                    p.transport.setSponsorAction("Play once", QString(100, 'W'));
                    QCoreApplication::processEvents();
                    QVERIFY(p.button("sponsorAction")->isVisible());
                    QVERIFY(p.button("theaterMode")->isVisible());
                    QVERIFY(p.button("playerFullscreen")->isVisible());
                    QVERIFY(p.button("playerPip")->isVisible());
                    QVERIFY(p.button("playerMute")->isVisible() && volume->isVisible());
                    p.transport.setSponsorAction({});
                }
            }
        }
    }

    void theaterRejectsInactiveVideoWithoutChangingItsCheckedState() {
        MusicPlayer p;
        p.state.item.kind = Kind::Video;
        p.state.hasVideo = true;
        p.app.updateState(p.state);
        auto *theater = p.button("theaterMode");
        QVERIFY(theater && theater->isVisible() && theater->isEnabled());
        QSignalSpy actions(&p.app, &App::windowRequested);
        for (auto status : {PlaybackStatus::Error, PlaybackStatus::Stopped}) {
            const bool checked = status == PlaybackStatus::Error;
            emit p.app.windowRequested(checked ? "theater-on" : "theater-off");
            actions.clear();
            p.state.status = status;
            p.app.updateState(p.state);
            QVERIFY(!theater->isEnabled());
            QTest::mouseClick(theater, Qt::LeftButton);
            QTest::keyClick(theater, Qt::Key_Space);
            QCOMPARE(theater->isChecked(), checked);
            QVERIFY(actions.isEmpty());
            p.state.status = PlaybackStatus::Playing;
            p.app.updateState(p.state);
            QVERIFY(theater->isEnabled());
            QTest::mouseClick(theater, Qt::LeftButton);
            QCOMPARE(actions.size(), 1);
            QCOMPARE(actions.first().first().toString(), "theater");
        }
    }

    void expandedVideoControlsFollowTheTimeline() {
        MusicPlayer p;
        p.state.item.kind = Kind::Video;
        p.state.hasVideo = true;
        p.app.updateState(p.state);
        p.transport.setChapters({{"Introduction", 0}, {"Next section", 25500}});
        QCoreApplication::processEvents();
        auto *seek = p.transport.findChild<QSlider *>("playerSeek");
        auto *play = p.button("playerPlay");
        auto *mute = p.button("playerMute");
        auto *volume = p.transport.findChild<QSlider *>("playerVolume");
        auto *elapsed = p.transport.findChild<QLabel *>("elapsedTime");
        auto *total = p.transport.findChild<QLabel *>("duration");
        auto *remaining = p.transport.findChild<QLabel *>("remainingTime");
        auto *chapter = p.transport.findChild<QLabel *>("playerChapter");
        QVERIFY(seek && play && mute && volume && elapsed && total && remaining && chapter);
        const QList<QWidget *> controls{
            play, mute, volume, elapsed, total, remaining, chapter, p.button("playerCaptions"), p.button("audioSettings"),
            p.button("playbackOptions"), p.button("playerPip"), p.button("theaterMode"), p.button("playerFullscreen")
        };
        int previousRight = -1;
        for (const auto *control : controls) {
            QVERIFY(control && control->isVisible());
            const auto rect = p.bounds(control);
            QVERIFY(p.transport.rect().contains(rect));
            QVERIFY(rect.left() > previousRight);
            QVERIFY(rect.top() > p.bounds(seek).bottom());
            QVERIFY(rect.top() <= p.bounds(play).center().y() && rect.bottom() >= p.bounds(play).center().y());
            previousRight = rect.right();
        }
        QVERIFY(p.bounds(total).right() < p.transport.width() / 2);
        QVERIFY(p.bounds(p.button("playerCaptions")).left() > p.transport.width() / 2);
        QCOMPARE(elapsed->text(), "0:25");
        QVERIFY(total->text().contains("1:00"));
        QCOMPARE(remaining->text(), "(0:35)");
        QCOMPARE(chapter->text(), "Introduction");
        p.transport.setSeekPreview(25500);
        QCOMPARE(chapter->text(), "Next section");
        QCOMPARE(remaining->text(), "(0:34)");
        p.transport.setSeekPreview(-1);
        QCOMPARE(chapter->text(), "Introduction");
        QCOMPARE(remaining->text(), "(0:35)");
        QCOMPARE(play->accessibleName(), "Play");
        QSignalSpy pauses(&p.app, &App::pauseRequested);
        QTest::mouseClick(play, Qt::LeftButton);
        QCOMPARE(pauses.size(), 1);
        QCOMPARE(pauses.first().first().toBool(), false);
        p.state.status = PlaybackStatus::Playing;
        p.app.updateState(p.state);
        QCOMPARE(play->accessibleName(), "Pause");
        QTest::keyClick(play, Qt::Key_Space);
        QCOMPARE(pauses.size(), 2);
        QCOMPARE(pauses.last().first().toBool(), true);
    }

    void chapterClearsOnCompletionAndSurvivesBuffering() {
        MusicPlayer p;
        p.state.item.kind = Kind::Video;
        p.state.hasVideo = true;
        p.app.updateState(p.state);
        p.transport.setChapters({{"Introduction", 0}});
        auto *chapter = p.transport.findChild<QLabel *>("playerChapter");
        QVERIFY(chapter);
        p.state.status = PlaybackStatus::Loading;
        p.app.updateState(p.state);
        QCOMPARE(chapter->text(), "Introduction");
        p.state.status = PlaybackStatus::Stopped;
        p.state.hasVideo = false;
        p.app.updateState(p.state);
        p.state.item.id = "video000002";
        p.state.status = PlaybackStatus::Loading;
        p.app.updateState(p.state);
        QVERIFY(chapter->text().isEmpty());
    }

    void narrowVideoKeepsUnavailableClocksHiddenDuringPlayback() {
        MusicPlayer p;
        p.state.item.kind = Kind::Video;
        p.state.hasVideo = true;
        p.transport.resize(210, 100);
        auto *total = p.transport.findChild<QLabel *>("duration");
        auto *live = p.button("goLive");
        auto *seek = p.transport.findChild<QSlider *>("playerSeek");
        QVERIFY(total && live && seek);
        struct VisibilityProbe final : QObject {
            int transitions = 0;
            bool eventFilter(QObject *, QEvent *event) override {
                if (event->type() == QEvent::Show || event->type() == QEvent::Hide)
                    ++transitions;
                return false;
            }
        } probe;
        total->installEventFilter(&probe);
        live->installEventFilter(&probe);
        for (bool dvr : {false, true}) {
            p.state.item.live = dvr;
            p.app.updateState(p.state);
            QVERIFY(total->isHidden() && live->isHidden());
            probe.transitions = 0;
            for (int tick = 0; tick < 120; ++tick) {
                p.state.durationMs += 100;
                p.state.positionMs += 100;
                p.app.updateState(p.state);
            }
            QCOMPARE(seek->value(), p.state.positionMs);
            QCOMPARE(seek->maximum(), p.state.durationMs);
            QCOMPARE(probe.transitions, 0);
            p.transport.resize(920, 100);
            QCOMPARE(total->isVisible(), !dvr);
            QCOMPARE(live->isVisible(), dvr);
            p.transport.resize(210, 100);
            QVERIFY(total->isHidden() && live->isHidden());
        }
        p.state.hasVideo = false;
        p.state.item.kind = Kind::Song;
        p.app.updateState(p.state);
        QVERIFY(live->isVisible() && total->isHidden());
    }

    void embeddedVideoSeekWheelScrollsThePage() {
        QScrollArea scroll;
        auto *body = new QWidget;
        body->resize(930, 1100);
        scroll.setWidget(body);
        scroll.setVerticalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        scroll.resize(980, 430);
        MusicPlayer p;
        p.transport.setParent(body);
        p.transport.move(0, 160);
        p.transport.show();
        p.state.item.kind = Kind::Video;
        p.state.hasVideo = true;
        p.state.volume = 0.5;
        p.app.updateState(p.state);
        scroll.show();
        QVERIFY(QTest::qWaitForWindowExposed(&scroll));
        auto *seek = p.transport.findChild<QSlider *>("playerSeek");
        auto *volume = p.transport.findChild<QSlider *>("playerVolume");
        auto *bar = scroll.verticalScrollBar();
        QVERIFY(seek && volume && bar->maximum() > 0);
        QSignalSpy seeks(&p.app, &App::seekRequested);
        QSignalSpy volumes(&p.app, &App::volumeRequested);
        const auto wheel = [&](QWidget *target, int delta, int pixels = 0) {
            const auto point = target->mapTo(&scroll, target->rect().center());
            QWheelEvent event(point, scroll.mapToGlobal(point), {0, pixels}, {0, delta},
                              Qt::NoButton, Qt::NoModifier, Qt::NoScrollPhase, false);
            QApplication::sendEvent(scroll.windowHandle(), &event);
        };
        wheel(seek, -120);
        QVERIFY(seeks.isEmpty());
        QVERIFY(bar->value() > 0);
        wheel(seek, 120);
        QCOMPARE(bar->value(), 0);
        wheel(seek, 0, -17);
        QCOMPARE(bar->value(), 17);
        wheel(seek, 0, 17);
        QCOMPARE(bar->value(), 0);
        QCOMPARE(seek->value(), p.state.positionMs);
        QVERIFY(volumes.isEmpty());
        wheel(volume, -120);
        QCOMPARE(volumes.size(), 1);
        QCOMPARE(bar->value(), 0);
        QTest::keyClick(seek, Qt::Key_Right);
        QCOMPARE(seeks.size(), 1);
        p.transport.setVideoDetached(true);
        wheel(seek, -120);
        QCOMPARE(seeks.size(), 2);
        QCOMPARE(bar->value(), 0);
    }

    void sponsorPromptRestoresControlsWithoutResizing() {
        MusicPlayer p;
        p.state.item.kind = Kind::Video;
        p.state.hasVideo = true;
        p.app.updateState(p.state);
        auto *prompt = p.button("sponsorAction");
        QVERIFY(prompt);
        for (int width : {210, 330, 440, 920}) {
            p.transport.resize(width, 100);
            QCoreApplication::processEvents();
            QList<QToolButton *> visible;
            for (auto *button : p.transport.findChildren<QToolButton *>())
                if (button->isVisible())
                    visible.append(button);
            p.transport.setSponsorAction("Skip sponsor", "Introduction");
            QCoreApplication::processEvents();
            QVERIFY(prompt->isVisible());
            QVERIFY(p.transport.rect().contains(p.bounds(prompt)));
            for (auto *button : p.transport.findChildren<QToolButton *>())
                if (button != prompt && button->isVisible())
                    QVERIFY(!p.bounds(button).intersects(p.bounds(prompt)));
            p.transport.setSponsorAction({});
            QCoreApplication::processEvents();
            QVERIFY(prompt->isHidden());
            for (auto *button : visible)
                QVERIFY2(button->isVisible(), qPrintable(button->accessibleName()));
        }
    }

    void expandedVideoControlsFitAtNarrowWidths() {
        MusicPlayer p;
        p.state.item.kind = Kind::Video;
        p.state.item.isPublic = true;
        p.state.item.id = "video000001";
        p.state.item.instanceId = "fixture";
        p.state.hasVideo = true;
        p.app.updateState(p.state);
        auto *back = p.button("backwardSeek");
        auto *forward = p.button("forwardSeek");
        auto *sound = p.button("audioSettings");
        auto *cc = p.button("playerCaptions");
        auto *previous = p.button("previousTrack");
        auto *next = p.button("nextTrack");
        QVERIFY(back && forward && sound && cc && previous && next);
        p.transport.resize(330, 120);
        p.state.seekable = false;
        p.app.updateState(p.state);
        QVERIFY(previous->isHidden() && next->isHidden());
        QVERIFY(!back->isVisible() && !forward->isVisible());
        p.state.seekable = true;
        p.app.updateState(p.state);
        auto *play = p.button("playerPlay");
        auto *volume = p.transport.findChild<QSlider *>("playerVolume");
        QVERIFY(play && volume);
        QList<QToolButton *> visible;
        for (int width : {210, 275, 300, 330, 390, 445, 460, 490, 540, 569, 570, 602, 620, 640, 655, 730, 920}) {
            p.transport.resize(width, 120);
            QCoreApplication::processEvents();
            QVERIFY(play->isVisible() && back->isHidden() && forward->isHidden());
            QVERIFY(previous->isHidden() && next->isHidden());
            if (width >= 330)
                QVERIFY(sound->isVisible() && volume->isVisible());
            if (width >= 570) {
                QVERIFY(cc->isVisible() && p.button("theaterMode")->isVisible());
                auto *pip = p.button("playerPip");
                QVERIFY(pip && pip->isVisible());
            }
            for (auto *button : std::as_const(visible))
                QVERIFY2(button->isVisible(), qPrintable(button->accessibleName()));
            visible.clear();
            QList<QRect> occupied;
            if (volume->isVisible()) {
                QVERIFY(p.transport.rect().contains(p.bounds(volume)));
                occupied.append(p.bounds(volume));
            }
            for (auto *button : p.transport.findChildren<QToolButton *>()) {
                if (!button->isVisible())
                    continue;
                QVERIFY(button->accessibleName() != "Shuffle" && button->accessibleName() != "Repeat off");
                QVERIFY(button->objectName() != "downloadCurrent" && button->objectName() != "copyTranscript"
                        && button->objectName() != "showTranscript");
                const auto bounds = p.bounds(button);
                QVERIFY2(p.transport.rect().contains(bounds), qPrintable(button->accessibleName()));
                for (const auto &rect : std::as_const(occupied))
                    QVERIFY2(!rect.intersects(bounds), qPrintable(button->accessibleName()));
                occupied.append(bounds);
                visible.append(button);
            }
        }
    }

    void longPressSeeksOnceWithoutChangingSong() {
        MusicPlayer p;
        QSignalSpy seeks(&p.app, &App::seekRequested);
        auto *next = p.button("nextTrack");
        auto *previous = p.button("previousTrack");
        QVERIFY(next && previous);
        QVERIFY(next->isEnabled() && previous->isEnabled());
        QCOMPARE(p.app.currentIndex(), 0);
        QTest::mousePress(next, Qt::LeftButton);
        QTRY_COMPARE(seeks.size(), 1);
        QCOMPARE(seeks.at(0).at(0).toLongLong(), 35000);
        QTest::mouseRelease(next, Qt::LeftButton);
        QCOMPARE(p.app.currentIndex(), 0);
        QTest::mousePress(previous, Qt::LeftButton);
        QTRY_COMPARE(seeks.size(), 2);
        QTest::mouseRelease(previous, Qt::LeftButton);
        QCOMPARE(seeks.at(1).at(0).toLongLong(), 15000);
        QCOMPARE(seeks.size(), 2);
        QCOMPARE(p.app.currentIndex(), 0);
        QTest::mouseClick(next, Qt::LeftButton);
        QCOMPARE(p.app.currentIndex(), 1);
        QCOMPARE(seeks.size(), 2);
    }

    void replacementCancelsHoldAndRelease() {
        MusicPlayer p;
        auto *next = p.button("nextTrack");
        QVERIFY(next && next->isEnabled());
        QSignalSpy seeks(&p.app, &App::seekRequested);
        QTest::mousePress(next, Qt::LeftButton);
        QVERIFY(next->isDown());
        p.state.item.id = "replacement";
        p.app.updateState(p.state);
        QVERIFY(!next->isDown());
        const QPointF center = next->rect().center();
        QMouseEvent move(QEvent::MouseMove, center, next->mapToGlobal(center), Qt::NoButton,
                         Qt::LeftButton, Qt::NoModifier);
        QApplication::sendEvent(next, &move);
        QVERIFY(!next->isDown());
        QTest::mouseRelease(next, Qt::LeftButton);
        QCOMPARE(seeks.size(), 0);
        QCOMPARE(p.app.currentIndex(), 0);
    }

    void holdsRequireFiniteSeekableMusic() {
        MusicPlayer p;
        auto *next = p.button("nextTrack");
        auto *timer = p.transport.findChild<QTimer *>(QString(), Qt::FindDirectChildrenOnly);
        QVERIFY(next && timer);
        QTest::mousePress(next, Qt::LeftButton);
        QVERIFY(timer->isActive());
        p.state.item.live = true;
        p.app.updateState(p.state);
        QVERIFY(!timer->isActive());
        QVERIFY(!next->isDown());
        QTest::mouseRelease(next, Qt::LeftButton);
        QCOMPARE(p.app.currentIndex(), 0);
        QTest::mousePress(next, Qt::LeftButton);
        QVERIFY(!timer->isActive());
        QTest::mouseRelease(next, Qt::LeftButton);
        QCOMPARE(p.app.currentIndex(), 1);
    }

    void contextualStepAndLimits() {
        MusicPlayer p;
        auto *back = p.button("backwardSeek");
        auto *forward = p.button("forwardSeek");
        QVERIFY(back && forward);
        QSignalSpy seeks(&p.app, &App::seekRequested);
        p.state.item.kind = Kind::Episode;
        p.app.updateState(p.state);
        QVERIFY(back->accessibleName().contains("15"));
        QVERIFY(forward->accessibleName().contains("30"));
        QTest::mouseClick(back, Qt::LeftButton);
        QTest::mouseClick(forward, Qt::LeftButton);
        QCOMPARE(seeks.size(), 2);
        QCOMPARE(seeks.at(0).at(0).toLongLong(), 10000);
        QCOMPARE(seeks.at(1).at(0).toLongLong(), 55000);
        p.state.item.kind = Kind::Video;
        p.state.positionMs = 4000;
        p.app.updateState(p.state);
        QTest::mouseClick(back, Qt::LeftButton);
        p.state.positionMs = 0;
        p.app.updateState(p.state);
        p.state.positionMs = 4000;
        p.app.updateState(p.state);
        QTest::mouseClick(forward, Qt::LeftButton);
        QCOMPARE(seeks.at(2).at(0).toLongLong(), 0);
        QCOMPARE(seeks.at(3).at(0).toLongLong(), 14000);
        p.state.positionMs = 55000;
        p.app.updateState(p.state);
        QTest::mouseClick(forward, Qt::LeftButton);
        QCOMPARE(seeks.at(4).at(0).toLongLong(), 60000);
        p.state.seekable = false;
        p.app.updateState(p.state);
        QVERIFY(!back->isEnabled() && !forward->isEnabled());
    }

    void inlineLyricsRespectPrivacyAndSpace() {
        MusicPlayer p;
        QWidget window;
        PlaybackTransport bar(p.app, false, &window);
        window.resize(900, 110);
        bar.resize(860, bar.height());
        QSignalSpy events(&p.app, &App::windowRequested);
        auto &sources = PlaybackSources::forApp(p.app);
        auto *line = bar.findChild<QLabel *>("miniPlayerLyric");
        QVERIFY(line);
        QVERIFY(!p.transport.findChild<QLabel *>("miniPlayerLyric"));
        window.show();
        QVERIFY(QTest::qWaitForWindowExposed(&window));
        const auto send = [&] { emit sources.lyricLineChanged(p.state.item.key(), "  <test>\nline "); };
        send();
        QVERIFY(line->isHidden());
        QVERIFY(events.isEmpty());
        p.store.setSetting("miniPlayerLyrics", true);
        QTRY_COMPARE(events.size(), 1);
        QCOMPARE(events.last().first().toString(), "mini-lyrics-show");
        send();
        QVERIFY(line->isVisible());
        QCOMPARE(line->textFormat(), Qt::PlainText);
        QCOMPARE(line->text(), "<test> line");
        emit sources.lyricLineChanged("different", "unrelated");
        QCOMPARE(line->text(), "<test> line");
        bar.resize(639, bar.height());
        QTRY_VERIFY(line->isHidden());
        QCOMPARE(events.last().first().toString(), "mini-lyrics-hide");
        bar.resize(640, bar.height());
        QTRY_COMPARE(events.last().first().toString(), "mini-lyrics-show");
        QVERIFY(line->text().isEmpty());
        send();
        QVERIFY(line->isVisible());
        p.store.setSetting("incognito", true);
        send();
        QVERIFY(line->isHidden());
        QVERIFY(line->text().isEmpty());
        p.store.setSetting("incognito", false);
        send();
        QVERIFY(line->isVisible());
        p.state.item.extra["sponsorSegmentsRemoved"] = true;
        p.app.updateState(p.state);
        send();
        QVERIFY(line->isHidden());
        QVERIFY(line->text().isEmpty());
        p.state.item.extra.remove("sponsorSegmentsRemoved");
        p.app.updateState(p.state);
        send();
        QVERIFY(line->isVisible());
        p.state.item.id = "next";
        p.app.updateState(p.state);
        QVERIFY(line->isHidden());
        send();
        p.state.casting = true;
        p.app.updateState(p.state);
        QVERIFY(line->isHidden());
        QCOMPARE(events.last().first().toString(), "mini-lyrics-hide");
        p.state.casting = false;
        p.app.updateState(p.state);
        QCOMPARE(events.last().first().toString(), "mini-lyrics-show");
        send();
        window.hide();
        QVERIFY(line->isHidden());
        QCOMPARE(events.last().first().toString(), "mini-lyrics-hide");
        window.show();
        QTRY_COMPARE(events.last().first().toString(), "mini-lyrics-show");
        send();
        QVERIFY(line->isVisible());
        auto font = bar.font();
        font.setPixelSize(52);
        bar.setFont(font);
        QTRY_VERIFY(line->isHidden());
        QCOMPARE(events.last().first().toString(), "mini-lyrics-hide");
    }

    void cancelScrub_data() {
        QTest::addColumn<QString>("reason");
        QTest::addColumn<bool>("video");
        for (const auto *reason : {"escape", "replacement", "reopen", "stop", "cast", "unseekable",
                                   "deactivate", "ungrab", "hide"}) {
            QTest::newRow(reason) << QString(reason) << false;
            QTest::addRow("video-%s", reason) << QString(reason) << true;
        }
    }

    void cancelScrub() {
        QFETCH(QString, reason);
        QFETCH(bool, video);
        MusicPlayer p;
        if (video) {
            p.state.item.kind = Kind::Video;
            p.state.hasVideo = true;
            p.app.updateState(p.state);
        }
        auto *slider = p.transport.findChild<QSlider *>("playerSeek");
        auto *elapsed = p.transport.findChild<QLabel *>("elapsedTime");
        QVERIFY(slider && elapsed);
        QVERIFY(QTest::qWaitForWindowExposed(&p.transport));
        QSignalSpy seeks(&p.app, &App::seekRequested);
        const auto target = QStyle::visualPos(slider->layoutDirection(), slider->rect(),
                                              QPoint(slider->width() * 3 / 4, slider->height() / 2));
        QTest::mousePress(slider, Qt::LeftButton, {}, target);
        QVERIFY(slider->isSliderDown());
        QVERIFY(slider->value() > 40000);
        p.state.positionMs = 12000;
        p.app.updateState(p.state);
        QVERIFY(slider->isSliderDown());
        if (reason == "escape") {
            QKeyEvent escape(QEvent::KeyPress, Qt::Key_Escape, Qt::NoModifier);
            QApplication::sendEvent(slider, &escape);
            QVERIFY(escape.isAccepted());
        } else if (reason == "replacement") {
            p.state.item.id = "second";
            p.app.updateState(p.state);
        } else if (reason == "reopen") {
            Source source;
            source.item = p.state.item;
            emit p.app.playRequested(source, p.state.positionMs);
        } else if (reason == "stop") {
            emit p.app.stopRequested();
        } else if (reason == "unseekable") {
            p.state.seekable = false;
            p.app.updateState(p.state);
            p.state.seekable = true;
            p.app.updateState(p.state);
        } else if (reason == "cast") {
            p.state.casting = true;
            p.app.updateState(p.state);
        } else if (reason == "deactivate" || reason == "ungrab") {
            QEvent event(reason == "deactivate" ? QEvent::WindowDeactivate : QEvent::UngrabMouse);
            QApplication::sendEvent(slider, &event);
        } else {
            p.transport.hide();
            p.transport.show();
        }
        const bool cancelled = !slider->isSliderDown();
        QTest::mouseRelease(slider, Qt::LeftButton, {}, target);
        QCOMPARE(seeks.size(), 0);
        QVERIFY(cancelled);
        QCOMPARE(slider->value(), p.state.positionMs);
        QCOMPARE(elapsed->text(), "0:12");
        QTest::mouseClick(slider, Qt::LeftButton, {}, target);
        QCOMPARE(seeks.size(), 1);
        QCOMPARE(seeks.first().first().toLongLong(), slider->value());
    }

    void previewTracksDragAcrossClockUpdates() {
        MusicPlayer p;
        auto *slider = p.transport.findChild<QSlider *>("playerSeek");
        auto *elapsed = p.transport.findChild<QLabel *>("elapsedTime");
        QVERIFY(slider && elapsed);
        QSignalSpy seeks(&p.app, &App::seekRequested);
        p.transport.setSeekPreview(35000);
        QCOMPARE(slider->value(), 35000);
        QCOMPARE(elapsed->text(), "0:35");
        p.state.positionMs += 1000;
        p.app.updateState(p.state);
        QCOMPARE(slider->value(), 35000);
        p.transport.setSeekPreview(-1);
        QCOMPARE(slider->value(), 26000);
        QCOMPARE(elapsed->text(), "0:26");
        QCOMPARE(seeks.size(), 0);
        p.transport.setSeekPreview(50000);
        slider->setSliderDown(true);
        p.transport.setSeekPreview(-1);
        slider->setSliderDown(false);
        p.app.updateState(p.state);
        QCOMPARE(slider->value(), 26000);
    }

    void compactWatchControlsKeepRoomForBothCorners() {
        MusicPlayer p;
        const int musicHeight = p.transport.sizeHint().height();
        p.state.item.kind = Kind::Video;
        p.state.status = PlaybackStatus::Loading;
        p.app.updateState(p.state);
        const int watchHeight = p.transport.sizeHint().height();
        QVERIFY(watchHeight <= 68);
        QVERIFY(musicHeight > watchHeight);
        auto *timeline = p.transport.findChild<QHBoxLayout *>("watchTimeline");
        auto *strip = p.transport.findChild<QWidget *>("videoTimeline");
        auto *seek = p.transport.findChild<QSlider *>("playerSeek");
        auto *elapsed = p.transport.findChild<QLabel *>("elapsedTime");
        auto *play = p.button("playerPlay");
        auto *back = p.button("backwardSeek");
        auto *forward = p.button("forwardSeek");
        auto *options = p.button("playbackOptions");
        QVERIFY(timeline && strip && seek && elapsed && play && back && forward && options);
        QCOMPARE(timeline->parentWidget(), strip);
        QCOMPARE(seek->parentWidget(), strip);
        QVERIFY(play->isHidden() && back->isHidden() && forward->isHidden());
        QWidget left, right;
        left.setFixedSize(24, 24);
        right.setFixedSize(24, 24);
        timeline->insertWidget(0, &left);
        timeline->addWidget(&right);
        left.show();
        right.show();
        p.state.status = PlaybackStatus::Playing;
        p.state.hasVideo = true;
        p.app.updateState(p.state);
        for (int width : {210, 330, 440, 690, 920}) {
            p.transport.resize(width, watchHeight);
            QCoreApplication::processEvents();
            QCOMPARE(p.transport.sizeHint().height(), watchHeight);
            QCOMPARE(strip->geometry().topLeft(), QPoint(0, 0));
            QCOMPARE(strip->width(), width);
            QCOMPARE(strip->palette().window().color(), QColor(Qt::black));
            QCOMPARE(elapsed->palette().windowText().color(), QColor(Qt::white));
            QCOMPARE(seek->palette().highlight().color(), QColor(Qt::white));
            QVERIFY(p.bounds(strip).contains(p.bounds(&left)));
            QVERIFY(p.bounds(strip).contains(p.bounds(&right)));
            QCOMPARE(p.bounds(seek).left(), p.bounds(&left).right() + 1 + timeline->spacing());
            QCOMPARE(p.bounds(seek).right(), p.bounds(&right).left() - 1 - timeline->spacing());
            QCOMPARE(seek->height(), 24);
            QVERIFY(seek->width() >= 48);
            QVERIFY(p.bounds(seek).bottom() < p.bounds(options).top());
            QVERIFY(options->width() >= 32 && options->width() < 38);
            QVERIFY(play->isVisible() && back->isHidden() && forward->isHidden());
            QCOMPARE(play->size(), options->size());
        }
        emit p.app.windowRequested("theater-on");
        const int theaterHeight = p.transport.sizeHint().height();
        QVERIFY(theaterHeight > watchHeight);
        QVERIFY(play->isVisible() && back->isHidden() && forward->isHidden());
        QCOMPARE(seek->height(), 24);
        emit p.app.windowRequested("theater-off");
        QCOMPARE(p.transport.sizeHint().height(), watchHeight);
        p.transport.setVideoDetached(true);
        QCOMPARE(p.transport.sizeHint().height(), theaterHeight);
        QVERIFY(play->isVisible() && back->isHidden() && forward->isHidden());
        QCOMPARE(seek->height(), 24);
        p.transport.setVideoDetached(false);
        QCOMPARE(p.transport.sizeHint().height(), watchHeight);
        p.state.item.kind = Kind::Song;
        p.state.hasVideo = false;
        p.app.updateState(p.state);
        QCoreApplication::processEvents();
        QCOMPARE(p.transport.sizeHint().height(), musicHeight);
        QVERIFY(play->isVisible() && back->isVisible() && forward->isVisible());
        QCOMPARE(play->width(), 54);
        auto *total = p.transport.findChild<QLabel *>("duration");
        auto *remaining = p.transport.findChild<QLabel *>("remainingTime");
        auto *chapter = p.transport.findChild<QLabel *>("playerChapter");
        QVERIFY(total && remaining && chapter);
        QVERIFY(remaining->isHidden() && chapter->isHidden());
        QVERIFY(p.bounds(elapsed).right() < p.bounds(seek).left());
        QVERIFY(p.bounds(total).left() > p.bounds(seek).right());
    }
};

QTEST_MAIN(GestureTest)
#include "gesture_test.moc"
