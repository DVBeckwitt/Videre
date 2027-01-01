#pragma once

#include "video_settings.h"
#include "video_surface.h"
#include <QApplication>
#include <QGraphicsEffect>
#include <QMenu>
#include <QPointer>

namespace videre {

class VideoMenuEffect final : public QGraphicsEffect {
public:
    VideoMenuEffect(VideoSurface *video, QWidget *controls, QWidget *anchor, VideoSettings *panel, QMenu *owner)
        : video_(video), controls_(controls), anchor_(anchor), panel_(panel), owner_(owner) {
        connect(video, &VideoSurface::modeChanged, panel, &QWidget::hide);
        connect(owner, &QObject::destroyed, panel, &QWidget::hide);
        video->setProperty("videoSettingsOpen", true);
        place();
        qApp->installEventFilter(this);
    }

private:
    void draw(QPainter *) override {
        if (video_ && panel_->isVisible())
            video_->setSettingsOverlay(sourcePixmap(Qt::LogicalCoordinates, nullptr, NoPad), panel_->pos());
    }

    void place() {
        const auto *host = panel_->parentWidget();
        const int inset = host->height() < 300 ? 6 : 12;
        const int bottom = host->height() - controls_->height() - 2;
        const auto room = QSize(host->width() - 2 * inset, bottom - inset).expandedTo({1, 1});
        const auto size = panel_->sizeHint().boundedTo(room);
        const int left = panel_->isRightToLeft() ? inset : host->width() - inset - size.width();
        panel_->setGeometry(left, bottom - size.height(), size.width(), size.height());
        panel_->update();
    }

    bool eventFilter(QObject *object, QEvent *event) override {
        switch (event->type()) {
        case QEvent::Resize:
            if (object == panel_->parentWidget() || object == controls_)
                place();
            break;
        case QEvent::LayoutRequest:
            if (object == panel_)
                place();
            break;
        case QEvent::MouseButtonPress:
        case QEvent::TouchBegin: {
            auto *widget = qobject_cast<QWidget *>(object);
            if (!widget || widget == panel_ || panel_->isAncestorOf(widget) || widget == anchor_)
                break;
            const bool onVideo = widget == panel_->parentWidget();
            panel_->hide();
            return onVideo;
        }
        case QEvent::WindowDeactivate:
            if (object == panel_->window())
                panel_->hide();
            break;
        case QEvent::Close:
            if (object == owner_)
                panel_->hide();
            break;
        case QEvent::Hide:
            if (object == panel_) {
                qApp->removeEventFilter(this);
                if (video_) {
                    video_->setSettingsOverlay({}, {});
                    video_->setProperty("videoSettingsOpen", false);
                    video_->showControls();
                }
                if (owner_)
                    owner_->deleteLater();
                panel_->deleteLater();
            }
            break;
        default:
            break;
        }
        return false;
    }

    QPointer<VideoSurface> video_;
    QWidget *controls_;
    QWidget *anchor_;
    VideoSettings *panel_;
    QPointer<QMenu> owner_;
};

}
