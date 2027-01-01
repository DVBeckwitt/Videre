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
    static constexpr int maxPlaylistShortcuts = 6;
    static QString route(int index);
    static QList<QPair<QString, QString>> routeChoices();
    void setRoutes(const QStringList &order, const QStringList &hidden);
    const QStringList &visibleRoutes() const { return visible; }
    void setCurrent(const QString &id);
    void activateShortcut(int index);
    void setMusic(const QString &section, const QStringList &playlistNames, bool hasRepeat);
    void setCompact(bool compact);
    bool isCompact() const;

signals:
    void activated(const QString &id);
    void musicActivated(const QString &id);
    void homeRequested();
    void toggleRequested();

private:
    void updateMenu();
    QBoxLayout *top;
    QScrollArea *scroll;
    QVBoxLayout *list;
    QAbstractButton *brand;
    QAbstractButton *toggle;
    QMap<int, QLabel *> headings;
    QList<QAbstractButton *> destinations;
    QList<QAbstractButton *> musicButtons;
    QList<QAbstractButton *> shortcuts;
    QStringList preferred;
    QStringList visible;
    bool music = false;
    bool repeat = false;
    bool collapsed = false;
};

class MusicBar final : public QWidget {
    Q_OBJECT
public:
    explicit MusicBar(QWidget *moods, QWidget *parent = nullptr);
    void setSection(const QString &section);

signals:
    void genresRequested();
    void chartsRequested();

private:
    QAbstractButton *genres;
    QAbstractButton *charts;
};

class Header final : public QWidget {
    Q_OBJECT
public:
    explicit Header(QWidget *parent = nullptr);
    void enableSuggestions(App &app);
    void enableVoiceInput(App &app);
    void setSidebarHidden(bool hidden);
    void setBackEnabled(bool enabled);
    void setQuery(const QString &query);
    void focusSearch();
    bool isMusic() const;
    void setMusic(bool enabled);
    void setProfile(const QString &name);

signals:
    void toggleSidebarRequested();
    void homeRequested();
    void backRequested();
    void searchRequested(const QString &query, bool music);
    void modeRequested(bool music);
    void musicChanged(bool enabled);
    void profileRequested();

protected:
    void resizeEvent(QResizeEvent *event) override;

private:
    void submit();
    QAbstractButton *back;
    bool music = false;
    QAbstractButton *profile;
    QLineEdit *query;
    QAbstractButton *sidebarToggle;
    QAbstractButton *brand;
    QAbstractButton *videoMode;
    QAbstractButton *musicMode;
};

}
