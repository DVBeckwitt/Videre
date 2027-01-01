#include "dialog.h"

#include "core/app.h"
#include "core/durable.h"
#include "core/sources.h"
#include "feeds.h"
#include "network/proxy.h"
#include "similar.h"
#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QElapsedTimer>
#include <QFormLayout>
#include <QFutureWatcher>
#include <QHeaderView>
#include <QLabel>
#include <QMainWindow>
#include <QNetworkReply>
#include <QPushButton>
#include <QScreen>
#include <QScrollArea>
#include <QSignalBlocker>
#include <QStyle>
#include <QTimer>
#include <QTreeWidget>
#include <QVBoxLayout>
#include <QtConcurrentRun>
#include <algorithm>
#include <utility>

namespace videre::charts {
namespace {

constexpr auto setting = "music/chartChoices";
constexpr auto cacheLifetimeMs = 10 * 60 * 1000;
constexpr auto cacheEntries = 8;
constexpr auto requestTimeoutMs = 8000;
constexpr auto publisher = "UCrKZcyOJVWnJ60zM1XWllNw";

struct Cached {
    QUrl url;
    Snapshot chart;
    qint64 expires;
};

class ChartView final : public QWidget {
public:
    ChartView(App &app, std::unique_ptr<QNetworkAccessManager> network,
              QDialog *parent = nullptr, std::optional<Seed> source = {})
        : QWidget(parent), dialog(parent), app(app), store(app.store()), profile(store.profileId()),
          manager(std::move(network)), seed(std::move(source)) {
        auto *frame = new QVBoxLayout(this);
        if (dialog)
            frame->setContentsMargins(0, 0, 0, 0);
        else
            frame->setContentsMargins(12, 8, 12, 8);
        auto *scroll = new QScrollArea;
        scroll->setFrameShape(QFrame::NoFrame);
        scroll->setWidgetResizable(true);
        frame->addWidget(scroll, 1);
        auto *body = new QWidget;
        auto *layout = new QVBoxLayout(body);
        layout->setContentsMargins(0, 0, 0, 0);
        layout->setSizeConstraint(QLayout::SetMinAndMaxSize);
        if (seed) {
            lookup = Edition{{}, Feed::ListenBrainz, {}, lookupUrl(*seed)};
            auto *preview = note(layout);
            preview->setObjectName("similarPreview");
            preview->setText(tr("Artist  %1\nTitle  %2").arg(seed->artist, seed->title));
            preview->setTextInteractionFlags(Qt::TextSelectableByMouse | Qt::TextSelectableByKeyboard);
        } else {
            setObjectName("musicCharts");
            setAccessibleName(tr("Top charts"));
            layout->setSpacing(8);
            auto *title = note(layout);
            title->setObjectName("title");
            title->setText(accessibleName());
            setupProviders(layout);
        }
        description = note(layout);
        consent = new QCheckBox(seed ? tr("Allow this lookup and refreshes")
                                     : tr("Allow this chart and refreshes"));
        consent->setObjectName("chartConsent");
        layout->addWidget(consent);
        load = new QPushButton(tr("Load chart"));
        load->setObjectName("chartLoad");
        load->setAutoDefault(false);
        if (!dialog)
            layout->addWidget(load, 0, Qt::AlignLeading);
        table = new QTreeWidget;
        table->setObjectName("chartRows");
        table->setAccessibleName(seed ? tr("Suggested songs") : tr("Ranked songs"));
        table->setHeaderLabels({seed ? QStringLiteral("#") : tr("Rank"), tr("Title"), tr("Artist")});
        table->setRootIsDecorated(false);
        table->setUniformRowHeights(true);
        table->setMinimumHeight(120);
        table->header()->setStretchLastSection(false);
        table->header()->setSectionResizeMode(0, QHeaderView::ResizeToContents);
        table->header()->setSectionResizeMode(1, QHeaderView::Stretch);
        table->header()->setSectionResizeMode(2, QHeaderView::Stretch);
        layout->addWidget(table, 1);
        status = note(layout);
        status->setObjectName("chartStatus");
        search = new QPushButton(tr("Search Music for selected song"));
        search->setObjectName("chartSearch");
        search->setAutoDefault(false);
        search->setToolTip(tr("Send the selected title and artist to your Music instance."));
        layout->addWidget(search);
        if (!dialog)
            layout->addStretch();
        scroll->setWidget(body);

        elapsed.start();
        timeout.setSingleShot(true);
        connect(&timeout, &QTimer::timeout, this, [this] { fail(tr("The request timed out.")); });
        connect(consent, &QCheckBox::toggled, this, [this](bool allowed) {
            if (!allowed) {
                reset();
                cache.clear();
            }
            updateButtons();
        });
        connect(load, &QPushButton::clicked, this, &ChartView::request);
        connect(search, &QPushButton::clicked, this, &ChartView::findSong);
        connect(table, &QTreeWidget::itemActivated, this, &ChartView::findSong);
        connect(table, &QTreeWidget::itemSelectionChanged, this, &ChartView::updateButtons);
        connect(&store, &Store::profileAboutToChange, this, &ChartView::invalidate);
        connect(&store, &Store::instancesChanged, this, &ChartView::invalidate);
        connect(&store, &Store::settingChanged, this, [this](const QString &key) {
            if (key == "country" || key == "incognito" || key.startsWith("network/"))
                invalidate();
        });
        if (dialog) {
            auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close);
            buttons->addButton(load, QDialogButtonBox::ActionRole);
            frame->addWidget(buttons);
            connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
            connect(&app, &App::queueChanged, this, [this] { updateSuggestions(true); });
            connect(&store, &Store::collectionChanged, this, [this](const QString &name) {
                if (name == "blockedChannels" || name == "hidden" || name == "ignoredMusic")
                    dialog->reject();
            });
            change();
        } else {
            connect(&app, &App::queryFinished, this, &ChartView::playlistReceived);
            chooseMarket();
        }
    }

