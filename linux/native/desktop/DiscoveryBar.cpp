#include "DiscoveryBar.h"

#include <QApplication>
#include <QEvent>
#include <QHBoxLayout>
#include <QMenu>
#include <QPushButton>
#include <QTextDocument>

namespace videre {

DiscoveryBar::DiscoveryBar(QWidget *parent)
    : QWidget(parent), row_(new QHBoxLayout(this)), more_(new QPushButton(tr("More"), this)) {
    setObjectName("discoveryBar");
    setAccessibleName(tr("Explore"));
    setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Fixed);
    row_->setContentsMargins(12, 0, 12, 0);
    row_->setSizeConstraint(QLayout::SetNoConstraint);
    row_->setSpacing(6);
    more_->setObjectName("discoveryMore");
    more_->setAccessibleName(tr("More choices"));
    auto *menu = new QMenu(more_);
    menu->setToolTipsVisible(true);
    connect(menu, &QMenu::aboutToShow, this, [this, menu] {
        const auto entries = menu->actions();
        for (int i = 0; i < entries.size(); ++i) {
            const auto label = chips_.at(i)->accessibleName();
            auto text = menu->fontMetrics().elidedText(label, Qt::ElideMiddle, width());
            entries.at(i)->setToolTip(QStringLiteral("<qt>%1</qt>").arg(label.toHtmlEscaped()));
            entries.at(i)->setText(text.replace('&', "&&"));
        }
    });
    more_->setMenu(menu);
    row_->addWidget(more_);
    row_->addStretch();
    setStyleSheet("QWidget#discoveryBar QPushButton { border-radius: 13px; padding: 4px 11px; }");
    hide();
}

void DiscoveryBar::setChoices(const QStringList &names, int selected) {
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
        chip->setObjectName("discoveryChoice-" + QString::number(index));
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
    for (int i = 0; i < names.size(); ++i) {
        const auto label = names.at(i).simplified();
        const auto text = QString(label).replace('&', "&&");
        chips_.at(i)->setText(text);
        chips_.at(i)->setAccessibleName(label);
        actions.at(i)->setText(text);
    }
    selected_ = selected >= 0 && selected < names.size() ? selected : -1;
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
    const int gap = row_->spacing();
    int needed = 0;
    for (int i = 0; i < chips_.size(); ++i) {
        auto *chip = chips_.at(i);
        chip->setChecked(i == selected_);
        actions.at(i)->setChecked(i == selected_);
        needed += chip->sizeHint().width() + (i ? gap : 0);
    }
    const auto margins = row_->contentsMargins();
    const int contentWidth = width() - margins.left() - margins.right();
    const bool overflow = needed > contentWidth;
    more_->setVisible(overflow);
    int available = contentWidth - more_->sizeHint().width();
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
