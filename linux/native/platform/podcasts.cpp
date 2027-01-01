#include "podcasts.h"
#include "core/app.h"
#include "core/sources.h"
#include "desktop/TouchScroll.h"
#include "desktop_services.h"
#include "podcast_request.h"
#include "podcast_store.h"

#include <QAction>
#include <QCheckBox>
#include <QComboBox>
#include <QCryptographicHash>
#include <QDeadlineTimer>
#include <QDialogButtonBox>
#include <QDir>
#include <QFileDialog>
#include <QFutureWatcher>
#include <QInputDialog>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QMenu>
#include <QMessageBox>
#include <QPlainTextEdit>
#include <QPointer>
#include <QProgressDialog>
#include <QPushButton>
#include <QSaveFile>
#include <QScroller>
#include <QSplitter>
#include <QTimer>
#include <QUrlQuery>
#include <QVBoxLayout>
#include <QtConcurrentRun>
#include <algorithm>

namespace videre {
namespace {

using namespace podcasts;

QString showId(const QUrl &url) {
    return QString::fromLatin1(QCryptographicHash::hash(url.toEncoded(), QCryptographicHash::Sha256).toHex());
}

QString timeLabel(qint64 seconds) {
    return QString("%1:%2").arg(seconds / 60).arg(seconds % 60, 2, 10, QChar('0'));
}

class PodcastsPage final : public QWidget {
    Q_OBJECT

public:
    PodcastsPage(App &app, QWidget *parent, std::function<void(const QString &)> disableDownloads)
        : QWidget(parent), app_(app), store_(app.store()), disableDownloads_(std::move(disableDownloads)) {
        setObjectName("podcastsPage");
        auto *layout = new QVBoxLayout(this);
        auto *bar = new QHBoxLayout;
        title_ = new QLabel(tr("Podcasts"));
        title_->setObjectName("pageTitle");
        QFont titleFont = title_->font();
        titleFont.setBold(true);
        if (titleFont.pointSizeF() > 0)
            titleFont.setPointSizeF(titleFont.pointSizeF() * 1.5);
        else if (titleFont.pixelSize() > 0)
            titleFont.setPixelSize(qRound(titleFont.pixelSize() * 1.5));
        title_->setFont(titleFont);
        bar->addWidget(title_);
        bar->addStretch();
        add_ = new QPushButton(tr("Add feed"));
        add_->setObjectName("addPodcast");
        bar->addWidget(add_);
        connect(add_, &QPushButton::clicked, this, [this] { addShow(); });
        auto *menu = new QMenu(this);
        searchAction_ = menu->addAction(tr("Find a podcast…"), this, [this] { searchDirectory(); });
        importAction_ = menu->addAction(tr("Import OPML…"), this, [this] { importOpml(); });
        menu->addAction(tr("Export OPML…"), this, [this] { exportOpml(); });
        refreshAll_ = menu->addAction(tr("Refresh all"), this, [this] { start(shows_); });
        notifications_ = menu->addAction(tr("Notify about new episodes"));
        notifications_->setCheckable(true);
        connect(notifications_, &QAction::triggered, this,
                [this](bool on) { store_.setSetting("podcastNotifications", on); });
        auto *manage = new QPushButton(tr("Manage"));
        manage->setObjectName("managePodcasts");
        manage->setMenu(menu);
        bar->addWidget(manage);
        cancel_ = new QPushButton(tr("Cancel"));
        bar->addWidget(cancel_);
        connect(cancel_, &QPushButton::clicked, this, [this] {
            const auto now = QDateTime::currentDateTimeUtc();
            for (const auto &item : std::as_const(pending_))
                if (item.due(now) && !cache_->deferRefresh(item, now, PodcastStore::RefreshResult::Cancelled))
                    scheduleFailed_ = true;
            cancelBatch();
            status_->setText(tr("Refresh cancelled."));
            reload();
        });
        layout->addLayout(bar);
        status_ = new QLabel;
        status_->setObjectName("podcastStatus");
        status_->setWordWrap(true);
        status_->setTextFormat(Qt::PlainText);
        layout->addWidget(status_);

        empty_ = new QWidget;
        empty_->setObjectName("podcastEmpty");
        auto *welcome = new QVBoxLayout(empty_);
        welcome->addStretch();
        auto *heading = new QLabel(tr("Follow your first show"));
        heading->setFont(titleFont);
        heading->setAlignment(Qt::AlignCenter);
        welcome->addWidget(heading);
        auto *help = new QLabel(tr("Choose Add feed to paste a publisher’s RSS or Atom link "
                                   "with playable audio or video."));
        help->setObjectName("muted");
        help->setWordWrap(true);
        help->setAlignment(Qt::AlignCenter);
        welcome->addWidget(help);
        auto *shortcuts = new QHBoxLayout;
        shortcuts->addStretch();
        for (auto *action : {searchAction_, importAction_}) {
            auto *button = new QPushButton(action->text());
            connect(button, &QPushButton::clicked, action, &QAction::trigger);
            connect(action, &QAction::enabledChanged, button, &QPushButton::setEnabled);
            shortcuts->addWidget(button);
        }
        shortcuts->addStretch();
        welcome->addLayout(shortcuts);
        welcome->addStretch();
        layout->addWidget(empty_, 1);

        splitter_ = new QSplitter;
        splitter_->setChildrenCollapsible(false);
        showsList_ = new QListWidget;
        showsList_->setVerticalScrollMode(QAbstractItemView::ScrollPerPixel);
        enableTouchScroll(showsList_);
        showsList_->setObjectName("podcastShows");
        showsList_->setAccessibleName(tr("Subscribed podcasts"));
        showsList_->setSpacing(3);
        splitter_->addWidget(showsList_);
        auto *detail = new QWidget;
        auto *pane = new QVBoxLayout(detail);
        pane->setContentsMargins(0, 0, 0, 0);
        auto *showActions = new QHBoxLayout;
        refresh_ = new QPushButton(tr("Refresh"));
        refresh_->setObjectName("refreshPodcast");
        showActions->addWidget(refresh_);
        connect(refresh_, &QPushButton::clicked, this, [this] {
            if (currentShow())
                start({*currentShow()});
        });
        frequency_ = new QComboBox;
        frequency_->setAccessibleName(tr("Automatic refresh interval"));
        frequency_->setToolTip(tr("Check for new episodes while Videre is running"));
        frequency_->addItem(tr("Manual only"), 0);
        for (int minutes : refreshIntervals)
            frequency_->addItem(
                minutes < 60 ? tr("Every %1 min").arg(minutes) : tr("Every %1 h").arg(minutes / 60), minutes);
        connect(frequency_, &QComboBox::activated, this, [this](int) {
            if (!currentShow())
                return;
            const int current = frequency_->currentData().toInt();
            if (current == currentShow()->refreshMinutes)
                return;
            if (!cache_->setRefresh(currentShow()->url, current)) {
                frequency_->setCurrentIndex(frequency_->findData(currentShow()->refreshMinutes));
                status_->setText(tr("Could not save the refresh interval."));
                return;
            }
            auto &show = shows_[showsList_->currentRow()];
            show.refreshMinutes = current;
            show.retryAfter = {};
            show.refreshFailures = 0;
            schedule();
        });
        showActions->addWidget(frequency_);
        showActions->addStretch();
        unsubscribe_ = new QPushButton(tr("Unsubscribe"));
        unsubscribe_->setObjectName("unsubscribePodcast");
        showActions->addWidget(unsubscribe_);
        connect(unsubscribe_, &QPushButton::clicked, this, [this] { unsubscribe(); });
        pane->addLayout(showActions);
        downloadLatest_ = new QCheckBox(tr("Download the newest episode on refresh"));
        downloadLatest_->setObjectName("downloadLatestPodcast");
        downloadLatest_->setToolTip(tr("Only new releases with a publication date are downloaded. "
                                       "Turning this off pauses pending automatic downloads for this show."));
        connect(downloadLatest_, &QCheckBox::clicked, this, [this](bool enabled) {
            if (!currentShow())
                return;
            auto &show = shows_[showsList_->currentRow()];
            if (!cache_->setDownloadLatest(show.url, enabled)) {
                downloadLatest_->setChecked(show.downloadLatest);
                status_->setText(tr("Could not save this podcast’s download preference."));
                return;
            }
            show.downloadLatest = enabled;
            if (!enabled && disableDownloads_)
                disableDownloads_(showId(show.url));
        });
        pane->addWidget(downloadLatest_);
        search_ = new QLineEdit;
        search_->setClearButtonEnabled(true);
        search_->setPlaceholderText(tr("Filter episodes by title or notes"));
        search_->setAccessibleName(tr("Filter episodes"));
        pane->addWidget(search_);
        episodesList_ = new QListWidget;
        episodesList_->setVerticalScrollMode(QAbstractItemView::ScrollPerPixel);
        enableTouchScroll(episodesList_);
        episodesList_->setObjectName("podcastEpisodes");
        episodesList_->setAccessibleName(tr("Episodes"));
        episodesList_->setUniformItemSizes(true);
        episodesList_->setSpacing(2);
        pane->addWidget(episodesList_, 3);
        notes_ = new QPlainTextEdit;
        enableTouchScroll(notes_);
        notes_->setReadOnly(true);
        notes_->setAccessibleName(tr("Episode notes"));
        pane->addWidget(notes_, 1);
        auto *actions = new QHBoxLayout;
        play_ = new QPushButton(tr("Play"));
        play_->setObjectName("playPodcast");
        queue_ = new QPushButton(tr("Queue"));
        queue_->setObjectName("queuePodcast");
        download_ = new QPushButton(tr("Download"));
        download_->setObjectName("downloadPodcast");
        transcript_ = new QPushButton(tr("Transcript"));
        for (auto *button : {play_, queue_, download_, transcript_})
            actions->addWidget(button);
        pane->addLayout(actions);
        splitter_->addWidget(detail);
        splitter_->setStretchFactor(1, 1);
        splitter_->setSizes({240, 600});
        layout->addWidget(splitter_, 1);
        connect(showsList_, &QListWidget::currentRowChanged, this, [this] {
            QSignalBlocker block(search_);
            search_->clear();
            selectShow();
        });
        connect(episodesList_, &QListWidget::currentRowChanged, this, [this] { selectEpisode(); });
        connect(search_, &QLineEdit::textChanged, this, [this] { filter(); });
        connect(episodesList_, &QListWidget::itemActivated, this, [this] {
            if (QScroller::scroller(episodesList_->viewport())->state() == QScroller::Inactive)
                play(false);
        });
        connect(play_, &QPushButton::clicked, this, [this] { play(false); });
        connect(queue_, &QPushButton::clicked, this, [this] { play(true); });
        connect(download_, &QPushButton::clicked, this, [this] {
            if (episode() && currentShow())
                emit app_.downloadRequested(toItem(*episode(), currentShow()->title));
        });
        connect(transcript_, &QPushButton::clicked, this, [this] { transcript(); });
        timer_.setSingleShot(true);
        timer_.setTimerType(Qt::PreciseTimer);
        connect(&timer_, &QTimer::timeout, this, [this] { refreshDue(); });
        connect(&store_, &Store::profileAboutToChange, this, [this] {
            cancelBatch();
            timer_.stop();
            cache_.reset();
            shows_.clear();
            episodes_.clear();
            showsList_->clear();
            episodesList_->clear();
            search_->clear();
            notes_->clear();
            status_->clear();
        });
        connect(&store_, &Store::profileChanged, this, [this] { openProfile(); });
        connect(&store_, &Store::settingChanged, this, [this](const QString &key) {
            if (key.startsWith("network/proxy") || key == "incognito") {
                if (batch_) {
                    cancelBatch();
                    status_->setText(tr("Refresh stopped because network or privacy settings changed."));
                    reload();
                } else
                    schedule();
            } else if (key == "podcastNotifications")
                notifications_->setChecked(store_.setting(key).toBool());
            if (key == "incognito") {
                if (disableDownloads_ && store_.setting(key).toBool())
                    disableDownloads_({});
                setBusy();
            }
            if (key == "incognito" || key == "resumePlayback" || key == "rememberHistory")
                selectEpisode();
        });
        connect(&store_, &Store::collectionChanged, this, [this](const QString &name) {
            if (name == "downloads")
                QMetaObject::invokeMethod(this, [this] { updateDownload(playbackItem()); }, Qt::QueuedConnection);
        });
        openProfile();
    }

