#include "remote.h"

#include <QNetworkReply>
#include <QNetworkRequest>
#include <QTimer>
#include <QUuid>
#include <algorithm>
#include <utility>

namespace videre::sync {
namespace {

constexpr int timeoutMs = 8000;
constexpr int maxAttempts = 4;
const QByteArray initial = QByteArray::fromHex("010203");
const QByteArray replacement = QByteArray::fromHex("040506");

bool strongTag(const QByteArray &tag) {
    if (tag.size() < 3 || tag.size() > 4096 || tag.front() != '"' || tag.back() != '"')
        return false;
    return std::all_of(tag.cbegin() + 1, tag.cend() - 1,
        [](char c) { return c >= 0x21 && c <= 0x7e && c != '"'; });
}

bool written(int status) {
    return status == 200 || status == 201 || status == 204;
}

}

Remote::Remote(Config config, QNetworkAccessManager &client, QObject *parent)
    : QObject(parent), client(client), config(std::move(config)) {}

Remote::~Remote() {
    cancel();
}

void Remote::cancel() {
    step = Step::None;
    if (current) {
        auto *reply = current.data();
        current.clear();
        reply->disconnect(this);
        reply->abort();
        reply->deleteLater();
    }
    created = false;
    combined = {};
    local = {};
    refresh = {};
}

bool Remote::active() const { return step != Step::None; }

void Remote::synchronize(Document local, Refresh refresh) {
    if (active()) {
        emit finished(Problem::Busy, {});
        return;
    }
    this->local = std::move(local);
    this->refresh = std::move(refresh);
    url = config.document();
    attempts = 0;
    fetch();
}

void Remote::fetch() {
    if (++attempts > maxAttempts)
        return finish(Problem::Busy);
    request(Step::Read);
}

void Remote::test() {
    if (active()) {
        emit finished(Problem::Busy, {});
        return;
    }
    const auto id = QUuid::createUuid().toString(QUuid::WithoutBraces);
    url = config.directory.resolved(QUrl("videre-probe-" + id + ".bin"));
    request(Step::Create, initial);
}

void Remote::request(Step next, const QByteArray &bytes, const QByteArray &etag) {
    step = next;
    QNetworkRequest req(url);
    req.setTransferTimeout(timeoutMs);
    req.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
    req.setAttribute(QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::Manual);
    req.setAttribute(QNetworkRequest::CookieSaveControlAttribute, QNetworkRequest::Manual);
    req.setAttribute(QNetworkRequest::AuthenticationReuseAttribute, QNetworkRequest::Manual);
    req.setAttribute(QNetworkRequest::CacheLoadControlAttribute, QNetworkRequest::AlwaysNetwork);
    req.setAttribute(QNetworkRequest::CacheSaveControlAttribute, false);
    req.setRawHeader("Cache-Control", "no-cache");
    if (!config.user.isEmpty() || !config.password.isEmpty())
        req.setRawHeader("Authorization", "Basic " + (config.user + ':' + config.password).toUtf8().toBase64());
    if (step == Step::Delete) {
        current = client.deleteResource(req);
    } else if (bytes.isEmpty()) {
        current = client.get(req);
    } else {
        req.setRawHeader("Content-Type", "application/octet-stream");
        if (etag.isEmpty())
            req.setRawHeader("If-None-Match", "*");
        else
            req.setRawHeader("If-Match", etag);
        current = client.put(req, bytes);
    }
    auto *reply = current.data();
    auto *timer = new QTimer(reply);
    timer->setSingleShot(true);
    connect(timer, &QTimer::timeout, reply, &QNetworkReply::abort);
    timer->start(timeoutMs);
    reply->setReadBufferSize(maxDocumentBytes + 1);
    const auto checkLength = [reply] {
        if (reply->bytesAvailable() > maxDocumentBytes ||
            reply->header(QNetworkRequest::ContentLengthHeader).toLongLong() > maxDocumentBytes)
            reply->abort();
    };
    connect(reply, &QNetworkReply::readyRead, this, checkLength);
    connect(reply, &QNetworkReply::metaDataChanged, this, checkLength);
    connect(reply, &QNetworkReply::finished, this, [this, reply, timer] {
        timer->stop();
        if (current != reply)
            return;
        current.clear();
        reply->deleteLater();
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        if (reply->error() == QNetworkReply::OperationCanceledError ||
            (status >= 200 && status < 300 && reply->error() != QNetworkReply::NoError) ||
            reply->bytesAvailable() > maxDocumentBytes)
            return finish(Problem::Connection);
        handle(status, reply->rawHeader("ETag"), reply->readAll());
    });
}

void Remote::handle(int status, const QByteArray &etag, const QByteArray &body) {
    if (step == Step::Write) {
        if (status == 412)
            return fetch();
        return finish(written(status) ? Problem::None : Problem::Connection);
    }
    if (step != Step::Read)
        return check(status, etag, body);
    Document remote;
    if (status == 200) {
        if (!strongTag(etag))
            return finish(Problem::Preconditions);
        const auto plain = config.pairing.open(body);
        if (!plain)
            return finish(Problem::InvalidDocument);
        const auto parsed = decode(*plain);
        if (!parsed)
            return finish(Problem::InvalidDocument);
        remote = *parsed;
    } else if (status != 404) {
        return finish(Problem::Connection);
    }
    if (refresh) {
        auto updated = refresh(remote);
        if (!updated)
            return finish(Problem::InvalidDocument);
        local = std::move(*updated);
    }
    auto merged = merge(remote, local);
    if (!merged)
        return finish(Problem::InvalidDocument);
    combined = std::move(*merged);
    if (equivalent(remote, combined))
        return finish(Problem::None);
    const auto serialized = encode(combined);
    if (!serialized)
        return finish(Problem::InvalidDocument);
    const auto encrypted = config.pairing.seal(*serialized);
    if (!encrypted)
        return finish(Problem::InvalidDocument);
    request(Step::Write, *encrypted, status == 404 ? QByteArray{} : etag);
}

void Remote::check(int status, const QByteArray &etag, const QByteArray &body) {
    switch (step) {
    case Step::Create:
        if (!written(status))
            return finish(Problem::Connection);
        created = true;
        return request(Step::Initial);
    case Step::Initial:
        if (status != 200 || body != initial || !strongTag(etag))
            break;
        tag = etag;
        return request(Step::RefuseCreate, replacement);
    case Step::RefuseCreate:
        if (status != 412)
            break;
        return request(Step::RefuseOverwrite, replacement, "\"videre-stale\"");
    case Step::RefuseOverwrite:
        if (status != 412)
            break;
        return request(Step::Unchanged);
    case Step::Unchanged:
        if (status != 200 || body != initial || etag != tag)
            break;
        return request(Step::Overwrite, replacement, tag);
    case Step::Overwrite:
        if (!written(status))
            break;
        return request(Step::Changed);
    case Step::Changed:
        if (status != 200 || body != replacement || !strongTag(etag) || etag == tag)
            break;
        return request(Step::RefuseStale, initial, tag);
    case Step::RefuseStale:
        if (status != 412)
            break;
        return request(Step::Final);
    case Step::Final:
        if (status == 200 && body == replacement)
            return finish(Problem::None);
        break;
    case Step::Delete:
        return finish(written(status) || status == 404 ? result : Problem::Cleanup);
    default:
        return finish(Problem::Connection);
    }
    finish(Problem::Preconditions);
}

void Remote::finish(Problem problem) {
    if (created && step != Step::Delete) {
        created = false;
        result = problem;
        return request(Step::Delete);
    }
    if (step == Step::Delete && problem == Problem::Connection)
        problem = Problem::Cleanup;
    step = Step::None;
    created = false;
    local.clear();
    refresh = {};
    const auto document = std::exchange(combined, {});
    emit finished(problem, problem == Problem::None ? document : Document{});
}

}
