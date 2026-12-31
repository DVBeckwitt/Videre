#pragma once

#include <QStringList>
#include <QWidget>
#include <functional>

class QHBoxLayout;
class QPushButton;

namespace videre {

class DiscoveryBar final : public QWidget {
public:
    explicit DiscoveryBar(QWidget *parent = nullptr);
    void setChoices(const QStringList &names, int selected = -1);

    std::function<void(int)> chosen;

protected:
    void resizeEvent(QResizeEvent *event) override;
    void changeEvent(QEvent *event) override;

private:
    void choose(int index);
    void fitChoices();

    QHBoxLayout *row_;
    QPushButton *more_;
    QList<QPushButton *> chips_;
    int selected_ = -1;
};

}
