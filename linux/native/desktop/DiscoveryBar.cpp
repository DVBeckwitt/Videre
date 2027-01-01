#include "DiscoveryBar.h"

#include <QApplication>
#include <QEvent>
#include <QHBoxLayout>
#include <QMenu>
#include <QPushButton>
#include <QScreen>
#include <QStyle>
#include <QStyleOptionButton>
#include <QStylePainter>
#include <QTextDocument>

namespace videre {
namespace {

constexpr int sideMargin = 12;
constexpr int regularGap = 6;
constexpr int minimumGap = 4;

class MoreButton final : public QPushButton {
public:
    using QPushButton::QPushButton;

protected:
    void paintEvent(QPaintEvent *event) override {
        if (width() >= sizeHint().width()) {
            QPushButton::paintEvent(event);
            return;
        }
        QStyleOptionButton option;
        initStyleOption(&option);
        option.features.setFlag(QStyleOptionButton::HasMenu, false);
        option.text = QStringLiteral("…");
        QStylePainter(this).drawControl(QStyle::CE_PushButton, option);
    }
};

}

DiscoveryBar::DiscoveryBar(QWidget *parent, const QString &prefix)
    : QWidget(parent), prefix_(prefix), row_(new QHBoxLayout(this)), more_(new MoreButton(tr("More"), this)) {
    setObjectName(prefix_ + "Bar");
    setAccessibleName(tr("Explore"));
    setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Fixed);
    row_->setContentsMargins(sideMargin, 0, sideMargin, 0);
    row_->setSizeConstraint(QLayout::SetNoConstraint);
    row_->setSpacing(regularGap);
    more_->setObjectName(prefix_ + "More");
    more_->setCursor(Qt::PointingHandCursor);
    more_->setAccessibleName(tr("More choices"));
    auto *menu = new QMenu(more_);
    menu->setStyleSheet("QMenu { menu-scrollable: 1; }");
    menu->setToolTipsVisible(true);
    connect(menu, &QMenu::aboutToShow, this, [this, menu] {
        menu->setMaximumHeight(screen()->availableGeometry().height());
        const auto entries = menu->actions();
        const int labelWidth = qMax(width(), menu->fontMetrics().horizontalAdvance(tr("More choices")));
        for (int i = 0; i < entries.size(); ++i) {
            const auto label = chips_.at(i)->accessibleName();
            auto text = menu->fontMetrics().elidedText(label, Qt::ElideMiddle, labelWidth);
            entries.at(i)->setToolTip(QStringLiteral("<qt>%1</qt>").arg(label.toHtmlEscaped()));
            entries.at(i)->setText(text.replace('&', "&&"));
        }
    });
    more_->setMenu(menu);
    row_->addWidget(more_);
    row_->addStretch();
    setStyleSheet(prefix_ == "music"
        ? "QPushButton { border-radius: 8px; padding: 6px 12px; }"
        : "QPushButton { border-radius: 13px; padding: 4px 11px; }");
    hide();
}