    Q_INVOKABLE void setSubscriptionsView(bool enabled) {
        title_->setText(enabled ? tr("RSS feeds") : tr("Podcasts"));
    }

protected:
    void showEvent(QShowEvent *event) override {
        QWidget::showEvent(event);
        if (!cache_)
            openProfile();
        else
            selectEpisode();
    }

private:
    const Subscription *currentShow() const {
        const int row = showsList_->currentRow();
        return row >= 0 && row < shows_.size() ? &shows_[row] : nullptr;
    }

    const Episode *episode() const {
        const int row = episodesList_->currentRow();
        return row >= 0 && row < episodes_.size() ? &episodes_[row] : nullptr;
    }

    void openProfile() {
        scheduleFailed_ = false;
        if (!isVisible() && !QDir(store_.profileDir()).exists("podcasts.sqlite3"))
            return;
        cache_ = std::make_unique<PodcastStore>(store_.profileDir());
        notifications_->setChecked(store_.setting("podcastNotifications", false).toBool());
        reload();
    }

    void reload(QUrl selected = {}) {
        if (!cache_)
            return;
        const auto previous = currentShow() ? currentShow()->url : QUrl();
        if (selected.isEmpty())
            selected = previous;
        int row = 0;
        {
            QSignalBlocker block(showsList_);
            showsList_->clear();
            shows_ = cache_->subscriptions();
            for (const auto &entry : std::as_const(shows_)) {
                if (entry.url == selected)
                    row = showsList_->count();
                const auto label = entry.author.isEmpty() ? entry.title : entry.title + "\n" + entry.author;
                showsList_->addItem(label);
            }
            showsList_->setCurrentRow(row);
        }
        if (!cache_->ready())
            status_->setText(tr("Could not open this profile’s podcast library."));
        empty_->setVisible(shows_.isEmpty());
        splitter_->setVisible(!shows_.isEmpty());
        if (!currentShow() || currentShow()->url != previous) {
            const QSignalBlocker block(search_);
            search_->clear();
        }
        selectShow();
        schedule();
    }

