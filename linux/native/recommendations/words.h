#pragma once

#include <QHash>
#include <QSet>
#include <QStringList>
#include <memory>

namespace videre::ranking {

struct Phrasing {
    QStringList words;
    QSet<QString> formats;
    QList<QStringList> chunks;

    QStringList phrases() const;
};

class Words {
public:
    explicit Words(const QString &language);
    ~Words();
    Phrasing parse(const QString &text);
    QString display(const QString &key) const;
    static bool compound(const QString &phrase);
    static double pacing(const QString &title, bool isShort);

private:
    QString key(const QString &word);
    QString profile_;
    QHash<QString, QString> keys_;
    QHash<QString, QString> forms_;
    struct Stemmers;
    std::unique_ptr<Stemmers> stemmers_;
};

}
