#pragma once

#include <QMap>
#include <QStringList>
#include <QWidget>

class QAbstractButton;
class QBoxLayout;
class QLabel;
class QLineEdit;
class QScrollArea;
class QVBoxLayout;

namespace videre {

class App;

inline bool changesSearchScope(const QString &key) {
    return key == "country" || key == "incognito" || key == "network/language"
        || key == "network/proxyHost" || key == "network/proxyPort" || key == "network/proxyEnabled";
}

class Sidebar final : public QWidget {
    Q_OBJECT
public:
    explicit Sidebar(QWidget *parent = nullptr);
    static QString route(int index);
    static QList<QPair<QString, QString>> routeChoices();
    void setRoutes(const QStringList &order, const QStringList &hidden);
    const QStringList &visibleRoutes() const { return visible; }
    void setCurrent(const QString &id);
    void setCompact(bool compact);
    bool isCompact() const;

signals:
    void activated(const QString &id);
    void toggleRequested();

private:
    QBoxLayout *top;
    QScrollArea *scroll;
    QVBoxLayout *list;
    QLabel *brand;
    QLabel *logo;
    QAbstractButton *toggle;
    QMap<int, QLabel *> headings;
    QList<QAbstractButton *> destinations;
    QStringList visible;
    bool collapsed = false;
};

class Header final : public QWidget {
    Q_OBJECT
public:
    explicit Header(QWidget *parent = nullptr);
    void enableSuggestions(App &app);
    void enableVoiceInput(App &app);
    void setBackEnabled(bool enabled);
    void setQuery(const QString &query);
    void focusSearch();
    void setMusic(bool enabled);
    void setProfile(const QString &name);

signals:
    void backRequested();
    void searchRequested(const QString &query, bool music);
    void homeRequested(bool music);
    void profileRequested();
    void shortcutsRequested();

protected:
    void resizeEvent(QResizeEvent *event) override;

private:
    void submit();
    QAbstractButton *back;
    QAbstractButton *watch;
    QAbstractButton *music;
    QAbstractButton *profile;
    QLineEdit *query;
};

}