    ~ChartView() override { cancel(); }

protected:
    void hideEvent(QHideEvent *event) override {
        cancel();
        updateButtons();
        QWidget::hideEvent(event);
    }

private:
    QDialog *dialog;
    App &app;
    Store &store;
    const QString profile;
    std::unique_ptr<QNetworkAccessManager> manager;
    const std::optional<Seed> seed;
    QList<Entry> suggested;
    QList<Entry> available;
    Edition lookup;
    QString recording;
    QNetworkReply *reply = nullptr;
    quint64 query = 0;
    QTimer timeout;
    QElapsedTimer elapsed;
    QList<Cached> cache;
    QHash<QString, qint64> retry;
    QByteArray payload;
    QFutureWatcher<Snapshot> *worker = nullptr;
    QComboBox *provider = nullptr;
    QComboBox *market = nullptr;
    QComboBox *edition = nullptr;
    QLabel *description;
    QCheckBox *consent;
    QTreeWidget *table;
    QLabel *status;
    QPushButton *search;
    QPushButton *load;
    QList<Edition> choices;

    void invalidate() {
        if (dialog)
            return dialog->reject();
        cache.clear();
        chooseMarket();
        if (manager)
            manager->clearConnectionCache();
    }

    void setupProviders(QVBoxLayout *layout) {
        auto *form = new QFormLayout;
        form->setRowWrapPolicy(QFormLayout::WrapLongRows);
        form->setFieldGrowthPolicy(QFormLayout::AllNonFixedFieldsGrow);
        layout->addLayout(form);
        provider = choice("chartProvider", tr("&Source"), form);
        market = choice("chartMarket", tr("&Market"), form);
        edition = choice("chartEdition", tr("&Chart"), form);
        provider->addItem(tr("YouTube Music"), int(Provider::YouTube));
        provider->addItem(tr("Spotify"), int(Provider::Spotify));
        provider->addItem(tr("Apple Music"), int(Provider::Apple));
        provider->addItem(tr("Amazon Music"), int(Provider::Amazon));
        const auto saved = preferences()["provider"].toString();
        for (int i = 0; i < provider->count(); ++i)
            if (providerKey(Provider(provider->itemData(i).toInt())) == saved)
                provider->setCurrentIndex(i);

        connect(provider, &QComboBox::currentIndexChanged, this, &ChartView::chooseMarket);
        connect(market, &QComboBox::currentIndexChanged, this, &ChartView::chooseEdition);
        connect(edition, &QComboBox::currentIndexChanged, this, &ChartView::change);
    }

    QComboBox *choice(const QString &name, const QString &label, QFormLayout *form) {
        auto *box = new QComboBox;
        box->setObjectName(name);
        box->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        box->setMinimumContentsLength(12);
        form->addRow(label, box);
        return box;
    }

    QLabel *note(QVBoxLayout *layout) {
        auto *label = new QLabel;
        label->setTextFormat(Qt::PlainText);
        label->setWordWrap(true);
        label->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
        layout->addWidget(label);
        return label;
    }

