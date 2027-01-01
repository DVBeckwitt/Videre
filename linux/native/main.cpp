#include "core/modules.h"
#include "desktop/Theme.h"
#include "desktop/translation.h"
#include "extras/charts/charts.h"
#include "extras/community/community.h"
#include "extras/install/install.h"
#include "extras/mixes/mixes.h"
#include "extras/support/support.h"
#include "extras/stats/stats.h"
#include "extras/sync/controller.h"
#include "platform/desktop_services.h"
#include "recommendations/controls.h"

#include <QApplication>
#include <QDir>
#include <QFileInfo>
#include <QIcon>
#include <QMainWindow>
#include <QMessageBox>
#include <QStandardPaths>

#include <clocale>
#include <cstdio>
#include <exception>
#include <memory>
#include <stdexcept>
#include <string_view>
#include <sys/stat.h>

namespace {

constexpr auto appId = "com.github.dvbeckwitt.videre";

int run(QApplication &application) {
    videre::DesktopServices services;
    if (!services.start(application.arguments().mid(1)))
        return 0;
    const QString home = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation);
    if (home.isEmpty() || !QDir::isAbsolutePath(home))
        throw std::runtime_error("Unable to locate a writable Linux data directory.");
    videre::Store store(QDir(home).filePath(QString::fromLatin1(appId) + "/native"));
    videre::installTranslations(application, store);
    videre::App app(store);
    videre::Views views;
    views.musicCharts = videre::createMusicCharts;
    videre::installNetwork(app);
    videre::installPlayback(app, views);
    videre::installLibrary(app, views);
    videre::installPlatform(app, views);
    videre::installTransfer(app);
    videre::installCast(app);
    videre::installLyrics(app);
    videre::installWatch(app);
    videre::installCommunity(app);
    std::unique_ptr<QMainWindow> window(videre::createWindow(app, views));
    videre::installSupport(app, *window);
    videre::installRecommendationControls(app, *window);
    videre::installStats(app, *window);
    videre::installCharts(app, *window);
    videre::installMixes(app, *window);
    videre::installSync(app, *window);
    QObject::connect(&app, &videre::App::windowRequested, window.get(), [parent = window.get()](const QString &name) {
        if (name == "install-videre")
            videre::showInstaller(parent);
    });
    window->show();
    services.attach(app);
    return application.exec();
}

}

int main(int argc, char *argv[]) {
    if (argc == 2 && std::string_view(argv[1]) == "--version") {
        std::puts("Videre " VIDERE_VERSION " (Linux C++)");
        return 0;
    }
    if (argc == 2 && std::string_view(argv[1]) == "--help") {
        std::puts("Usage: videre [FILE | URL | --music-home | --music-search | --music-library | --shuffle-local-music | --install]");
        return 0;
    }
    umask(0077);
    QCoreApplication::setApplicationName("Videre");
    QCoreApplication::setApplicationVersion(VIDERE_VERSION);
    QGuiApplication::setDesktopFileName(appId);
    QApplication application(argc, argv);
    videre::installPopupControls(application);
    std::setlocale(LC_NUMERIC, "C");
    application.setWindowIcon(QIcon(":/assets/icon-with-background.png"));
    try {
        const auto args = application.arguments();
        if ((args.size() == 2 && args.last() == "--install") ||
            (args.size() == 1 && QFileInfo(args.first()).fileName() == "Install Videre")) {
            videre::applyTheme("dark");
            return videre::showInstaller();
        }
        return run(application);
    } catch (const std::exception &error) {
        const auto message = QString::fromUtf8(error.what());
        qCritical().noquote() << message;
        QMessageBox::critical(nullptr, QObject::tr("Videre"), message.toHtmlEscaped());
        return 1;
    }
}
