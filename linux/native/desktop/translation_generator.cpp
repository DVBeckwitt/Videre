#include "translation_format.h"
#include "translation_keys.h"

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSaveFile>
#include <QSet>

#include <stdexcept>

namespace {

using namespace videre;

QByteArray readFile(const QString &path) {
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        throw std::runtime_error((path + ": " + file.errorString()).toStdString());
    return file.readAll();
}

QJsonObject readObject(const QString &path) {
    QJsonParseError error;
    const auto document = QJsonDocument::fromJson(readFile(path), &error);
    if (!document.isObject())
        throw std::runtime_error((path + ": expected JSON object, " + error.errorString()).toStdString());
    return document.object();
}

void writeObject(const QString &path, const QJsonObject &object) {
    const auto data = QJsonDocument(object).toJson(QJsonDocument::Compact);
    if (QFile::exists(path) && readFile(path) == data)
        return;
    QSaveFile file(path);
    if (!file.open(QIODevice::WriteOnly) || file.write(data) != data.size() || !file.commit())
        throw std::runtime_error((path + ": " + file.errorString()).toStdString());
}

QSet<QString> nativeSources(const QStringList &files) {
    static const QRegularExpression calls(
        R"qt(\b(?:(?:tr|QT_TR_NOOP)\s*\(|(?:QT_TRANSLATE_NOOP|QCoreApplication::translate)\s*\(\s*"[^"]+"\s*,)\s*"([^"\\]+)")qt");
    QSet<QString> sources;
    for (const auto &path : files) {
        const auto code = QString::fromUtf8(readFile(path));
        auto matches = calls.globalMatch(code);
        while (matches.hasNext())
            sources.insert(matches.next().captured(1));
    }
    return sources;
}

struct Message {
    QString key;
    TranslationFormat format;
    QString suffix;
};

QHash<QString, Message> selectMessages(const QSet<QString> &sources, const QJsonObject &english) {
    QHash<QString, Message> indexed;
    for (auto it = english.begin(); it != english.end(); ++it) {
        if (it.key().startsWith('@') || !it.value().isString())
            continue;
        const auto format = TranslationFormat::parse(it.value().toString());
        if (!format.source.isEmpty())
            indexed.insert(format.source, indexed.contains(format.source) ? Message{} : Message{it.key(), format, {}});
    }
    const auto &curated = curatedTranslationKeys();
    for (auto it = curated.cbegin(); it != curated.cend(); ++it) {
        const auto format = TranslationFormat::parse(english.value(it.value()).toString());
        if (format.source.isEmpty() || !format.placeholder.isEmpty() || it.key().contains('%'))
            throw std::runtime_error(("Invalid translation key " + it.key() + " -> " + it.value()).toStdString());
        indexed.insert(it.key(), {it.value(), format, {}});
    }
    static const QRegularExpression suffix(R"((?:…|  (?:Ctrl|Alt)\+\S+)$)");
    QHash<QString, Message> selected;
    for (const auto &source : sources) {
        auto message = indexed.value(source);
        if (message.key.isEmpty()) {
            const auto match = suffix.match(source);
            if (match.hasMatch()) {
                message = indexed.value(source.left(match.capturedStart()));
                message.suffix = match.captured();
            }
        }
        selected.insert(source, message);
    }
    return selected;
}

void generate(const QStringList &args) {
    const QDir input(args.at(1)), output(args.at(2));
    if (!output.mkpath("."))
        throw std::runtime_error("Cannot create translation output directory");
    const auto extra = readObject(args.at(3));
    const auto sources = nativeSources(args.mid(4));
    const auto messages = selectMessages(sources, readObject(input.filePath("app_en.arb")));
    QJsonObject languages;
    for (const auto &file : input.entryList({"app_*.arb"}, QDir::Files)) {
        const auto code = QFileInfo(file).baseName().mid(4);
        const auto translations = readObject(input.filePath(file));
        const auto name = translations.value("nativeLanguageName").toString().trimmed();
        QJsonObject catalog;
        if (code != "en" && !name.isEmpty()) {
            for (auto it = messages.cbegin(); it != messages.cend(); ++it) {
                const auto &message = it.value();
                QString text;
                if (!message.key.isEmpty()) {
                    text = message.format.translate(translations.value(message.key).toString());
                    if (!text.isEmpty())
                        text += message.suffix;
                }
                if (text.isEmpty() && !it.key().contains('%')) {
                    const auto base = it.key().chopped(message.suffix.size());
                    const auto labels = extra.value(base).toObject();
                    text = TranslationFormat{}.translate(labels.value(code).toString());
                    if (!text.isEmpty())
                        text += message.suffix;
                }
                if (!text.isEmpty() && text != it.key())
                    catalog.insert(it.key(), text);
            }
        }
        if (code == "en" || !catalog.isEmpty())
            languages.insert(code, name);
        writeObject(output.filePath(code + ".json"), catalog);
    }
    if (!languages.contains("en") || languages.size() < 2)
        throw std::runtime_error("Missing native UI translations");
    writeObject(output.filePath("languages.json"), languages);
}

}

int main(int argc, char **argv) {
    QCoreApplication application(argc, argv);
    if (argc < 5)
        return 1;
    try {
        generate(application.arguments());
    } catch (const std::exception &error) {
        qCritical("%s", error.what());
        return 1;
    }
    return 0;
}