    void selectShow() {
        QString previous = episode() ? episode()->id : QString();
        const auto *selected = currentShow();
        episodes_ = selected ? cache_->episodes(selected->url) : QList<Episode>();
        frequency_->setCurrentIndex(selected ? frequency_->findData(selected->refreshMinutes) : -1);
        downloadLatest_->setChecked(selected && selected->downloadLatest);
        int row = 0;
        {
            QSignalBlocker block(episodesList_);
            episodesList_->clear();
            for (const auto &item : std::as_const(episodes_)) {
                if (item.id == previous)
                    row = episodesList_->count();
                QStringList info;
                if (item.published.isValid())
                    info << QLocale().toString(item.published.toLocalTime().date(), QLocale::ShortFormat);
                if (item.seconds)
                    info << timeLabel(item.seconds);
                info << (item.mime.startsWith("video/") ? tr("Video") : tr("Audio"));
                episodesList_->addItem(item.title + "\n" + info.join("  ·  "));
            }
            episodesList_->setCurrentRow(row);
            filter();
        }
        selectEpisode();
        setBusy();
    }

    void filter() {
        const QString term = search_->text().trimmed();
        int first = -1;
        for (int row = 0; row < episodes_.size(); ++row) {
            const auto &item = episodes_.at(row);
            const bool match = item.title.contains(term, Qt::CaseInsensitive) ||
                               item.description.contains(term, Qt::CaseInsensitive);
            episodesList_->item(row)->setHidden(!match);
            if (match && first < 0)
                first = row;
        }
        if (!episodesList_->currentItem() || episodesList_->currentItem()->isHidden())
            episodesList_->setCurrentRow(first);
    }

