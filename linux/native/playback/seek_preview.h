#pragma once

#include "core/app.h"
#include "network/storyboard.h"
#include "seek_frames.h"
#include "transport_button.h"

#include <QEvent>
#include <QFutureWatcher>
#include <QLayout>
#include <QList>
#include <QPainter>
#include <QPainterPath>
#include <QPointer>
#include <QScreen>
#include <QSet>
#include <QSlider>
#include <QThreadPool>
#include <array>

namespace videre {

class SeekPreview final : public QWidget {
public:
    SeekPreview(QSlider &slider, App &app, const Source &source, qint64 clipStart)
        : QWidget(&slider, Qt::ToolTip | Qt::FramelessWindowHint | Qt::WindowDoesNotAcceptFocus |
                               Qt::WindowTransparentForInput),
          slider(slider), app(&app), start(clipStart),
          file(source.url.isLocalFile() ? source.url : QUrl{}), lease(source.lease),
          board(Storyboard::fromJson(source.extra.value("storyboard").toObject()))
    {
        setObjectName("seekPreview");
        setAttribute(Qt::WA_ShowWithoutActivating);
        setAttribute(Qt::WA_TranslucentBackground);
        setAttribute(Qt::WA_TransparentForMouseEvents);
        setFocusPolicy(Qt::NoFocus);
        auto label = font();
        label.setWeight(QFont::DemiBold);
        setFont(label);
        hide();
        connect(&app.store(), &Store::profileAboutToChange, this, &SeekPreview::retire);
        connect(&app, &App::stopRequested, this, &SeekPreview::retire);
        connect(&app.store(), &Store::settingChanged, this, [this](const QString &key) {
            if (key == "showThumbnails" || key == "incognito") retire();
        });
        if (!file.isEmpty()) {
            connect(&worker, &QFutureWatcher<SeekFrames>::finished, this, &SeekPreview::decoded);
        } else {
            item.id = source.item.id;
            item.instanceId = source.instanceId;
            item.isPublic = true;
            connect(&app, &App::imageReady, this, &SeekPreview::received);
            connect(&app, &App::accountSessionChanged, this, &SeekPreview::retire);
            connect(&app.store(), &Store::instancesChanged, this, &SeekPreview::retire);
        }
    }

    ~SeekPreview() override { cancel(); }

    void cancel()
    {
        for (const auto &widget : ancestors)
            if (widget) widget->removeEventFilter(this);
        ancestors.clear();
        surface.clear();
        host.clear();
        hide();
        position = -1;
        clearFrames();
    }

    void present(qint64 time, qint64 length, int anchor)
    {
        if (time < 0 || length <= 0 || retired || !slider.isVisible() || !valid()) {
            cancel();
            return;
        }
        if (!surface || host != slider.window()) {
            cancel();
            host = slider.window();
            surface = videoSurface();
            if (!surface) return;
            for (auto *widget = surface.data(); widget; widget = widget->parentWidget()) {
                ancestors.append(widget);
                widget->installEventFilter(this);
                if (widget == host) break;
            }
        }
        const auto next = qMin(time, length);
        const bool clockChanged = position < 0 || position / 1000 != next / 1000;
        if (clockChanged)
            timestamp = playbackTime(next);
        duration = length;
        position = next;
        fraction = qreal(anchor) / qMax(1, slider.width());
        if (!place()) return cancel();
        if (isHidden()) show();
        const auto previousIndex = index;
        refreshFrames();
        if (clockChanged || index != previousIndex || !file.isEmpty())
            update();
    }

protected:
    bool eventFilter(QObject *, QEvent *event) override
    {
        if (event->type() == QEvent::Hide || event->type() == QEvent::ParentChange) {
            cancel();
        } else if (event->type() == QEvent::Move || event->type() == QEvent::Resize) {
            const bool hadRoom = frameHeight > 0;
            if (!place()) cancel();
            else if (hadRoom != (frameHeight > 0)) refreshFrames();
        }
        return false;
    }

