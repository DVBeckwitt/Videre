#pragma once

#include <QStringList>
#include <QWidget>

class QLineEdit;

namespace videre {

class App;

class Settings final : public QWidget {
    Q_OBJECT
public:
    explicit Settings(App &app, QWidget *parent = nullptr);
    void focusSearch();
    static QStringList defaultHomeSections() { return {"topics", "subscriptions"}; }
    static void customizeHome(App &app, QWidget *parent);

signals:
    void shortcutsRequested();
    void profilesRequested();
    void collectionRequested(const QString &route);

private:
    QLineEdit *search_;
};

}