    std::optional<MediaItem> playbackItem() const {
        if (!episode() || !currentShow())
            return {};
        auto item = toItem(*episode(), currentShow()->title);
        const auto &lookup = PlaybackSources::forApp(app_).download;
        if (!lookup)
            return item;
        auto saved = lookup(item);
        if (!saved || saved->kind != Kind::Episode || saved->id != item.id ||
            saved->isAudio() != item.isAudio() || !saved->extra.value("downloaded").toBool() ||
            !saved->url.isLocalFile())
            return item;
        saved->description = item.description;
        return saved;
    }

    void updateDownload(const std::optional<MediaItem> &item) {
        const bool offline = item && item->extra.value("downloaded").toBool();
        download_->setEnabled(item && !offline);
        download_->setText(offline ? tr("Downloaded") : tr("Download"));
    }

    void selectEpisode() {
        const auto *selected = episode();
        const auto item = playbackItem();
        play_->setEnabled(item.has_value());
        queue_->setEnabled(item.has_value());
        updateDownload(item);
        transcript_->setEnabled(selected && !selected->transcripts.isEmpty());
        qint64 resume = item && !store_.setting("incognito", false).toBool() &&
                                store_.setting("rememberHistory", true).toBool() &&
                                store_.setting("resumePlayback", true).toBool()
                            ? store_.progress(*item)
                            : 0;
        if (item && item->durationMs > 0 && resume >= item->durationMs)
            resume = 0;
        play_->setText(resume > 0 ? tr("Resume %1").arg(timeLabel(resume / 1000)) : tr("Play"));
        notes_->setPlainText(selected        ? selected->description
                             : currentShow() ? currentShow()->description
                                             : QString());
    }