void DiscoveryBar::setChoices(const QStringList &names, int selected, const QSet<int> &playable) {
    if (selected < 0 || selected >= names.size())
        selected = -1;
    if (names == names_ && playable == playable_) {
        if (selected != selected_) {
            selected_ = selected;
            fitChoices();
        }
        return;
    }
    auto *menu = more_->menu();
    menu->close();
    while (chips_.size() > names.size()) {
        auto *chip = chips_.takeLast();
        chip->disconnect(this);
        row_->removeWidget(chip);
        chip->hide();
        chip->setObjectName({});
        chip->deleteLater();
        auto *action = menu->actions().last();
        action->disconnect(this);
        menu->removeAction(action);
        action->deleteLater();
    }
    while (chips_.size() < names.size()) {
        const int index = chips_.size();
        auto *chip = new QPushButton(this);
        chip->setObjectName(prefix_ + "Choice-" + QString::number(index));
        chip->setCursor(Qt::PointingHandCursor);
        chip->setCheckable(true);
        chip->setSizePolicy(QSizePolicy::Fixed, QSizePolicy::Fixed);
        row_->insertWidget(index, chip);
        chips_.append(chip);
        auto *action = new QAction(menu);
        action->setCheckable(true);
        menu->addAction(action);
        connect(chip, &QPushButton::clicked, this, [this, index] { choose(index); });
        connect(action, &QAction::triggered, this, [this, index] { choose(index); });
    }
    if (!chips_.isEmpty())
        setTabOrder(chips_.last(), more_);
    const auto actions = menu->actions();
    const auto playIcon = playable.isEmpty() ? QIcon{} : style()->standardIcon(QStyle::SP_MediaPlay);
    for (int i = 0; i < names.size(); ++i) {
        const auto label = names.at(i).simplified();
        const auto text = QString(label).replace('&', "&&");
        const auto icon = playable.contains(i) ? playIcon : QIcon{};
        chips_.at(i)->setIcon(icon);
        actions.at(i)->setIcon(icon);
        chips_.at(i)->setAccessibleDescription(playable.contains(i) ? tr("Play mix") : QString{});
        chips_.at(i)->setText(text);
        chips_.at(i)->setAccessibleName(label);
        actions.at(i)->setText(text);
    }
    names_ = names;
    playable_ = playable;
    selected_ = selected;
    fitChoices();
    setVisible(!names.isEmpty());
}

void DiscoveryBar::choose(int index) {
    if (index < 0 || index >= chips_.size())
        return;
    selected_ = index;
    fitChoices();
    if (auto callback = chosen)
        callback(index);
}

void DiscoveryBar::fitChoices() {
    auto *focused = QApplication::focusWidget();
    const auto actions = more_->menu()->actions();
    int chipWidth = 0;
    for (int i = 0; i < chips_.size(); ++i) {
        auto *chip = chips_.at(i);
        chip->setChecked(i == selected_);
        actions.at(i)->setChecked(i == selected_);
        chipWidth += chip->sizeHint().width();
    }
    const int gaps = qMax(0, int(chips_.size()) - 1);
    const int minimumRowWidth = chipWidth + gaps * minimumGap;
    const int moreWidth = more_->sizeHint().width();
    const int margin = qBound(0, (width() - qMin(minimumRowWidth, moreWidth)) / 2, sideMargin);
    row_->setContentsMargins(margin, 0, margin, 0);
    const int contentWidth = width() - 2 * margin;
    const bool overflow = minimumRowWidth > contentWidth;
    const int gap = !overflow && gaps > 0 ? qMin(regularGap, (contentWidth - chipWidth) / gaps) : regularGap;
    if (row_->spacing() != gap)
        row_->setSpacing(gap);
    more_->setMaximumWidth(qMin(moreWidth, contentWidth));
    more_->setVisible(overflow);
    int available = contentWidth - moreWidth;
    auto place = [&](int i) {
        auto *chip = chips_.at(i);
        const int cost = chip->sizeHint().width() + gap;
        const bool show = !overflow || cost <= available;
        if (show)
            available -= cost;
        chip->setVisible(show);
        actions.at(i)->setVisible(!show);
    };
    if (selected_ >= 0)
        place(selected_);
    for (int i = 0; i < chips_.size(); ++i)
        if (i != selected_)
            place(i);
    row_->activate();
    const auto active = chips_.value(selected_);
    if (focused && focused->parentWidget() == this && focused->isHidden() && !chips_.isEmpty()) {
        if (overflow)
            more_->setFocus(Qt::TabFocusReason);
        else
            (active ? active : chips_.first())->setFocus(Qt::TabFocusReason);
    }
    const auto description = active && active->isHidden()
        ? tr("More choices, selected %1").arg(active->accessibleName()) : tr("More choices");
    more_->setAccessibleName(description);
    more_->setToolTip(Qt::convertFromPlainText(description));
}

void DiscoveryBar::resizeEvent(QResizeEvent *event) {
    QWidget::resizeEvent(event);
    fitChoices();
}

void DiscoveryBar::changeEvent(QEvent *event) {
    QWidget::changeEvent(event);
    if (event->type() == QEvent::FontChange || event->type() == QEvent::StyleChange)
        fitChoices();
}

}