    void paintEvent(QPaintEvent *) override
    {
        QPainter painter(this);
        painter.setCompositionMode(QPainter::CompositionMode_Source);
        painter.fillRect(rect(), Qt::transparent);
        painter.setCompositionMode(QPainter::CompositionMode_SourceOver);
        painter.setRenderHint(QPainter::Antialiasing);
        painter.setRenderHint(QPainter::SmoothPixmapTransform);
        const bool pictures = frameHeight > 0 && !frames[1].isNull();
        const int center = frameHeight * 16 / 9;
        const int side = (width() - center) / 2 - padding - gap;
        const int sideHeight = side * 9 / 16;
        const int top = padding + (frameHeight - sideHeight) / 2;
        const int empty = (width() - qMax(center + 2 * padding, labelWidth)) / 2;
        QRect panel((width() - labelWidth) / 2, height() - labelHeight, labelWidth, labelHeight);
        if (pictures)
            panel = rect().adjusted(frames[0].isNull() ? empty : 0, 0, frames[2].isNull() ? -empty : 0, 0);
        painter.setPen(QColor(197, 168, 255, 92));
        painter.setBrush(QColor(31, 28, 39, 248));
        painter.drawRoundedRect(panel.adjusted(1, 1, -1, -1), 14, 14);
        const auto draw = [&](const QImage &image, const QRect &area, bool active) {
            if (image.isNull()) return;
            QRect target(QPoint(), image.size().scaled(area.size(), Qt::KeepAspectRatio));
            target.moveCenter(area.center());
            QPainterPath path;
            path.addRoundedRect(target, 8, 8);
            painter.save();
            painter.setClipPath(path);
            painter.drawImage(target, image);
            if (!active) painter.fillPath(path, QColor(21, 19, 27, 45));
            painter.restore();
            if (active) painter.strokePath(path, QPen(QColor(197, 168, 255), 1.5));
        };
        if (pictures) {
            draw(frames[0], {padding, top, side, sideHeight}, false);
            draw(frames[1], {(width() - center) / 2, padding, center, frameHeight}, true);
            draw(frames[2], {width() - padding - side, top, side, sideHeight}, false);
        }
        painter.setPen(QColor(241, 237, 248));
        painter.drawText(QRect(0, height() - labelHeight, width(), labelHeight), Qt::AlignCenter, timestamp);
    }

private:
    static constexpr int padding = 8;
    static constexpr int gap = 6;

    void clearFrames()
    {
        if (busy) worker.cancel();
        if (app) {
            const auto ids = pending.keys();
            pending.clear();
            for (auto id : ids) app->cancel(id);
        }
        pages.clear();
        frames = {};
        index = -1;
    }

    void refreshFrames()
    {
        if (!frameHeight) return clearFrames();
        if (!file.isEmpty()) {
            frames = {};
            if (busy) worker.cancel();
            else decode();
        } else {
            const auto next = board.indexAt(position, duration);
            if (next != index) {
                index = next;
                selectSheets();
            }
        }
    }

    QWidget *videoSurface() const
    {
        for (auto *parent = slider.parentWidget(); parent; parent = parent->parentWidget()) {
            if (parent->objectName() == "playerPage") {
                auto *video = parent->findChild<QWidget *>("videoSurface");
                const auto *restore = video ? video->findChild<QWidget *>("restoreVideo") : nullptr;
                return restore && restore->isVisible() ? nullptr : video;
            }
            if (parent->isWindow()) break;
        }
        if (host->objectName() == "detachedVideo" && host->layout()) {
            const auto *first = host->layout()->itemAt(0);
            return first ? first->widget() : nullptr;
        }
        return host;
    }