    void play(bool queued) {
        const auto item = playbackItem();
        updateDownload(item);
        if (!item)
            return;
        if (queued)
            app_.enqueue(*item);
        else
            app_.play(*item);
    }

    void setBusy() {
        const bool available = cache_ && cache_->ready() && !batch_;
        add_->setEnabled(available);
        importAction_->setEnabled(available);
        searchAction_->setEnabled(available);
        refreshAll_->setEnabled(available && !shows_.isEmpty());
        refresh_->setEnabled(available && currentShow());
        frequency_->setEnabled(available && currentShow());
        downloadLatest_->setEnabled(available && currentShow() && !store_.setting("incognito", false).toBool());
        unsubscribe_->setEnabled(available && currentShow());
        cancel_->setVisible(batch_ != nullptr);
    }

    std::optional<QNetworkProxy> proxy() {
        const auto value = podcastProxy(store_);
        if (!value)
            status_->setText(tr("Check the proxy settings before contacting publishers."));
        return value;
    }

    void schedule() {
        timer_.stop();
        if (!cache_ || batch_ || dialogs_ || scheduleFailed_ || store_.setting("incognito", false).toBool())
            return;
        const auto now = QDateTime::currentDateTimeUtc();
        qint64 delay = -1;
        for (const auto &item : std::as_const(shows_)) {
            const auto next = item.nextRefreshAt();
            if (!next.isValid())
                continue;
            const auto due = now.msecsTo(next);
            if (delay < 0 || due < delay)
                delay = qMax<qint64>(0, due);
        }
        if (delay >= 0)
            timer_.start(int(qMin<qint64>(delay, refreshIntervals.back() * 60000)));
    }

    void refreshDue() {
        if (store_.setting("incognito", false).toBool())
            return;
        const auto now = QDateTime::currentDateTimeUtc();
        QList<Subscription> due;
        for (const auto &item : std::as_const(shows_))
            if (item.due(now))
                due.append(item);
        if (!due.isEmpty())
            start(due, true);
        else
            schedule();
    }

    void cancelBatch() {
        delete batch_;
        batch_ = nullptr;
        pending_.clear();
        setBusy();
    }

    void start(const QList<Subscription> &shows, bool automatic = false) {
        if (!cache_ || batch_ || shows.isEmpty())
            return;
        const auto network = proxy();
        if (!network)
            return;
        proxy_ = *network;
        scheduleFailed_ = false;
        timer_.stop();
        batch_ = new QObject(this);
        automatic_ = automatic;
        pending_ = shows;
        target_ = !automatic && shows.size() == 1 ? shows.first().url : QUrl();
        failed_ = 0;
        saved_ = 0;
        setBusy();
        next();
    }

    void next() {
        if (pending_.isEmpty()) {
            batch_->deleteLater();
            batch_ = nullptr;
            if (scheduleFailed_)
                status_->setText(tr("Automatic updates paused. Refresh manually after checking storage."));
            else if (failed_ && saved_ + failed_ > 1)
                status_->setText(tr("Updated %1 feeds. %2 could not be loaded.").arg(saved_).arg(failed_));
            else if (!failed_)
                status_->setText(saved_ == 1 ? tr("Podcast updated.") : tr("Updated %1 feeds.").arg(saved_));
            reload(target_);
            if (!target_.isEmpty() && saved_ == 1 && !scheduleFailed_ && episodes_.isEmpty())
                status_->setText(tr("Feed saved. This show has no playable audio or video episodes yet."));
            return;
        }
        const auto item = pending_.constFirst();
        status_->setText(tr("Checking %1…").arg(item.title.isEmpty() ? item.url.host() : item.title));
        fetch(batch_, proxy_, item.url, "application/rss+xml, application/atom+xml, application/xml, text/xml",
              [this, item](Response response) {
                  if (!response.error.isEmpty()) {
                      complete(item, {{}, {}, response.error});
                      return;
                  }
                  auto *watcher = new QFutureWatcher<Feed>(batch_);
                  connect(watcher, &QFutureWatcher<Feed>::finished, batch_, [this, watcher, item] {
                      watcher->deleteLater();
                      complete(item, watcher->result());
                  });
                  watcher->setFuture(QtConcurrent::run(parseFeed, response.data, item.url, response.document));
              });
    }