    QVariantMap preferences() const { return store.setting(setting).toMap(); }
    Provider source() const { return Provider(provider->currentData().toInt()); }
    const Edition &selected() const { return seed ? lookup : choices.at(edition->currentIndex()); }
    bool current() const {
        return isVisible() && profile == store.profileId() && !store.setting("incognito").toBool();
    }

    void remember() {
        auto values = preferences();
        const auto key = providerKey(source());
        values["provider"] = key;
        values[key] = QVariantMap{{"market", market->currentData()}, {"edition", edition->currentData()}};
        store.setSetting(setting, values);
    }

    void chooseMarket() {
        const QSignalBlocker block(market);
        market->clear();
        const auto regions = markets(source());
        for (const auto &code : regions)
            market->addItem(code == "GLOBAL" ? tr("Global") : code, code);
        const auto saved = preferences()[providerKey(source())].toMap()["market"].toString();
        for (const auto &code :
             {saved, store.setting("country", "US").toString().toUpper(), QString("GLOBAL"), QString("US")}) {
            if (regions.contains(code)) {
                market->setCurrentIndex(regions.indexOf(code));
                break;
            }
        }
        market->setEnabled(regions.size() > 1);
        chooseEdition();
    }

    void chooseEdition() {
        const QSignalBlocker block(edition);
        edition->clear();
        choices = editions(source(), market->currentData().toString());
        const auto saved = preferences()[providerKey(source())].toMap()["edition"].toString();
        for (const auto &choice : std::as_const(choices))
            edition->addItem(choice.label,
                             choice.feed == Feed::Playlist ? choice.code : choice.url.toString());
        const auto index = edition->findData(saved);
        if (index >= 0)
            edition->setCurrentIndex(index);
        edition->setEnabled(choices.size() > 1);
        change();
    }

    void change() {
        reset();
        const QSignalBlocker block(consent);
        consent->setChecked(false);
        const auto &choice = selected();
        const bool local = choice.feed == Feed::Playlist;
        consent->setVisible(!local);
        if (seed) {
            description->setText(tr("Send this artist and title to labs.api.listenbrainz.org. If the "
                                    "recording matches, Videre requests similar songs using its public "
                                    "recording ID. Searching sends a selected song to your Music instance."));
        } else
            description->setText(
                local ? tr("Open this public YouTube Music playlist through your Music instance.")
                      : tr("Load public chart metadata from %1. Searching sends only the selected "
                           "title and artist to your Music instance.")
                            .arg(choice.url.host()));
        if (store.setting("incognito").toBool())
            status->setText(tr("Music charts are off in incognito mode."));
        else if (!profileProxy(store))
            status->setText(tr("Check the proxy settings before continuing."));
        updateButtons();
    }

    void updateButtons() {
        const bool local = selected().feed == Feed::Playlist;
        const bool busy = query || reply || worker;
        const bool enabled = profile == store.profileId() && !store.setting("incognito").toBool() &&
                             profileProxy(store) && (local || consent->isChecked());
        load->setEnabled(enabled && !busy);
        load->setText(busy                         ? tr("Loading…")
                      : local                      ? tr("Open chart")
                      : table->topLevelItemCount() ? tr("Refresh")
                      : seed                       ? tr("Find songs")
                                                   : tr("Load chart"));
        search->setEnabled(enabled && !busy && table->currentItem());
    }

    void findSong() {
        auto *row = table->currentItem();
        if (!current() || !consent->isChecked() || !row || !search->isEnabled())
            return;
        MediaItem item;
        item.title = row->text(1) + " " + row->text(2);
        item.extra.insert("music", true);
        app.navigate(Page::Search, item);
        if (dialog)
            dialog->accept();
    }

    void cancel() {
        timeout.stop();
        if (query)
            app.cancel(std::exchange(query, 0));
        if (auto *pending = std::exchange(reply, nullptr)) {
            pending->disconnect(this);
            if (!pending->isFinished())
                pending->abort();
            pending->deleteLater();
        }
        if (auto *watch = std::exchange(worker, nullptr)) {
            watch->disconnect(this);
            watch->deleteLater();
        }
        payload.clear();
    }

    void reset() {
        cancel();
        suggested.clear();
        available.clear();
        table->clear();
        table->hide();
        search->hide();
        status->clear();
    }

    void fail(const QString &message) {
        cancel();
        status->setText(message);
        updateButtons();
    }

    void openPlaylist(MediaItem item) {
        item.kind = Kind::Playlist;
        item.isPublic = true;
        item.extra.insert("music", true);
        app.navigate(Page::Details, item);
        updateButtons();
    }

