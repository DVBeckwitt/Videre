#pragma once

#include <QMouseEvent>
#include <QPainter>
#include <QWidget>

namespace videre::support {

class PictureReview final : public QWidget {
public:
    PictureReview(const QImage &image, bool editable) : image(image), editable(editable) {
        setFixedSize(image.size());
        setObjectName("pictureCanvas");
        if (editable)
            setCursor(Qt::CrossCursor);
    }

    void setHighlight(bool enabled) { highlight = enabled; }

    void undo() {
        if (!marks.isEmpty()) {
            marks.removeLast();
            update();
        }
    }

    QImage result() const {
        QImage copy = image;
        QPainter painter(&copy);
        for (const auto &mark : marks)
            mark.draw(painter);
        painter.end();
        return copy;
    }

protected:
    void paintEvent(QPaintEvent *) override {
        QPainter painter(this);
        painter.drawImage(QPoint(), image);
        for (const auto &mark : marks)
            mark.draw(painter);
        if (dragging)
            current.draw(painter);
    }

    void mousePressEvent(QMouseEvent *event) override {
        if (!editable || event->button() != Qt::LeftButton)
            return;
        dragging = true;
        current = {QRect(event->pos(), event->pos()), highlight};
        update();
    }

    void mouseMoveEvent(QMouseEvent *event) override {
        if (dragging) {
            current.area.setBottomRight(event->pos());
            update();
        }
    }

    void mouseReleaseEvent(QMouseEvent *event) override {
        if (!dragging || event->button() != Qt::LeftButton)
            return;
        dragging = false;
        current.area.setBottomRight(event->pos());
        marks.append(current);
        update();
    }

private:
    struct Mark {
        QRect area;
        bool highlight = false;
        void draw(QPainter &painter) const {
            if (highlight) {
                painter.setPen(QPen(Qt::red, 4));
                painter.drawRect(area.normalized());
            } else
                painter.fillRect(area.normalized(), Qt::black);
        }
    };

    QImage image;
    bool editable = false;
    bool highlight = false;
    bool dragging = false;
    Mark current;
    QList<Mark> marks;
};

}