    void complete(const Subscription &item, const Feed &feed) {
        pending_.removeFirst();
        QSet<QString> known;
        const bool incognito = store_.setting("incognito", false).toBool();
        const bool notify = automatic_ && !incognito && store_.setting("podcastNotifications", false).toBool();
        std::optional<MediaItem> download;
        if (item.downloadLatest && !incognito)
            download = cache_->latestDownload(feed);
        if (notify) {
            const auto episodes = cache_->episodes(item.url);
            for (const auto &old : episodes)
                known.insert(old.id);
        }
        if (cache_->save(feed)) {
            ++saved_;
            if (download && !store_.contains("downloads", *download) &&
                !store_.contains("downloadQueue", *download)) {
                download->extra.insert("automaticEpisode", true);
                download->extra.insert("podcastShowId", showId(item.url));
                QPointer<QObject> batch(batch_);
                emit app_.downloadRequested(*download);
                if (!batch || batch != batch_)
                    return;
            }
            if (notify) {
                for (const auto &episode : feed.episodes)
                    if (!known.contains(episode.id)) {
                        DesktopServices::notify(app_, Page::Podcasts, feed.show.title, episode.title);
                        break;
                    }
            }
        } else {
            ++failed_;
            status_->setText(feed.error.isEmpty() ? tr("Could not save the podcast.") : feed.error);
            if (item.nextRefreshAt().isValid() &&
                !cache_->deferRefresh(item, QDateTime::currentDateTimeUtc(), PodcastStore::RefreshResult::Failed))
                scheduleFailed_ = true;
        }
        next();
    }

    void protect(QDialog &dialog) {
        timer_.stop();
        ++dialogs_;
        connect(&dialog, &QObject::destroyed, this, [this] {
            --dialogs_;
            schedule();
        });
        connect(&store_, &Store::profileAboutToChange, &dialog, &QDialog::reject);
        connect(&store_, &Store::settingChanged, &dialog, [&dialog](const QString &key) {
            if (key.startsWith("network/proxy") || key == "incognito")
                dialog.reject();
        });
    }

    void addShow() {
        QDialog dialog(this);
        protect(dialog);
        dialog.setWindowTitle(tr("Add feed"));
        auto *layout = new QVBoxLayout(&dialog);
        auto *label = new QLabel(tr("Publisher RSS or Atom feed URL"));
        auto *address = new QLineEdit;
        label->setBuddy(address);
        layout->addWidget(label);
        layout->addWidget(address);
        auto *error = new QLabel;
        error->setObjectName("feedError");
        error->setWordWrap(true);
        error->hide();
        layout->addWidget(error);
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Ok | QDialogButtonBox::Cancel);
        buttons->button(QDialogButtonBox::Ok)->setText(tr("Subscribe"));
        layout->addWidget(buttons);
        Subscription item;
        connect(buttons, &QDialogButtonBox::accepted, &dialog, [&] {
            item.url = publisherUrl(QUrl(address->text().trimmed(), QUrl::StrictMode));
            if (item.url.isEmpty()) {
                error->setText(tr("Enter an HTTP or HTTPS publisher link without login details or a #fragment. "
                                  "Google, YouTube and FeedBurner links are unsupported."));
                error->show();
                address->setFocus();
                return;
            }
            dialog.accept();
        });
        connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
        connect(address, &QLineEdit::textChanged, error, &QLabel::hide);
        dialog.resize(480, dialog.sizeHint().height());
        if (dialog.exec())
            start({item});
    }

    void unsubscribe() {
        if (!currentShow())
            return;
        const auto url = currentShow()->url;
        QMessageBox dialog(QMessageBox::Question, tr("Unsubscribe"),
                           tr("Remove this podcast and its saved feed? Downloads will stay available."),
                           QMessageBox::Cancel | QMessageBox::Yes, this);
        protect(dialog);
        if (dialog.exec() != QMessageBox::Yes || !cache_)
            return;
        if (!cache_->unsubscribe(url)) {
            status_->setText(tr("Could not remove the subscription."));
            return;
        }
        if (disableDownloads_)
            disableDownloads_(showId(url));
        status_->setText(tr("Subscription removed."));
        reload();
    }

