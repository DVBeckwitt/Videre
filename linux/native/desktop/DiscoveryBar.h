#pragma once

#include <QSet>
#include <QStringList>
#include <QWidget>
#include <functional>

class QHBoxLayout;
class QPushButton;

namespace videre {

class DiscoveryBar final : public QWidget {
public:
    explicit DiscoveryBar(QWidget *parent = nullptr, const QString &prefix = QStringLiteral("discovery"));
    void setChoices(const QStringList &names, int selected = -1, const QSet<int> &playable = {});

    std::function<void(int)> chosen;

protected:
    void resizeEvent(QResizeEvent *event) override;
    void changeEvent(QEvent *event) override;

private:
    void choose(int index);
    void fitChoices();

    const QString prefix_;
    QHBoxLayout *row_;
    QPushButton *more_;
    QList<QPushButton *> chips_;
    QStringList names_;
    QSet<int> playable_;
    int selected_ = -1;
};

}
