#pragma once

#include <QObject>
#include <QPointer>
#include <QStringList>

namespace videre {

class App;
struct MediaItem;
enum class Page;

class DesktopServices final : public QObject {
    Q_OBJECT
public:
    using QObject::QObject;
    ~DesktopServices() override;

    bool start(const QStringList &arguments);
    void attach(App &app);
    static void notify(App &app, Page page, const QString &title, const QString &message);
    static void notifyTarget(App &app, const MediaItem &target, const QString &message);

public Q_SLOTS:
    Q_SCRIPTABLE bool OpenArguments(const QStringList &arguments);

private:
    QPointer<App> app_;
    QList<QStringList> pending_;
    bool registered_ = false;
    bool started_ = false;
    bool raisePending_ = false;
};

} // namespace videre
