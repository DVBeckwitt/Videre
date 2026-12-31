#pragma once

#include <QObject>
#include <QPointer>
#include <QStringList>
#include <functional>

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
    enum class TransferAlert { Progress, Failure };
    static void notifyTransfer(App &app, const QString &title, const QString &message,
                               std::function<void()> retry = {});
    static void dismissTransfer(App &app, TransferAlert alert);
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
