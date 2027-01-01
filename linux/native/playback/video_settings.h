#pragma once

#include "settings_icons.h"
#include "transport_button.h"

#include <QAbstractButton>
#include <QAction>
#include <QCoreApplication>
#include <QKeyEvent>
#include <QMenu>
#include <QPointer>
#include <QStyle>
#include <QWheelEvent>
#include <QTextDocument>
#include <utility>

namespace videre {

class VideoSettings final : public QWidget {
public:
    VideoSettings(QMenu *menu, QWidget *parent) : QWidget(parent), root_(menu), viewport_(new QWidget(this)) {
        setAttribute(Qt::WA_NoMousePropagation);
        setFocusPolicy(Qt::StrongFocus);
        setAccessibleName(menu->title().isEmpty() ? tr("Video settings") : menu->title());
        close_->setObjectName("videoSettingsClose");
        close_->setOverlay(true);
        close_->installEventFilter(this);
        connect(close_, &QToolButton::clicked, this, &QWidget::hide);
        connect(menu, &QObject::destroyed, this, &QWidget::hide);
        hide();
    }

    QSize sizeHint() const override {
        int count = int(rows_.size()) - (path_.size() > 1 ? 1 : 0);
        if (path_.isEmpty() && root_) {
            for (auto *action : root_->actions())
                count += action->isVisible() && !action->isSeparator();
        }
        return {358, headerHeight() + qMax(1, count) * preferredRowHeight() + 2 * padding};
    }

private:
    class Row final : public QAbstractButton {
    public:
        Row(QAction *action, bool root, QWidget *parent) : QAbstractButton(parent), action_(action), root_(root) {
            setFocusPolicy(Qt::StrongFocus);
            setCursor(Qt::PointingHandCursor);
            setAttribute(Qt::WA_Hover);
            connect(action, &QAction::changed, this, &Row::sync);
            connect(action, &QObject::destroyed, this, [this] { setEnabled(false); });
            sync();
        }

        QAction *action() const { return action_; }

        void sync() {
            setText(action_->iconText());
            setAccessibleName(text());
            value_ = action_->property("value").toString();
            setAccessibleDescription(value_);
            setToolTip(Qt::convertFromPlainText(value_.isEmpty() ? text() : text() + "  " + value_));
            setEnabled(action_->isEnabled());
            setCheckable(action_->isCheckable());
            setChecked(action_->isChecked());
            update();
        }

