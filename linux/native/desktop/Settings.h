#pragma once

#include <QScrollArea>

class QLineEdit;

namespace videre {

class App;

class Settings final : public QScrollArea {
    Q_OBJECT
public:
    explicit Settings(App &app, QWidget *parent = nullptr);
    void focusSearch();

signals:
    void shortcutsRequested();
    void profilesRequested();
    void collectionRequested(const QString &route);

private:
    QLineEdit *search_;
};

}