    void preview(const Outlines &items, bool checkAll) {
        if (!items.error.isEmpty()) {
            status_->setText(items.error);
            return;
        }
        QDialog dialog(this);
        protect(dialog);
        dialog.setWindowTitle(tr("Subscribe to podcasts"));
        dialog.resize(500, 400);
        auto *layout = new QVBoxLayout(&dialog);
        auto *label = new QLabel(tr("Choose the publishers Videre should contact."));
        label->setWordWrap(true);
        layout->addWidget(label);
        auto *list = new QListWidget;
        layout->addWidget(list);
        QSet<QUrl> seen;
        for (const auto &item : std::as_const(shows_))
            seen.insert(item.url);
        int skipped = items.rejected;
        QList<Subscription> available;
        for (const auto &entry : items.shows) {
            if (seen.contains(entry.url)) {
                ++skipped;
                continue;
            }
            seen.insert(entry.url);
            available.append(entry);
            QStringList lines;
            if (!entry.title.isEmpty())
                lines << entry.title;
            if (!entry.author.isEmpty())
                lines << entry.author;
            lines << entry.url.host();
            auto *row = new QListWidgetItem(lines.join("  ·  "), list);
            row->setCheckState(checkAll ? Qt::Checked : Qt::Unchecked);
        }
        if (available.isEmpty()) {
            status_->setText(tr("No new supported podcasts found."));
            return;
        }
        if (skipped)
            layout->addWidget(new QLabel(tr("Skipped %1 blocked or existing feeds.").arg(skipped)));
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Ok | QDialogButtonBox::Cancel);
        buttons->button(QDialogButtonBox::Ok)->setText(tr("Subscribe"));
        layout->addWidget(buttons);
        connect(buttons, &QDialogButtonBox::accepted, &dialog, &QDialog::accept);
        connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
        if (!dialog.exec())
            return;
        QList<Subscription> selected;
        for (int i = 0; i < list->count(); ++i)
            if (list->item(i)->checkState() == Qt::Checked)
                selected.append(available.at(i));
        start(selected);
    }

    void importOpml() {
        QFileDialog dialog(this, tr("Import podcast subscriptions"), {}, tr("OPML files (*.opml *.xml)"));
        protect(dialog);
        dialog.setFileMode(QFileDialog::ExistingFile);
        if (!dialog.exec() || dialog.selectedFiles().isEmpty())
            return;
        QFile file(dialog.selectedFiles().first());
        if (!file.open(QIODevice::ReadOnly)) {
            status_->setText(tr("Could not read the selected file."));
            return;
        }
        const auto bytes = file.read(maxOpmlBytes + 1);
        preview(parseOpml(bytes), true);
    }

    void exportOpml() {
        if (shows_.isEmpty()) {
            status_->setText(tr("There are no podcast subscriptions to export."));
            return;
        }
        QMessageBox warning(
            QMessageBox::Warning, tr("Export subscriptions"),
            tr("OPML contains the full addresses of your feeds. Keep it private if any require secret links."),
            QMessageBox::Save | QMessageBox::Cancel, this);
        protect(warning);
        if (warning.exec() != QMessageBox::Save)
            return;
        QFileDialog dialog(this, tr("Save subscriptions"), "podcasts.opml", tr("OPML (*.opml)"));
        protect(dialog);
        dialog.setAcceptMode(QFileDialog::AcceptSave);
        dialog.setDefaultSuffix("opml");
        if (!dialog.exec() || dialog.selectedFiles().isEmpty())
            return;
        const auto data = writeOpml(shows_);
        QSaveFile file(dialog.selectedFiles().first());
        if (!file.open(QIODevice::WriteOnly) || !file.setPermissions(QFile::ReadOwner | QFile::WriteOwner) ||
            file.write(data) != data.size() || !file.commit()) {
            status_->setText(tr("Could not save the OPML file."));
            return;
        }
        status_->setText(tr("Subscriptions exported."));
    }