    private:
        void paintEvent(QPaintEvent *) override {
            if (!action_)
                return;
            QPainter p(this);
            p.setRenderHint(QPainter::Antialiasing);
            p.setPen(Qt::NoPen);
            const bool back = property("back").toBool();
            if (!isEnabled())
                p.setOpacity(0.52);
            else if (isDown() || underMouse() || hasFocus()) {
                p.setBrush(QColor(255, 255, 255, isDown() ? 54 : underMouse() ? 34 : 20));
                if (hasFocus() && !underMouse())
                    p.setPen(QColor(255, 255, 255, 110));
                p.drawRoundedRect(rect().adjusted(4, 1, -4, -1), 8, 8);
            }
            const bool rtl = isRightToLeft();
            const auto visual = [this](int x, int w, int h) {
                return QStyle::visualRect(layoutDirection(), rect(), {x, (height() - h) / 2, w, h});
            };
            const int edge = width() < 260 ? 10 : 16;
            const int iconSize = qMin(22, height() - 6);
            int left = edge;
            int right = width() - edge;
            const QColor white(255, 255, 255);
            const QColor muted(255, 255, 255, 190);
            const bool submenu = !back && action_->menu();
            if (back || root_) {
                const auto property = action_->property("settingsIcon");
                const auto icon = back ? (rtl ? SettingsIcon::Right : SettingsIcon::Back)
                    : property.isValid() ? static_cast<SettingsIcon>(property.toInt()) : SettingsIcon::More;
                drawSettingsIcon(p, visual(edge, iconSize, iconSize), icon, white);
                left += iconSize + (width() < 300 ? 10 : 24);
            } else if (isCheckable()) {
                if (isChecked()) {
                    const auto box = visual(edge, iconSize, iconSize);
                    p.setPen(QPen(white, 2, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
                    p.drawPolyline(QPolygon{box.center() + QPoint(-7, 0), box.center() + QPoint(-2, 5),
                                            box.center() + QPoint(8, -5)});
                }
                left += iconSize + 10;
            }
            if (submenu) {
                drawSettingsIcon(p, visual(right - 18, 18, 18), rtl ? SettingsIcon::Back : SettingsIcon::Right, muted);
                right -= 22;
            } else if (root_ && isCheckable()) {
                const int h = qMin(24, height() - 4);
                const int w = h + 16;
                p.setPen(Qt::NoPen);
                p.setBrush(isChecked() ? QColor(255, 255, 255, 76) : QColor(0, 0, 0, 145));
                p.drawRoundedRect(visual(right - w, w, h), h / 2., h / 2.);
                p.setBrush(isChecked() ? white : muted);
                p.drawEllipse(visual(right - (isChecked() ? h : w) + 2, h - 4, h - 4));
                right -= w + 8;
            }
            const auto metrics = fontMetrics();
            if (!value_.isEmpty() && !back && right - left > 84) {
                const int available = right - left - 10;
                const int room = qMax(available / 2, available - metrics.horizontalAdvance(text()));
                const int w = qMin(room, qCeil(QFontMetricsF(font()).horizontalAdvance(value_)));
                p.setPen(muted);
                p.drawText(visual(right - w, w, height()), Qt::AlignTrailing | Qt::AlignVCenter,
                           metrics.elidedText(value_, Qt::ElideRight, w));
                right -= w + 10;
            }
            p.setPen(white);
            const int w = qMax(0, right - left);
            p.drawText(visual(left, w, height()), Qt::AlignLeading | Qt::AlignVCenter,
                       metrics.elidedText(text(), Qt::ElideRight, w));
        }

        QPointer<QAction> action_;
        bool root_;
        QString value_;
    };

    int preferredRowHeight() const { return qMax(48, fontMetrics().height() + 16); }
    int headerHeight() const { return qMax(closeSize, fontMetrics().height() + 8); }

    void showEvent(QShowEvent *event) override {
        QWidget::showEvent(event);
        path_.clear();
        if (root_)
            open(root_);
    }

    void paintEvent(QPaintEvent *) override {
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        p.setPen(Qt::NoPen);
        p.setBrush(QColor(0, 0, 0, 176));
        p.drawRoundedRect(rect(), 12, 12);
        if (path_.size() == 1) {
            const auto title = headerRect_.adjusted(padding, 0, -padding, 0);
            p.setPen(Qt::white);
            p.drawText(title, Qt::AlignLeading | Qt::AlignVCenter,
                       fontMetrics().elidedText(accessibleName(), Qt::ElideRight, title.width()));
        }
        p.fillRect(12, viewport_->y() - 1, width() - 24, 1, QColor(255, 255, 255, 50));
    }

    void resizeEvent(QResizeEvent *event) override {
        QWidget::resizeEvent(event);
        arrange();
    }

    void arrange() {
        const bool submenu = path_.size() > 1;
        const int available = qMax(0, height() - 2 * padding);
        const int header = qMin(headerHeight(), available / 2);
        const int side = qMin(closeSize, header);
        const int edge = qMax(0, width() - side - padding);
        close_->setFixedSize(side, side);
        close_->move(isRightToLeft() ? padding : edge, padding + (header - side) / 2);
        headerRect_ = QStyle::visualRect(layoutDirection(), rect(), {0, padding, edge, header});
        if (submenu)
            rows_.first()->setGeometry(headerRect_);
        viewport_->setGeometry(0, padding + header, width(), available - header);
        const int count = qMax(1, int(rows_.size()) - (submenu ? 1 : 0));
        const int minimum = qMin(headerHeight(), viewport_->height());
        rowHeight_ = qBound(minimum, viewport_->height() / count, preferredRowHeight());
        scrollTo(offset_);
        revealFocus();
        update();
    }

    void scrollTo(int offset) {
        const int first = path_.size() > 1 ? 1 : 0;
        const int content = rowHeight_ * (int(rows_.size()) - first);
        offset_ = qBound(0, offset, qMax(0, content - viewport_->height()));
        for (int i = first; i < rows_.size(); ++i)
            rows_[i]->setGeometry(0, (i - first) * rowHeight_ - offset_, width(), rowHeight_);
    }

    void revealFocus() {
        auto *row = focusWidget();
        if (!row || row->parentWidget() != viewport_)
            return;
        if (row->y() < 0)
            scrollTo(offset_ + row->y());
        else if (row->y() + rowHeight_ > viewport_->height())
            scrollTo(offset_ + row->y() + rowHeight_ - viewport_->height());
    }

    void open(QMenu *menu, QAction *restore = nullptr) {
        const bool replacing = !rows_.isEmpty();
        if (replacing)
            setFocus(Qt::PopupFocusReason);
        for (auto *row : std::as_const(rows_)) {
            row->hide();
            row->deleteLater();
        }
        rows_.clear();
        path_.append(menu);
        offset_ = 0;
        const bool root = path_.size() == 1;
        Row *initial = nullptr;
        if (!root) {
            auto *back = new Row(menu->menuAction(), false, this);
            back->setObjectName("videoSettingsBack");
            back->setProperty("back", true);
            back->setAccessibleName(tr("Back"));
            back->setAccessibleDescription(back->text());
            connect(back, &QAbstractButton::clicked, this, &VideoSettings::pop);
            rows_.append(back);
        }
        for (auto *action : menu->actions()) {
            if (!action->isVisible() || action->isSeparator())
                continue;
            const bool settingsRow = root && action->property("settingsIcon").isValid();
            auto *row = new Row(action, settingsRow, viewport_);
            if (action->isEnabled() && (!initial || action == restore || (!root && !restore && action->isChecked())))
                initial = row;
            connect(row, &QAbstractButton::clicked, this, [this, row, settingsRow] {
                QPointer<QAction> action = row->action();
                if (!row->isVisible() || !action || !action->isEnabled())
                    return;
                if (action->menu()) {
                    open(action->menu());
                    return;
                }
                if (!settingsRow || !action->isCheckable())
                    hide();
                if (action)
                    action->trigger();
            });
            rows_.append(row);
        }
        for (auto *row : std::as_const(rows_)) {
            row->installEventFilter(this);
            row->show();
        }
        arrange();
        if (!initial && !root)
            initial = rows_.first();
        if (initial)
            initial->setFocus(Qt::PopupFocusReason);
        else
            setFocus(Qt::PopupFocusReason);
        revealFocus();
        if (replacing)
            QCoreApplication::postEvent(this, new QEvent(QEvent::LayoutRequest));
    }

    void pop() {
        if (path_.size() < 2) {
            hide();
            return;
        }
        const auto child = path_.takeLast();
        const auto parent = path_.takeLast();
        if (parent)
            open(parent, child ? child->menuAction() : nullptr);
        else
            hide();
    }

    bool focusNextPrevChild(bool next) override {
        if (!isVisible() || rows_.isEmpty())
            return QWidget::focusNextPrevChild(next);
        const int count = int(rows_.size()) + 1;
        const auto buttonAt = [this](int index) -> QAbstractButton * {
            if (index == rows_.size())
                return close_;
            return rows_[index];
        };
        int at = 0;
        while (at < count && buttonAt(at) != focusWidget())
            ++at;
        if (at == count && next)
            at = -1;
        for (int i = 0; i < count; ++i) {
            at = (at + (next ? 1 : count - 1)) % count;
            if (buttonAt(at)->isEnabled()) {
                buttonAt(at)->setFocus(next ? Qt::TabFocusReason : Qt::BacktabFocusReason);
                revealFocus();
                break;
            }
        }
        return true;
    }

    bool eventFilter(QObject *source, QEvent *event) override {
        if (event->type() == QEvent::Wheel) {
            wheelEvent(static_cast<QWheelEvent *>(event));
            return true;
        }
        if (event->type() == QEvent::KeyPress || event->type() == QEvent::ShortcutOverride) {
            auto *key = static_cast<QKeyEvent *>(event);
            const int code = key->key();
            const bool forward = code == (isRightToLeft() ? Qt::Key_Left : Qt::Key_Right);
            const bool back = code == (isRightToLeft() ? Qt::Key_Right : Qt::Key_Left);
            if (code == Qt::Key_Escape || code == Qt::Key_Backspace || code == Qt::Key_Up
                || code == Qt::Key_Down || code == Qt::Key_Return || code == Qt::Key_Enter
                || code == Qt::Key_Space || forward || back) {
                key->accept();
                if (event->type() == QEvent::ShortcutOverride)
                    return true;
                if (code == Qt::Key_Escape || code == Qt::Key_Backspace || back)
                    pop();
                else if (code == Qt::Key_Up || code == Qt::Key_Down)
                    focusNextPrevChild(code == Qt::Key_Down);
                else if (!key->isAutoRepeat()) {
                    if (source == close_) {
                        if (!forward)
                            close_->click();
                    } else {
                        auto *row = static_cast<Row *>(source);
                        if (!forward || (row->action() && row->action()->menu()))
                            row->click();
                    }
                }
                return true;
            }
        }
        return QWidget::eventFilter(source, event);
    }

    void keyPressEvent(QKeyEvent *event) override {
        if (event->key() == Qt::Key_Escape)
            pop();
        else
            QWidget::keyPressEvent(event);
    }

    void wheelEvent(QWheelEvent *event) override {
        const int pixels = event->pixelDelta().y();
        scrollTo(offset_ - (pixels ? pixels : qRound(event->angleDelta().y() * rowHeight_ / 120.0)));
        event->accept();
    }

    static constexpr int padding = 8;
    static constexpr int closeSize = 32;
    QPointer<QMenu> root_;
    QWidget *viewport_;
    TransportButton *close_ = new TransportButton(TransportButton::Close, tr("Close"), this, closeSize);
    QRect headerRect_;
    QList<QPointer<QMenu>> path_;
    QList<Row *> rows_;
    int rowHeight_ = 48;
    int offset_ = 0;
};

}
