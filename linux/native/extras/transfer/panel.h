#pragma once

#include <QDialog>
#include <QScreen>
#include <QScrollArea>
#include <QStyle>
#include <QVBoxLayout>

namespace videre::transfer {

inline void fitDialog(QDialog &dialog, const QSize &preferred) {
    const auto margin = dialog.style()->pixelMetric(QStyle::PM_LayoutLeftMargin, nullptr, &dialog);
    const auto title = dialog.style()->pixelMetric(QStyle::PM_TitleBarHeight, nullptr, &dialog);
    const auto screen = dialog.screen()->availableGeometry().size();
    dialog.resize(preferred.boundedTo(screen - QSize(2 * margin, 2 * margin + title)));
}

class DialogPanel : public QScrollArea {
public:
    explicit DialogPanel(QVBoxLayout *outer) : QScrollArea(outer->parentWidget()) {
        setFrameShape(QFrame::NoFrame);
        setWidgetResizable(true);
        auto *body = new QWidget;
        auto *layout = new QVBoxLayout(body);
        layout->setContentsMargins(0, 0, 0, 0);
        layout->setSizeConstraint(QLayout::SetMinAndMaxSize);
        layout->setAlignment(Qt::AlignTop);
        setWidget(body);
        outer->addWidget(this, 1);
    }

    QVBoxLayout *content() const { return static_cast<QVBoxLayout *>(widget()->layout()); }

    QSize sizeHint() const override { return widget()->sizeHint(); }
};

}
