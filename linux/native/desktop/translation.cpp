#include "translation.h"
#include "core/store.h"

#include <QApplication>
#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLibraryInfo>
#include <QLocale>
#include <QSettings>
#include <QTranslator>
#include <algorithm>
#include <stdexcept>

namespace videre {
namespace {

QJsonObject readCatalog(const QString &code) {
    QFile file(":/videre/languages/" + code + ".json");
    if (!file.open(QIODevice::ReadOnly))
        throw std::runtime_error(("Could not open embedded translation catalog " + code).toStdString());
    const auto catalog = QJsonDocument::fromJson(file.readAll());
    if (!catalog.isObject())
        throw std::runtime_error(("Invalid embedded translation catalog " + code).toStdString());
    return catalog.object();
}

const QJsonObject &languages() {
    static const QJsonObject names = readCatalog("languages");
    return names;
}

QString settingsFile(const Store &store) {
    return QDir(store.root()).filePath("desktop.ini");
}

QString systemLanguage() {
    const auto preferred = QLocale::system().uiLanguages();
    for (const auto &language : preferred) {
        const QLocale locale(language);
        if (locale.script() == QLocale::TraditionalHanScript && languages().contains("zh_Hant"))
            return "zh_Hant";
        const auto base = locale.name().section('_', 0, 0);
        if (languages().contains(base))
            return base;
    }
    return "en";
}

class NativeTranslator final : public QTranslator {
public:
    NativeTranslator(const QString &code, QObject *parent) : QTranslator(parent) {
        const auto catalog = readCatalog(code);
        labels.reserve(catalog.size());
        for (auto it = catalog.begin(); it != catalog.end(); ++it)
            labels.insert(it.key().toUtf8(), it.value().toString());
    }

    bool isEmpty() const override { return labels.isEmpty(); }

    QString translate(const char *context, const char *source, const char *, int n) const override {
        if (!source || n >= 0)
            return {};
        const QByteArrayView type(context);
        if (type.startsWith('Q') && type != "QObject" && type != "QDialog" && type != "QWidget"
            && type != "QListView" && type != "QAbstractTableModel"
            && type != "QMainWindow" && type != "QAbstractListModel" && type != "QStyledItemDelegate")
            return {};
        return labels.value(QByteArray::fromRawData(source, qstrlen(source)));
    }

private:
    QHash<QByteArray, QString> labels;
};

}

QList<QPair<QString, QString>> availableLanguages() {
    QList<QPair<QString, QString>> options;
    const auto &names = languages();
    for (auto it = names.begin(); it != names.end(); ++it)
        options.emplaceBack(it.key(), it.value().toString());
    std::sort(options.begin(), options.end(), [](const auto &a, const auto &b) {
        return QString::localeAwareCompare(a.second, b.second) < 0;
    });
    return options;
}

QString uiLanguage(const Store &store) {
    QSettings settings(settingsFile(store), QSettings::IniFormat);
    const QString code = settings.value("uiLanguage", "system").toString();
    return languages().contains(code) ? code : QStringLiteral("system");
}

bool setUiLanguage(const Store &store, const QString &code) {
    if (code != "system" && !languages().contains(code))
        return false;
    QSettings settings(settingsFile(store), QSettings::IniFormat);
    settings.setValue("uiLanguage", code);
    settings.sync();
    return settings.status() == QSettings::NoError;
}

void installTranslations(QApplication &application, const Store &store) {
    auto code = uiLanguage(store);
    if (code == "system")
        code = systemLanguage();
    const QLocale locale(code);
    if (code != "en") {
        application.installTranslator(new NativeTranslator(code, &application));
        auto *standard = new QTranslator(&application);
        if (standard->load(locale, "qtbase", "_", QLibraryInfo::path(QLibraryInfo::TranslationsPath)))
            application.installTranslator(standard);
        else
            delete standard;
    }
    application.setLayoutDirection(locale.textDirection());
}

}