    bool place()
    {
        if (!surface || !host || !surface->isVisible() || surface->window() != host) return false;
        const auto anchor = slider.mapToGlobal(QPoint(qRound(fraction * slider.width()), 0));
        auto available = surface->rect();
        for (const auto &widget : ancestors) {
            if (!widget) return false;
            available &= widget->rect();
            if (widget != host) available.translate(widget->pos());
        }
        available.translate(host->mapToGlobal(QPoint()));
        if (auto *screen = slider.screen()) available &= screen->availableGeometry();
        available.setBottom(qMin(available.bottom(), anchor.y() - 1));
        available.adjust(gap, gap, -gap, -gap);
        labelWidth = fontMetrics().horizontalAdvance(timestamp) + 24;
        labelHeight = fontMetrics().height() + 10;
        if (available.width() < labelWidth || available.height() < labelHeight) return false;
        constexpr int maxFrameHeight = 108;
        constexpr int minFrameHeight = 28;
        const int row = std::min({maxFrameHeight, available.height() - labelHeight - padding,
                                  (available.width() - 2 * (padding + gap)) / 4});
        const int stripWidth = 4 * row + 2 * (padding + gap);
        frameHeight = row >= minFrameHeight && stripWidth >= labelWidth ? row : 0;
        const int width = frameHeight ? stripWidth : labelWidth;
        const int height = frameHeight ? frameHeight + padding + labelHeight : labelHeight;
        const int left = std::clamp(anchor.x() - width / 2, available.left(), available.right() - width + 1);
        setGeometry(left, available.bottom() - height + 1, width, height);
        return true;
    }

    void retire()
    {
        retired = true;
        cancel();
    }

    bool valid() const
    {
        if (!app || retired) return false;
        if (!file.isEmpty()) return true;
        const auto &source = app->source();
        return source.lease && source.lease == lease.lock() && source.item.id == item.id &&
               source.instanceId == item.instanceId;
    }

    void decode()
    {
        static QThreadPool pool;
        pool.setMaxThreadCount(1);
        busy = true;
        decodingAt = position;
        auto work = std::make_shared<QPromise<SeekFrames>>();
        work->start();
        worker.setFuture(work->future());
        pool.start([work, file = file, time = position + start, length = duration + start] {
            if (!work->isCanceled()) work->addResult(seekFrames(file, time, length, *work));
            work->finish();
        });
    }

    void decoded()
    {
        busy = false;
        if (position < 0 || !frameHeight || !valid()) return;
        if (worker.isCanceled() || position != decodingAt) {
            decode();
            return;
        }
        frames = {};
        for (const auto &frame : worker.result()) {
            const auto time = frame.positionMs - start;
            if (time >= 0 && time <= duration)
                frames[time < position ? 0 : time > position ? 2 : 1] = frame.image;
        }
        update();
    }

    void selectSheets()
    {
        frames = {};
        QSet<int> needed;
        if (index >= 0) {
            for (int tile : {index, index - 1, index + 1}) {
                const int page = board.sheet(tile);
                if (page >= 0) needed.insert(page);
            }
        }
        pages.removeIf([&](auto it) { return !needed.contains(it.key()); });
        for (auto id : pending.keys()) {
            if (!needed.contains(pending.value(id))) {
                pending.remove(id);
                app->cancel(id);
            }
        }
        if (index >= 0) loadFrames();
    }

    void loadFrames()
    {
        for (int slot : {1, 0, 2}) {
            const int tile = index + (slot - 1);
            const int page = board.sheet(tile);
            if (page < 0) continue;
            if (const auto it = pages.constFind(page); it != pages.cend()) {
                const auto crop = board.tile(tile);
                if (it->rect().contains(crop)) frames[slot] = it->copy(crop);
            } else if (!pending.values().contains(page)) {
                item.thumbnail = Storyboard::sheetRequest(page);
                pending.insert(app->image(item, board.sheetSize()), page);
            }
            if (slot == 1 && frames[slot].isNull()) break;
        }
        update();
    }

    void received(quint64 id, const QImage &image)
    {
        if (!pending.contains(id)) return;
        if (!valid()) return retire();
        const auto page = pending.take(id);
        pages.insert(page, image);
        loadFrames();
    }

    QSlider &slider;
    QPointer<App> app;
    QPointer<QWidget> host;
    QPointer<QWidget> surface;
    QList<QPointer<QWidget>> ancestors;
    qreal fraction = 0;
    int frameHeight = 0;
    int labelWidth = 0;
    int labelHeight = 0;
    QString timestamp;
    qint64 start;
    QUrl file;
    std::weak_ptr<void> lease;
    Storyboard board;
    MediaItem item;
    std::array<QImage, 3> frames;
    qint64 position = -1;
    qint64 duration = 0;
    qint64 decodingAt = -1;
    bool busy = false;
    bool retired = false;
    int index = -1;
    QFutureWatcher<SeekFrames> worker;
    QHash<int, QImage> pages;
    QHash<quint64, int> pending;
};

}
