#include "background_window.h"
#include "core/app.h"

#include <QApplication>
#include <QEvent>
#include <QMainWindow>
#include <QMenu>
#include <QSystemTrayIcon>
#include <QTimer>

namespace videre {
namespace {

class BackgroundWindow final : public QObject {
public:
    BackgroundWindow(App &app, QWidget &window) : QObject(&window), app_(app), window_(window) {
        connect(&app.store(), &Store::profileChanged, this, &BackgroundWindow::update);
        connect(&app.store(), &Store::settingChanged, this, [this](const QString &key) {
            if (key == "closeToTray")
                update();
        });
        update();
    }

private:
    App &app_;
    QWidget &window_;
    QSystemTrayIcon *tray_ = nullptr;

    bool eventFilter(QObject *, QEvent *event) override {
        if (event->type() == QEvent::Close)
            setEnabled(QSystemTrayIcon::isSystemTrayAvailable());
        return false;
    }

    void disable() {
        window_.setAttribute(Qt::WA_QuitOnClose, true);
        tray_->hide();
        tray_->contextMenu()->deleteLater();
        tray_->deleteLater();
        tray_ = nullptr;
    }

    void update() {
        const bool requested = app_.store().setting("closeToTray", false).toBool();
        if (requested)
            window_.installEventFilter(this);
        else
            window_.removeEventFilter(this);
        setEnabled(requested && QSystemTrayIcon::isSystemTrayAvailable());
    }

    void setEnabled(bool enabled) {
        if (enabled == bool(tray_))
            return;
        if (!enabled) {
            disable();
            if (!window_.isVisible())
                emit app_.windowRequested("raise");
            return;
        }

        tray_ = new QSystemTrayIcon(window_.windowIcon(), this);
        tray_->setToolTip(QCoreApplication::applicationName());
        auto *menu = new QMenu(&window_);
        const auto show = [this] { emit app_.windowRequested("raise"); };
        menu->addAction(tr("Show Videre"), this, show);
        menu->addAction(tr("Downloads"), this, [this, show] {
            show();
            app_.navigate(Page::Downloads);
        });
        menu->addSeparator();
        menu->addAction(tr("Quit"), this, [this] { emit app_.windowRequested("quit"); });
        tray_->setContextMenu(menu);
        connect(tray_, &QSystemTrayIcon::activated, this, [show](auto reason) {
            if (reason == QSystemTrayIcon::Trigger || reason == QSystemTrayIcon::DoubleClick)
                show();
        });
        tray_->show();
        window_.setAttribute(Qt::WA_QuitOnClose, false);
    }
};

}

void installBackgroundWindow(App &app, QWidget &page) {
    QTimer::singleShot(0, &page, [&app, &page] {
        if (auto *window = qobject_cast<QMainWindow *>(page.window()))
            new BackgroundWindow(app, *window);
    });
}

}