    void playlistReceived(quint64 request, const Result &result) {
        if (!query || request != query || !current())
            return;
        query = 0;
        timeout.stop();
        const auto item = MediaItem::fromJson(result.extra["playlist"].toObject());
        if (!result.error.isEmpty() || item.id != selected().code || item.kind != Kind::Playlist ||
            !item.isPublic || item.authorId != publisher || restrictedPlaybackOrigin(item)) {
            fail(tr("Your Music instance could not confirm the public chart publisher."));
            return;
        }
        openPlaylist(item);
    }

    void request() {
        if (!current() || !load->isEnabled())
            return;
        const auto proxy = profileProxy(store);
        if (!proxy)
            return;
        const auto choice = selected();
        if (choice.feed != Feed::Playlist && !consent->isChecked())
            return;
        const bool refresh = table->topLevelItemCount() > 0;
        reset();
        if (seed)
            recording.clear();
        else
            remember();
        if (!current())
            return;
        if (choice.feed == Feed::Playlist) {
            if (choice.verifyPublisher) {
                Query check;
                check.type = QueryType::Playlist;
                check.id = choice.code;
                check.options.insert("music", true);
                query = app.query(check);
                updateButtons();
                timeout.start(requestTimeoutMs);
            } else {
                MediaItem playlist;
                playlist.id = choice.code;
                playlist.title = market->currentText() + " · " + choice.label;
                openPlaylist(playlist);
            }
            return;
        }
        const auto now = elapsed.elapsed();
        cache.removeIf([&](const Cached &saved) {
            return saved.expires <= now || (refresh && saved.url == choice.url);
        });
        for (const auto &saved : std::as_const(cache)) {
            if (saved.url == choice.url) {
                showChart(saved.chart);
                return;
            }
        }
        fetch();
    }

    void fetch() {
        if (!current() || !consent->isChecked())
            return;
        const auto proxy = profileProxy(store);
        if (!proxy) {
            fail(tr("Check your proxy settings."));
            return;
        }
        const auto &choice = selected();
        if (retry.value(choice.url.host()) > elapsed.elapsed()) {
            fail(tr("This source is limiting requests. Try again later."));
            return;
        }
        if (!manager)
            manager = std::make_unique<QNetworkAccessManager>();
        manager->setProxy(*proxy);
        QNetworkRequest request(recording.isEmpty()
                                    ? choice.url
                                    : QUrl("https://labs.api.listenbrainz.org/similar-recordings/json"));
        request.setRawHeader("Accept", charts::accept(choice.feed));
        request.setRawHeader("User-Agent", "Videre/" VIDERE_VERSION);
        request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
        request.setAttribute(QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::Manual);
        request.setAttribute(QNetworkRequest::CookieSaveControlAttribute, QNetworkRequest::Manual);
        request.setAttribute(QNetworkRequest::AuthenticationReuseAttribute, QNetworkRequest::Manual);
        request.setAttribute(QNetworkRequest::CacheSaveControlAttribute, false);
        request.setTransferTimeout(requestTimeoutMs);
        if (recording.isEmpty()) {
            reply = manager->get(request);
        } else {
            const auto body = recommendationBody(recording);
            if (body.isEmpty()) {
                fail(tr("No matching public recording was found."));
                return;
            }
            request.setRawHeader("Content-Type", "application/json; charset=utf-8");
            reply = manager->post(request, body);
        }
        reply->setReadBufferSize(64 * 1024);
        connect(reply, &QNetworkReply::readyRead, this, &ChartView::read);
        connect(reply, &QNetworkReply::finished, this, &ChartView::finish);
        timeout.start(requestTimeoutMs);
        updateButtons();
    }

    void read() {
        if (!reply)
            return;
        const auto limit = byteLimit(selected().feed);
        const auto remaining = limit - payload.size();
        if (reply->header(QNetworkRequest::ContentLengthHeader).toLongLong() > limit ||
            reply->bytesAvailable() > remaining) {
            fail(tr("The response exceeds its metadata size limit."));
            return;
        }
        payload.append(reply->read(remaining + 1));
        if (payload.size() > limit)
            fail(tr("The response exceeds its metadata size limit."));
    }