    void searchDirectory() {
        QInputDialog input(this);
        protect(input);
        input.setWindowTitle(tr("Find a podcast"));
        input.setLabelText(tr("Search terms will be sent to Apple Podcasts."));
        input.setOkButtonText(tr("Search"));
        if (!input.exec())
            return;
        const QString query = input.textValue().trimmed();
        if (query.isEmpty() || query.size() > 200) {
            status_->setText(tr("Enter search terms up to 200 characters."));
            return;
        }
        const auto network = proxy();
        if (!network)
            return;
        QUrl url("https://itunes.apple.com/search");
        QUrlQuery parameters;
        parameters.addQueryItem("term", query);
        parameters.addQueryItem("media", "podcast");
        parameters.addQueryItem("entity", "podcast");
        parameters.addQueryItem("limit", "25");
        url.setQuery(parameters);
        Response response;
        QProgressDialog progress(tr("Searching Apple Podcasts…"), tr("Cancel"), 0, 0, this);
        protect(progress);
        fetch(
            &progress, *network, url, "application/json",
            [&](Response result) {
                response = std::move(result);
                progress.accept();
            },
            Purpose::Directory);
        if (!progress.exec())
            return;
        if (!response.error.isEmpty()) {
            status_->setText(response.error);
            return;
        }
        Outlines results;
        const auto entries = QJsonDocument::fromJson(response.data).object().value("results").toArray();
        for (const auto &entry : entries) {
            const auto object = entry.toObject();
            Subscription item;
            item.url = publisherUrl(QUrl(object.value("feedUrl").toString(), QUrl::StrictMode));
            item.title = object.value("collectionName").toString().trimmed().left(300);
            item.author = object.value("artistName").toString().trimmed().left(300);
            if (!item.url.isEmpty() && !item.title.isEmpty())
                results.shows.append(item);
            if (results.shows.size() >= 25)
                break;
        }
        preview(results, false);
    }

    void transcript() {
        if (!episode())
            return;
        const auto network = proxy();
        if (!network)
            return;
        auto sources = episode()->transcripts;
        const auto title = episode()->title;
        const auto language = QLocale().bcp47Name().toLower();
        auto priority = [&](const Transcript &entry) {
            const auto code = entry.language.toLower().replace('_', '-');
            if (code == language)
                return 0;
            if (code.section('-', 0, 0) == language.section('-', 0, 0))
                return 1;
            return code.isEmpty() ? 2 : 3;
        };
        std::stable_sort(sources.begin(), sources.end(),
                         [&](const Transcript &a, const Transcript &b) { return priority(a) < priority(b); });
        QDeadlineTimer deadline(30000);
        QString text;
        for (const auto &source : std::as_const(sources)) {
            if (deadline.hasExpired())
                break;
            QProgressDialog progress(tr("Loading transcript…"), tr("Cancel"), 0, 0, this);
            protect(progress);
            QTimer::singleShot(int(deadline.remainingTime()), &progress, &QDialog::accept);
            fetch(
                &progress, *network, source.url, source.mime.toLatin1(),
                [&](Response response) {
                    if (!response.error.isEmpty()) {
                        progress.accept();
                        return;
                    }
                    auto *watcher = new QFutureWatcher<QString>(&progress);
                    connect(watcher, &QFutureWatcher<QString>::finished, &progress, [&, watcher] {
                        text = watcher->result();
                        progress.accept();
                    });
                    watcher->setFuture(QtConcurrent::run(transcriptText, response.data, source.mime));
                },
                Purpose::Transcript);
            if (!progress.exec())
                return;
            if (!text.isEmpty())
                break;
        }
        if (text.isEmpty()) {
            status_->setText(tr("Could not load the publisher’s transcript."));
            return;
        }
        QDialog dialog(this);
        protect(dialog);
        dialog.setWindowTitle(title);
        dialog.resize(640, 560);
        auto *layout = new QVBoxLayout(&dialog);
        auto *body = new QPlainTextEdit;
        body->setReadOnly(true);
        body->setPlainText(text);
        layout->addWidget(body);
        dialog.exec();
    }

    App &app_;
    Store &store_;
    std::function<void(const QString &)> disableDownloads_;
    std::unique_ptr<PodcastStore> cache_;
    QList<Subscription> shows_;
    QList<Episode> episodes_;
    QList<Subscription> pending_;
    QNetworkProxy proxy_;
    QTimer timer_;
    QObject *batch_ = nullptr;
    QUrl target_;
    int dialogs_ = 0;
    int saved_ = 0;
    int failed_ = 0;
    bool automatic_ = false;
    bool scheduleFailed_ = false;
    QPushButton *add_, *cancel_, *refresh_, *unsubscribe_, *play_, *queue_, *download_, *transcript_;
    QAction *importAction_, *searchAction_, *refreshAll_, *notifications_;
    QLabel *title_, *status_;
    QWidget *empty_;
    QSplitter *splitter_;
    QLineEdit *search_;
    QComboBox *frequency_;
    QCheckBox *downloadLatest_;
    QListWidget *showsList_, *episodesList_;
    QPlainTextEdit *notes_;
};

}

QWidget *createPodcastsPage(App &app, QWidget *parent, std::function<void(const QString &)> disableDownloads) {
    return new PodcastsPage(app, parent, std::move(disableDownloads));
}

}

#include "podcasts.moc"
