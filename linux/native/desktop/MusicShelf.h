#pragma once

#include "TouchScroll.h"

#include <QBoxLayout>
#include <QLabel>
#include <QListView>
#include <QScrollArea>
#include <QScrollBar>
#include <QToolButton>
#include <QWheelEvent>

namespace videre {

class MusicShelf final : public QScrollArea {
public:
    MusicShelf(QListView *again, QListView *forgotten, QListView *provider, QWidget *tools,
               QWidget *empty, QWidget *parent)
        : QScrollArea(parent), provider_(provider), tools_(tools), empty_(empty) {
        setObjectName("musicShelves");
        setFrameShape(QFrame::NoFrame);
        setWidgetResizable(true);
        setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        setBackgroundRole(QPalette::Window);
        enableTouchScroll(this);
        auto *content = new QWidget;
        content->setBackgroundRole(QPalette::Window);
        setWidget(content);
        auto *rows = new QVBoxLayout(content);
        rows->setContentsMargins(0, 0, 0, 0);
        rows->setSpacing(18);
        rows->addWidget(row(again, tr("Listen again")));
        rows->addWidget(row(forgotten, tr("Forgotten favorites")));
        providerRow_ = row(provider, tr("Trending music"));
        rows->addWidget(providerRow_);
        rows->addStretch();
        auto *host = static_cast<QBoxLayout *>(parent->layout());
        host->insertWidget(host->indexOf(tools), this, 1);
        hide();
    }

    void present(bool enabled) {
        if (enabled == !isHidden())
            return;
        auto *host = static_cast<QBoxLayout *>(parentWidget()->layout());
        const bool showTools = !tools_->isHidden();
        if (enabled) {
            auto *rows = static_cast<QBoxLayout *>(widget()->layout());
            rows->insertWidget(rows->indexOf(providerRow_), tools_);
            providerRow_->layout()->addWidget(provider_);
            rows->insertWidget(rows->count() - 1, empty_);
            verticalScrollBar()->setValue(0);
        } else {
            const int at = host->indexOf(this);
            host->insertWidget(at + 1, tools_);
            host->insertWidget(at + 2, provider_, 1);
            host->insertWidget(at + 3, empty_, 1);
        }
        setVisible(enabled);
        const bool empty = !provider_->model()->rowCount();
        tools_->setVisible(showTools);
        provider_->setVisible(!empty);
        empty_->setVisible(empty);
    }

private:
    QWidget *row(QListView *view, const QString &title) {
        auto *section = new QWidget(widget());
        auto *layout = new QVBoxLayout(section);
        layout->setContentsMargins(0, 0, 0, 0);
        layout->setSpacing(0);
        auto *heading = new QHBoxLayout;
        heading->setContentsMargins(12, 0, 12, 0);
        heading->setSpacing(10);
        auto *label = new QLabel(title);
        label->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
        auto font = label->font();
        font.setPixelSize(fontMetrics().height() + 6);
        font.setWeight(QFont::Bold);
        label->setFont(font);
        heading->addWidget(label, 1);
        auto *scroll = view->horizontalScrollBar();
        for (bool next : {false, true}) {
            auto *button = new QToolButton;
            button->setObjectName(view->objectName() + (next ? "Next" : "Previous"));
            button->setAccessibleName(next ? tr("Next in %1").arg(title) : tr("Previous in %1").arg(title));
            button->setToolTip(button->accessibleName());
            button->setCursor(Qt::PointingHandCursor);
            button->setFixedSize(34, 34);
            button->setStyleSheet("QToolButton {border: 1px solid palette(mid); border-radius: 17px; padding: 0;}"
                                  "QToolButton:hover, QToolButton:focus {border-color: palette(highlight);}");
            auto sync = [scroll, button, next] {
                button->setVisible(scroll->maximum() > 0);
                button->setEnabled(next ? scroll->value() < scroll->maximum() : scroll->value() > 0);
                button->setArrowType(next != button->isRightToLeft() ? Qt::RightArrow : Qt::LeftArrow);
            };
            connect(scroll, &QScrollBar::valueChanged, button, sync);
            connect(scroll, &QScrollBar::rangeChanged, button, sync);
            connect(button, &QToolButton::clicked, view, [view, scroll, next] {
                const int width = qMax(1, view->gridSize().width());
                const int step = qMax(1, view->viewport()->width() / width) * width;
                scroll->setValue(scroll->value() + (next ? step : -step));
            });
            heading->addWidget(button);
            sync();
        }
        layout->addLayout(heading);
        if (view != provider_) {
            view->setAccessibleName(title);
            layout->addWidget(view);
        }
        view->viewport()->installEventFilter(this);
        auto showRow = [section, view] { section->setVisible(view->model()->rowCount() > 0); };
        connect(view->model(), &QAbstractItemModel::modelReset, section, showRow);
        connect(view->model(), &QAbstractItemModel::rowsInserted, section, showRow);
        showRow();
        return section;
    }

    bool eventFilter(QObject *object, QEvent *event) override {
        if (!isHidden() && event->type() == QEvent::Wheel && object != viewport()) {
            const auto *wheel = static_cast<QWheelEvent *>(event);
            if (wheel->angleDelta().y() && !wheel->angleDelta().x() &&
                !wheel->modifiers().testFlag(Qt::ShiftModifier)) {
                wheelEvent(static_cast<QWheelEvent *>(event));
                return event->isAccepted();
            }
        }
        return QScrollArea::eventFilter(object, event);
    }

    QListView *provider_;
    QWidget *tools_;
    QWidget *empty_;
    QWidget *providerRow_;
};

}