    void finish() {
        read();
        if (!reply)
            return;
        timeout.stop();
        const auto choice = selected();
        const auto code = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const auto mime = reply->rawHeader("Content-Type").split(';').first().trimmed().toLower();
        if (code == 429) {
            bool ok;
            const auto seconds = reply->rawHeader("Retry-After").toLongLong(&ok);
            retry.insert(choice.url.host(),
                         elapsed.elapsed() + 1000 * std::clamp<qint64>(ok ? seconds : 60, 1, 86400));
            fail(tr("This source is limiting requests. Try again later."));
            return;
        }
        if (code != 200 || reply->error() != QNetworkReply::NoError ||
            (mime != charts::accept(choice.feed).split(',').first() &&
             !(choice.feed == Feed::Store && mime == "text/javascript"))) {
            fail(tr("Could not read the public metadata. Check your connection and try again."));
            return;
        }
        std::exchange(reply, nullptr)->deleteLater();
        if (seed && recording.isEmpty()) {
            recording = exactRecording(*seed, std::exchange(payload, {}));
            if (recording.isEmpty()) {
                fail(tr("No matching public recording was found."));
                return;
            }
            fetch();
            return;
        }
        worker = new QFutureWatcher<Snapshot>(this);
        connect(worker, &QFutureWatcher<Snapshot>::finished, this, [this, choice] {
            const auto chart = worker->future().takeResult();
            std::exchange(worker, nullptr)->deleteLater();
            if (!current() || !consent->isChecked())
                return;
            if (chart.rows.isEmpty()) {
                fail(seed ? tr("No new similar songs were found.")
                          : tr("The source did not return a usable ranking for this chart."));
                return;
            }
            if (seed) {
                suggested = chart.rows;
                updateSuggestions(false);
                return;
            }
            if (choice.feed != Feed::Top50 || chart.rows.size() == maxEntries) {
                if (cache.size() == cacheEntries)
                    cache.removeFirst();
                cache.append(Cached{choice.url, chart, elapsed.elapsed() + cacheLifetimeMs});
            }
            showChart(chart);
        });
        worker->setFuture(
            QtConcurrent::run([choice, source = seed, id = recording, bytes = std::exchange(payload, {})] {
                return source ? suggestions(*source, id, bytes) : parse(choice, bytes);
            }));
    }

    void updateSuggestions(bool refresh) {
        if (suggested.isEmpty() || !current() || !consent->isChecked())
            return;
        const auto rows = outsideQueue(suggested, app.queue());
        if (refresh && rows == available)
            return;
        available = rows;
        showChart(
            {available, available.isEmpty() ? tr("All suggested songs are already queued.") : QString()},
            refresh);
    }

    void showChart(const Snapshot &chart, bool refresh = false) {
        const auto *old = table->currentItem();
        const auto title = old ? old->text(1) : QString();
        const auto artist = old ? old->text(2) : QString();
        table->clear();
        QTreeWidgetItem *selection = nullptr;
        for (const auto &entry : chart.rows) {
            auto *row = new QTreeWidgetItem(table, {QString::number(entry.rank), entry.title, entry.artist});
            if (entry.title == title && entry.artist == artist)
                selection = row;
        }
        table->setVisible(!chart.rows.isEmpty());
        search->setVisible(!chart.rows.isEmpty());
        status->setText(chart.note);
        table->setCurrentItem(refresh ? selection : table->topLevelItem(0));
        updateButtons();
        if (!refresh && !chart.rows.isEmpty())
            table->setFocus();
    }
};
}

QWidget *page(App &app, std::unique_ptr<QNetworkAccessManager> network) {
    return new ChartView(app, std::move(network));
}

QDialog *similar(App &app, QMainWindow &window, const MediaItem &item,
                 std::unique_ptr<QNetworkAccessManager> network) {
    auto seed = seedFor(app, item);
    if (!seed) {
        app.notice(QObject::tr("Choose an eligible public song to find similar recordings."));
        return nullptr;
    }
    for (auto *other : window.findChildren<QDialog *>("similarSongs", Qt::FindDirectChildrenOnly))
        other->reject();
    auto *dialog = new QDialog(&window);
    dialog->setWindowTitle(QObject::tr("Similar songs"));
    dialog->setObjectName("similarSongs");
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    auto *layout = new QVBoxLayout(dialog);
    layout->addWidget(new ChartView(app, std::move(network), dialog, std::move(seed)));
    auto size = dialog->screen()->availableGeometry().size();
    size.rheight() -= dialog->style()->pixelMetric(QStyle::PM_TitleBarHeight);
    dialog->resize(QSize(650, 520).boundedTo(size));
    dialog->show();
    return dialog;
}

}

namespace videre {

QWidget *createMusicCharts(App &app) {
    return charts::page(app, {});
}

void installCharts(App &app, QMainWindow &window) {
    QObject::connect(&PlaybackSources::forApp(app), &PlaybackSources::similarSongsRequested, &window,
                     [&app, &window](const MediaItem &item) { charts::similar(app, window, item, {}); });
}

}
