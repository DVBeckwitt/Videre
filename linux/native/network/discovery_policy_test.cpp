#include "network/discovery_policy.h"

#include <QDateTime>
#include <QNetworkReply>
#include <QTest>
#include <limits>

using namespace videre;

namespace {

const qint64 now = QDateTime::fromString("2024-01-01T12:00:00Z", Qt::ISODate).toMSecsSinceEpoch();
constexpr qint64 dayMs = 24 * 60 * 60 * 1000;

class Reply final : public QNetworkReply {
  public:
    Reply() {
        QNetworkRequest request(QUrl("https://fixture.example/api/v1/trending?type=Music"));
        request.setRawHeader("Accept", "application/json");
        request.setRawHeader("Accept-Encoding", "identity");
        request.setRawHeader("User-Agent", "Videre/fixture");
        setOperation(QNetworkAccessManager::GetOperation);
        setRequest(request);
        setUrl(request.url());
        setAttribute(QNetworkRequest::HttpStatusCodeAttribute, 200);
        setRawHeader("Content-Type", "application/json");
        setFinished(true);
    }

    using QNetworkReply::setAttribute;
    using QNetworkReply::setError;
    using QNetworkReply::setOperation;
    using QNetworkReply::setRawHeader;
    using QNetworkReply::setRequest;

    void abort() override {}

  private:
    qint64 readData(char *, qint64) override { return -1; }
};

}

class DiscoveryPolicyTest final : public QObject {
    Q_OBJECT
  private slots:
    void boundedLifetime() {
        Reply reply;
        QCOMPARE(discoveryExpiryMs(reply, now), now + dayMs);
        QCOMPARE(discoveryExpiryMs(reply, std::numeric_limits<qint64>::max()), 0);
        reply.setRawHeader("Cache-Control", "public, immutable, max-age=31536000");
        QCOMPARE(discoveryExpiryMs(reply, now), now + dayMs);
        reply.setRawHeader("Cache-Control",
                           "MAX-AGE = \"120\", stale-if-error=600, stale-while-revalidate=60");
        QCOMPARE(discoveryExpiryMs(reply, now), now + 120000);
        reply.setRawHeader("Cache-Control", "public, max-age=300, s-maxage=90");
        QCOMPARE(discoveryExpiryMs(reply, now), now + 90000);
        reply.setRawHeader("Age", "35");
        QCOMPARE(discoveryExpiryMs(reply, now), now + 55000);
        reply.setRawHeader("Date", "Mon, 01 Jan 2024 11:59:00 GMT");
        QCOMPARE(discoveryExpiryMs(reply, now), now + 30000);
        reply.setRawHeader("Age", "85");
        QCOMPARE(discoveryExpiryMs(reply, now), now + 5000);
        reply.setRawHeader("Age", "90");
        QCOMPARE(discoveryExpiryMs(reply, now), 0);
    }

    void dateAndExpiry() {
        Reply reply;
        reply.setRawHeader("Date", "Mon, 01 Jan 2024 11:00:00 GMT");
        QCOMPARE(discoveryExpiryMs(reply, now), now + dayMs - 3600000);
        reply.setRawHeader("Expires", "Mon, 01 Jan 2024 12:30:00 GMT");
        QCOMPARE(discoveryExpiryMs(reply, now), now + 1800000);
        reply.setRawHeader("Cache-Control", "max-age=3700");
        QCOMPARE(discoveryExpiryMs(reply, now), now + 100000);
        reply.setRawHeader("Expires", "Mon, 01 Jan 2024 12:00:00 GMT");
        QCOMPARE(discoveryExpiryMs(reply, now), 0);
        reply.setRawHeader("Expires", "Mon, 01 Jan 2024 12:01:00 GMT");
        reply.setRawHeader("Age", "3645");
        QCOMPARE(discoveryExpiryMs(reply, now), now + 15000);
        reply.setRawHeader("Date", "Sun, 31 Dec 2023 12:00:00 GMT");
        QCOMPARE(discoveryExpiryMs(reply, now), 0);
    }

