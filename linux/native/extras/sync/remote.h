#pragma once

#include "document.h"
#include <QNetworkAccessManager>
#include <QPointer>
#include <functional>

namespace videre::sync {

class Remote final : public QObject {
    Q_OBJECT
public:
    enum class Problem { None, Connection, Preconditions, InvalidDocument, Busy, Cleanup };
    explicit Remote(Config config, QNetworkAccessManager &client, QObject *parent = nullptr);
    ~Remote() override;
    using Refresh = std::function<std::optional<Document>(const Document &)>;
    void synchronize(Document local, Refresh refresh = {});
    void test();
    void cancel();
    bool active() const;

signals:
    void finished(videre::sync::Remote::Problem problem, const videre::sync::Document &document);

private:
    enum class Step { None, Read, Write, Create, Initial, RefuseCreate, RefuseOverwrite, Unchanged,
                      Overwrite, Changed, RefuseStale, Final, Delete };

    void fetch();
    void request(Step step, const QByteArray &body = {}, const QByteArray &etag = {});
    void handle(int status, const QByteArray &etag, const QByteArray &body);
    void check(int status, const QByteArray &etag, const QByteArray &body);
    void finish(Problem problem);

    QNetworkAccessManager &client;
    QPointer<QNetworkReply> current;
    Config config;
    Document local;
    Refresh refresh;
    Document combined;
    QUrl url;
    Step step = Step::None;
    int attempts = 0;
    bool created = false;
    QByteArray tag;
    Problem result = Problem::None;
};

}