    void rejectedFreshness() {
        for (const auto *control :
             {"private", "pUbLiC, PRIVATE=\"field\"", "NO-STORE, max-age=300", "public, no-cache",
              "max-age=30, must-revalidate", "proxy-revalidate", "max-age", "max-age=", "max-age=0",
              "max-age=+2", "max-age=-1", "max-age=1.5", "max-age=12x", "max-age=\"5",
              "max-age=60, max-age=120", "max-age=9223372036854775808", "max-age=1, s-maxage=0"}) {
            Reply reply;
            reply.setRawHeader("Cache-Control", control);
            QVERIFY2(discoveryExpiryMs(reply, now) == 0, control);
        }
        for (const auto *age : {"86400", "-1", "bad", "30, 40", "1.25", "9223372036854775808"}) {
            Reply reply;
            reply.setRawHeader("Age", age);
            QVERIFY2(discoveryExpiryMs(reply, now) == 0, age);
        }
        for (const auto *name : {"Date", "Expires"}) {
            Reply reply;
            reply.setRawHeader("Cache-Control", "public, max-age=90");
            for (const auto *value :
                 {"0", "yesterday", "Mon, 32 Jan 2024 12:30:00 GMT", "Mon, 01 Jan 2024 12:30:00 GMT extra"}) {
                reply.setRawHeader(name, value);
                QVERIFY2(discoveryExpiryMs(reply, now) == 0, value);
            }
        }
    }

    void ignoresAccountAndChallengeReplies() {
        for (const auto *name :
             {"Set-Cookie", "set-cookie2", "Pragma", "WWW-Authenticate", "Proxy-Authenticate", "Retry-After",
              "Authentication-Info", "Proxy-Authentication-Info", "Location", "Content-Range",
              "X-Invidious-Token"}) {
            Reply reply;
            reply.setRawHeader(name, "fixture");
            QVERIFY2(discoveryExpiryMs(reply, now) == 0, name);
        }
        for (const auto *name : {"Authorization", "Proxy-Authorization", "Cookie", "Accept-Language",
                                 "X-Invidious-Token", "X-Client-Name"}) {
            Reply reply;
            auto request = reply.request();
            request.setRawHeader(name, "fixture");
            reply.setRequest(request);
            QVERIFY2(discoveryExpiryMs(reply, now) == 0, name);
        }
        Reply account;
        account.setRequest(QNetworkRequest(QUrl("https://fixture.example/site/api/v1/auth/feed")));
        QCOMPARE(discoveryExpiryMs(account, now), 0);
        Reply html;
        html.setRawHeader("Content-Type", "text/html; charset=UTF-8");
        QCOMPARE(discoveryExpiryMs(html, now), 0);
    }

    void requiresSuccessfulGet() {
        Reply reply;
        for (const auto status : {0, 204, 206, 302, 304, 401, 403, 429, 503}) {
            reply.setAttribute(QNetworkRequest::HttpStatusCodeAttribute, status);
            QCOMPARE(discoveryExpiryMs(reply, now), 0);
        }
        reply.setAttribute(QNetworkRequest::HttpStatusCodeAttribute, 200);
        reply.setOperation(QNetworkAccessManager::PostOperation);
        QCOMPARE(discoveryExpiryMs(reply, now), 0);
        reply.setOperation(QNetworkAccessManager::GetOperation);
        reply.setError(QNetworkReply::RemoteHostClosedError, "interrupted");
        QCOMPARE(discoveryExpiryMs(reply, now), 0);
    }

    void onlyFixedTransportVariants() {
        Reply reply;
        reply.setRawHeader("Vary", "Accept-Encoding, ACCEPT");
        QCOMPARE(discoveryExpiryMs(reply, now), now + dayMs);
        auto request = reply.request();
        request.setRawHeader("Accept-Encoding", "gzip");
        reply.setRequest(request);
        QCOMPARE(discoveryExpiryMs(reply, now), 0);
        reply.setRawHeader("Vary", "Accept");
        request.setRawHeader("Accept", "image/png");
        reply.setRequest(request);
        QCOMPARE(discoveryExpiryMs(reply, now), 0);
        for (const auto *vary : {"*", "Cookie", "Accept-Language", "Accept, Authorization", "User-Agent"}) {
            Reply varied;
            varied.setRawHeader("Vary", vary);
            QVERIFY2(discoveryExpiryMs(varied, now) == 0, vary);
        }
    }
};

QTEST_GUILESS_MAIN(DiscoveryPolicyTest)
#include "discovery_policy_test.moc"
