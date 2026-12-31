#include "Details.h"
#include "Catalog.h"
#include "AccountHistory.h"
#include "PlaylistResume.h"
#include "Subscriptions.h"
#include "core/community.h"
#include "core/durable.h"
#include "core/portable.h"
#include "core/sources.h"
#include "core/watch.h"
#include "recommendations/learning.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QHBoxLayout>
#include <QInputDialog>
#include <QJsonArray>
#include <QKeyEvent>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QMenu>
#include <QMessageBox>
#include <QPainter>
#include <QPainterPath>
#include <QPlainTextEdit>
#include <QPushButton>
#include <QRegularExpression>
#include <QResizeEvent>
#include <QScrollBar>
#include <QSet>
#include <QSignalBlocker>
#include <QStyle>
#include <QTabBar>
#include <QTabWidget>
#include <QTextBrowser>
#include <QToolButton>
#include <QUrlQuery>
#include <QUuid>
#include <QVBoxLayout>
#include <algorithm>
#include <optional>
#include <utility>

namespace videre {

namespace {

class Profiles final : public QDialog {
public:
    Profiles(Store &store, QWidget *parent) : QDialog(parent), store_(store) {
        setWindowTitle(tr("Profiles"));
        setAttribute(Qt::WA_DeleteOnClose);
        resize(450, 360);
        auto *layout = new QVBoxLayout(this);
        auto *title = new QLabel(tr("Profiles"));
        title->setObjectName("title");
        layout->addWidget(title);
        auto *hint = new QLabel(tr("Each profile keeps its own history, playlists, subscriptions and settings."));
        hint->setObjectName("muted");
        hint->setWordWrap(true);
        layout->addWidget(hint);

        list_ = new QListWidget;
        list_->setAccessibleName(tr("Profiles"));
        layout->addWidget(list_);
        error_ = new QLabel;
        error_->setWordWrap(true);
        error_->hide();
        layout->addWidget(error_);

        auto *actions = new QHBoxLayout;
        auto *add = new QPushButton(tr("Add"));
        auto *rename = new QPushButton(tr("Rename"));
        remove_ = new QPushButton(tr("Remove"));
        switch_ = new QPushButton(tr("Switch"));
        switch_->setObjectName("primary");
        switch_->setDefault(true);
        actions->addWidget(add);
        actions->addWidget(rename);
        actions->addWidget(remove_);
        actions->addStretch();
        actions->addWidget(switch_);
        layout->addLayout(actions);
        connect(list_, &QListWidget::currentRowChanged, this, [this, rename] {
            const auto id = selection();
            rename->setEnabled(!id.isEmpty());
            remove_->setEnabled(!id.isEmpty() && id != store_.profileId());
            switch_->setEnabled(remove_->isEnabled());
        });
        connect(add, &QPushButton::clicked, this, [this] { editName({}); });
        connect(rename, &QPushButton::clicked, this, [this] { editName(selection()); });
        connect(remove_, &QPushButton::clicked, this, [this] { removeSelected(); });
        connect(switch_, &QPushButton::clicked, this, [this] {
            if (store_.switchProfile(selection()))
                accept();
            else
                report(tr("Could not switch profiles."));
        });
        connect(list_, &QListWidget::itemActivated, switch_, &QPushButton::click);
        refresh(store_.profileId());
    }

private:
    QString selection() const {
        auto *item = list_->currentItem();
        return item ? item->data(Qt::UserRole).toString() : QString();
    }

    void refresh(const QString &selected) {
        error_->hide();
        list_->clear();
        const auto profiles = store_.profiles();
        for (auto it = profiles.cbegin(); it != profiles.cend(); ++it) {
            auto *item = new QListWidgetItem(it.value(), list_);
            item->setData(Qt::UserRole, it.key());
            if (it.key() == store_.profileId()) {
                item->setText(tr("%1   ·   Active").arg(it.value()));
                auto font = item->font();
                font.setBold(true);
                item->setFont(font);
            }
            if (it.key() == selected)
                list_->setCurrentItem(item);
        }
    }

    void report(const QString &message) {
        error_->setText(message);
        error_->show();
    }

    void editName(const QString &id) {
        auto *input = new QInputDialog(this);
        input->setAttribute(Qt::WA_DeleteOnClose);
        input->setWindowTitle(id.isEmpty() ? tr("New profile") : tr("Rename profile"));
        input->setLabelText(tr("Profile name"));
        input->setTextValue(store_.profiles().value(id));
        connect(input, &QInputDialog::textValueSelected, this, [this, id](const QString &value) {
            const auto name = value.trimmed();
            if (name.isEmpty())
                return report(tr("Enter a profile name."));
            if (name.size() > 128)
                return report(tr("Profile names can contain at most 128 characters."));
            const auto profiles = store_.profiles();
            for (auto it = profiles.cbegin(); it != profiles.cend(); ++it) {
                if (it.key() != id && it.value().compare(name, Qt::CaseInsensitive) == 0)
                    return report(tr("That profile name is already in use."));
            }
            if (id.isEmpty()) {
                const auto created = store_.addProfile(name);
                if (created.isEmpty())
                    return report(tr("Could not create the profile."));
                refresh(created);
            } else if (store_.renameProfile(id, name)) {
                refresh(id);
            } else {
                report(tr("Could not rename the profile."));
            }
        });
        input->open();
    }

    void removeSelected() {
        const auto id = selection();
        if (id.isEmpty() || id == store_.profileId())
            return;
        auto *confirm = new QMessageBox(QMessageBox::Warning, tr("Remove profile"),
            tr("Remove “%1”? All private profile data, including history, playlists, settings, notes, "
               "downloads and cached podcasts, will be permanently deleted.\n\n"
               "Exported files and linked local music folders will remain untouched.")
                .arg(store_.profiles().value(id)),
            QMessageBox::Yes | QMessageBox::Cancel, this);
        confirm->setTextFormat(Qt::PlainText);
        confirm->setAttribute(Qt::WA_DeleteOnClose);
        confirm->setDefaultButton(QMessageBox::Cancel);
        connect(confirm, &QDialog::finished, this, [this, id](int result) {
            if (result != QMessageBox::Yes)
                return;
            if (id == store_.profileId() || !store_.removeProfile(id))
                return report(tr("Could not remove the profile."));
            refresh(store_.profileId());
        });
        confirm->open();
    }

    Store &store_;
    QListWidget *list_;
    QLabel *error_;
    QPushButton *remove_;
    QPushButton *switch_;
};

}

QDialog *showProfiles(App &app, QWidget *parent) {
    auto *dialog = new Profiles(app.store(), parent);
    dialog->open();
    return dialog;
}

class Artwork final : public QWidget {
public:
    QSize sizeHint() const override { return preferred_; }
    QSize minimumSizeHint() const override { return {0, 0}; }

    void setPreferredSize(const QSize &size) {
        if (size != preferred_) {
            preferred_ = size;
            updateGeometry();
        }
    }

    void setImage(const QImage &image) {
        image_ = image;
        update();
    }

    void setOverride(const QImage &image) {
        if (override_.cacheKey() != image.cacheKey()) {
            override_ = image;
            update();
        }
    }

    void reset(bool channel, const QString &name) {
        override_ = {};
        channel_ = channel;
        initial_ = name.left(1).toUpper();
        setImage({});
    }

private:
    void paintEvent(QPaintEvent *) override {
        QPainter painter(this);
        painter.setRenderHints(QPainter::Antialiasing | QPainter::SmoothPixmapTransform);
        QPainterPath shape;
        if (channel_)
            shape.addEllipse(rect());
        else
            shape.addRoundedRect(rect(), 12, 12);
        painter.setClipPath(shape);
        if (height() <= 0 || width() <= 0)
            return;
        const auto &image = override_.isNull() ? image_ : override_;
        if (!image.isNull()) {
            const auto sourceSize = size().scaled(image.size(), Qt::KeepAspectRatio);
            QRect source(QPoint(), sourceSize);
            source.moveCenter(image.rect().center());
            painter.drawImage(rect(), image, source);
            return;
        }

        QLinearGradient gradient(rect().topLeft(), rect().bottomRight());
        const auto color = palette().highlight().color();
        gradient.setColorAt(0, color.lighter(125));
        gradient.setColorAt(1, color.darker(125));
        painter.fillRect(rect(), gradient);
        painter.setPen(palette().highlightedText().color());
        auto mark = font();
        mark.setBold(true);
        mark.setPixelSize(height() / 3);
        painter.setFont(mark);
        painter.drawText(rect(), Qt::AlignCenter, channel_ ? initial_ : QStringLiteral("▶"));
    }

    bool channel_ = false;
    QString initial_;
    QImage image_;
    QImage override_;
    QSize preferred_;
};

namespace {

class ElidedLabel final : public QLabel {
public:
    ElidedLabel() {
        setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
        setTextFormat(Qt::PlainText);
    }

private:
    void paintEvent(QPaintEvent *) override {
        QPainter painter(this);
        painter.setPen(palette().color(foregroundRole()));
        painter.drawText(rect(), Qt::AlignLeading | Qt::AlignVCenter,
                         fontMetrics().elidedText(text(), Qt::ElideRight, width()));
    }
};

QTextBrowser *textPanel(const QString &name) {
    auto *panel = new QTextBrowser;
    panel->setAccessibleName(name);
    panel->setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Ignored);
    panel->setOpenLinks(false);
    panel->setOpenExternalLinks(false);
    panel->setUndoRedoEnabled(false);
    panel->setWordWrapMode(QTextOption::WrapAtWordBoundaryOrAnywhere);
    return panel;
}

QTextCharFormat linkFormat(const QString &href) {
    QTextCharFormat link;
    link.setAnchor(true);
    link.setAnchorHref(href);
    link.setFontWeight(QFont::DemiBold);
    link.setFontUnderline(true);
    return link;
}

void insertLinkedText(QTextCursor &cursor, const QString &text, const QString &href) {
    cursor.insertText(text, linkFormat(href));
}

void insertTimestamps(QTextCursor &cursor, const QString &text, qint64 duration) {
    static const QRegularExpression timestamp(
        QStringLiteral(R"((?<![\d:])(?:(\d{1,3}):)?([0-5]?\d):([0-5]\d)(?![\d:]))"));
    qsizetype last = 0;
    auto matches = timestamp.globalMatch(text);
    while (matches.hasNext()) {
        const auto match = matches.next();
        const qint64 ms = (match.captured(1).toInt() * 3600 + match.captured(2).toInt() * 60
            + match.captured(3).toInt()) * 1000LL;
        if (duration > 0 && ms >= duration)
            continue;
        cursor.insertText(text.mid(last, match.capturedStart() - last), QTextCharFormat());
        insertLinkedText(cursor, match.captured(), "timestamp:" + QString::number(ms));
        last = match.capturedEnd();
    }
    cursor.insertText(text.mid(last), QTextCharFormat());
}

qint64 linkedCommentTime(QString address, const QString &videoId, const QUrl &provider) {
    static const QRegularExpression punctuation(R"([.,!?;:)\]]+$)");
    address.remove(punctuation);
    if (!address.contains("://"))
        address.prepend(address.startsWith("//") ? "https:" : "https://");
    const QUrl url(address, QUrl::StrictMode);
    if (!url.isValid() || (url.scheme() != "https" && url.scheme() != "http") || url.authority().contains('@'))
        return -1;
    auto path = url.path(QUrl::FullyEncoded);
    const auto port = url.scheme() == "https" ? 443 : 80;
    const bool shortHost = url.host() == "youtu.be";
    if (shortHost || url.host() == "youtube.com" || url.host() == "www.youtube.com"
        || url.host() == "m.youtube.com" || url.host() == "music.youtube.com") {
        if (url.port(port) != port)
            return -1;
    } else {
        if (url.host() != provider.host() || url.scheme() != provider.scheme()
            || url.port(port) != provider.port(port))
            return -1;
        auto prefix = provider.path(QUrl::FullyEncoded);
        while (prefix.endsWith('/'))
            prefix.chop(1);
        if (!path.startsWith(prefix + '/'))
            return -1;
        path.remove(0, prefix.size());
    }
    const QUrlQuery query(url);
    if (path.endsWith('/'))
        path.chop(1);
    const bool sameVideo = shortHost ? path == "/" + videoId
        : (path == "/watch" && query.queryItemValue("v") == videoId)
            || path == "/shorts/" + videoId || path == "/live/" + videoId
            || path == "/embed/" + videoId || path == "/v/" + videoId;
    if (!sameVideo)
        return -1;
    static const QRegularExpression time(R"(^(?:(\d{1,9})|(?=\d)(?:(\d{1,6})h)?(?:(\d{1,6})m)?(?:(\d{1,6})s)?)$)");
    for (const auto &value : {query.queryItemValue("t"), query.queryItemValue("start"),
                              query.queryItemValue("time_continue"), QUrlQuery(url.fragment()).queryItemValue("t")}) {
        const auto match = time.match(value);
        if (match.hasMatch())
            return 1000 * (match.captured(1).toLongLong() + match.captured(2).toLongLong() * 3600
                + match.captured(3).toLongLong() * 60 + match.captured(4).toLongLong());
    }
    return -1;
}

qint64 earliestCommentTime(const QString &text, const MediaItem &item, const QUrl &provider) {
    static const QRegularExpression token(
        R"((?<![\w@.:/-])((?:(?:https?:)?//|(?:[\w-]+\.)+[\w-]+)[^\s<>"']*)|(?<![\w.:/@+=-])(\d+):([0-5]\d)(?::([0-5]\d))?(?![\w/]|\.\d|:[^\s]|:$))",
        QRegularExpression::CaseInsensitiveOption);
    auto earliest = item.durationMs;
    auto matches = token.globalMatch(text);
    while (matches.hasNext()) {
        const auto match = matches.next();
        if (!match.captured(1).isEmpty()) {
            const auto ms = linkedCommentTime(match.captured(1), item.id, provider);
            if (ms >= 0)
                earliest = qMin(earliest, ms);
            continue;
        }
        bool valid;
        const auto first = match.captured(2).toLongLong(&valid);
        const auto second = match.captured(3).toInt();
        const bool hours = !match.captured(4).isEmpty();
        const auto unit = hours ? 3600000 : 60000;
        const auto remainder = 1000 * (hours ? second * 60 + match.captured(4).toInt() : second);
        if (valid && first <= (earliest - remainder) / unit)
            earliest = qMin(earliest, first * unit + remainder);
    }
    return earliest < item.durationMs ? earliest : -1;
}

QString timecode(qint64 ms) {
    const auto seconds = ms / 1000;
    const auto mm = seconds / 60;
    auto padded = [](qint64 value) { return QString::number(value).rightJustified(2, '0'); };
    return (mm >= 60 ? QString::number(mm / 60) + ":" + padded(mm % 60) : QString::number(mm))
        + ":" + padded(seconds % 60);
}

bool canSeekOriginal(const PlayerState &state, const MediaItem &item) {
    return state.seekable && state.item.kind == item.kind && !item.id.isEmpty() && state.item.id == item.id
        && !profile::editedTimeline(state.item.extra) && !profile::editedTimeline(item.extra);
}

void playTimestamp(App &app, const MediaItem &item, const QUrl &url) {
    bool valid;
    const auto position = url.path().toLongLong(&valid);
    if (url.scheme() != "timestamp" || !valid || position < 0 || profile::editedTimeline(item.extra))
        return;
    if (canSeekOriginal(app.state(), item))
        emit app.seekRequested(position);
    else
        app.play(item, position);
}

bool musicDetails(const MediaItem &item) {
    return item.kind == Kind::Song || item.kind == Kind::Artist;
}

void cancel(App &app, quint64 &id) {
    if (id)
        app.cancel(std::exchange(id, 0));
}

}

class Discussion final : public QWidget {
public:
    Discussion(App &app, Details &owner, bool replies = false) : app_(app), owner_(owner) {
        auto *layout = new QVBoxLayout(this);
        layout->setContentsMargins(0, 4, 0, 0);
        auto *toolbar = new QHBoxLayout;
        sort_ = new QComboBox;
        sort_->setAccessibleName(tr("Sort comments"));
        sort_->addItem(tr("Top comments"), "top");
        sort_->addItem(tr("Newest first"), "new");
        sort_->setVisible(!replies);
        status_ = new ElidedLabel;
        status_->setObjectName("muted");
        toolbar->addWidget(sort_);
        toolbar->addWidget(status_, 1);
        follow_ = new QPushButton(tr("Follow playback"));
        follow_->setCheckable(true);
        follow_->hide();
        toolbar->addWidget(follow_);
        layout->addLayout(toolbar);
        panel_ = textPanel(replies ? tr("Replies") : tr("Comments"));
        layout->addWidget(panel_);
        more_ = new QPushButton;
        layout->addWidget(more_, 0, Qt::AlignHCenter);
        connect(more_, &QPushButton::clicked, this, &Discussion::request);
        connect(follow_, &QPushButton::toggled, this, [this](bool follow) {
            follow_->setText(follow ? tr("Pause follow") : tr("Follow playback"));
            if (follow)
                syncPlayback();
            else
                clearHighlight();
        });
        if (!replies) {
            connect(&app_, &App::stateChanged, this, &Discussion::syncPlayback);
            auto pause = [this] { follow_->setChecked(false); };
            connect(panel_->verticalScrollBar(), &QScrollBar::actionTriggered, this, pause);
            connect(panel_->verticalScrollBar(), &QScrollBar::sliderPressed, this, pause);
            panel_->installEventFilter(this);
            panel_->viewport()->installEventFilter(this);
        }
        connect(sort_, &QComboBox::activated, this, [this] {
            follow_->setChecked(false);
            follow_->hide();
            if (query_.options.value("sort").toString() == providerSort()) {
                if (query_.page > 1)
                    render(0);
                return;
            }
            cancel(app_, pending_);
            query_.continuation.clear();
            query_.page = 1;
            request();
        });
        connect(&app_, &App::queryFinished, this, [this](quint64 id, const Result &result) {
            if (id && id == pending_) {
                pending_ = 0;
                receive(result);
            }
        });
        connect(panel_, &QTextBrowser::anchorClicked, this, [this](const QUrl &url) {
            bool valid;
            const auto index = url.path().toLongLong(&valid);
            if (!valid || index < 0)
                return;
            if (url.scheme() == "author" && index < authors_.size()) {
                auto creator = authors_.at(index);
                if (window() != owner_.window())
                    window()->close();
                emit owner_.activated(creator);
            } else if (url.scheme() == "replies" && index < threads_.size()) {
                follow_->setChecked(false);
                openThread(threads_.at(index));
            } else if (timed()) {
                if (url.scheme() == "timestamp" && canSeek() && index < item_.durationMs)
                    emit app_.seekRequested(index);
            } else {
                playTimestamp(app_, item_, url);
            }
        });
    }

    void clear() {
        cancel(app_, pending_);
        status_->clear();
        status_->setToolTip({});
        if (thread_)
            thread_->close();
        query_ = {};
        item_ = {};
        resetRows();
        sort_->setCurrentIndex(0);
        sort_->removeItem(sort_->findData("timed"));
    }

    void load(const MediaItem &item, const QString &continuation = {}) {
        if (!query_.id.isEmpty() || item.id.isEmpty())
            return;
        query_.id = item.id;
        updateMedia(item);
        query_.type = QueryType::Comments;
        query_.instanceId = item.instanceId;
        query_.continuation = continuation;
        request();
    }

    void updateMedia(const MediaItem &item) {
        if (query_.id.isEmpty() || query_.id != item.id)
            return;
        if (item.durationMs != item_.durationMs)
            clearIndex();
        item_ = item;
        const bool available = !sort_->isHidden() && item.kind == Kind::Video && item.durationMs > 0
            && !item.live && !item.extra.value("isUpcoming").toBool();
        const auto index = sort_->findData("timed");
        if (available && index < 0)
            sort_->addItem(tr("Timed"), "timed");
        if (!available && index >= 0) {
            if (timed()) {
                follow_->setChecked(false);
                follow_->hide();
                sort_->setCurrentIndex(0);
                if (query_.page > 1)
                    render(0);
            }
            sort_->removeItem(index);
        }
        if (timed() && query_.page > 1)
            render(0);
    }

private:
    struct Anchor {
        qint64 ms;
        qsizetype row;
        int start = 0;
        int end = 0;
    };

    bool timed() const { return sort_->currentData().toString() == "timed"; }
    QString providerSort() const { return timed() ? "top" : sort_->currentData().toString(); }

    bool canSeek() const {
        const auto &state = app_.state();
        return canSeekOriginal(state, item_) && state.hasVideo && state.item.kind == Kind::Video && !state.item.live
            && !state.item.extra.value("isUpcoming").toBool()
            && (state.status == PlaybackStatus::Playing || state.status == PlaybackStatus::Paused);
    }

    bool eventFilter(QObject *watched, QEvent *event) override {
        if (follow_->isChecked()) {
            if (event->type() == QEvent::Wheel)
                follow_->setChecked(false);
            if (event->type() == QEvent::KeyPress) {
                const int key = static_cast<QKeyEvent *>(event)->key();
                if (key == Qt::Key_PageUp || key == Qt::Key_PageDown || key == Qt::Key_Home
                    || key == Qt::Key_End || key == Qt::Key_Up || key == Qt::Key_Down)
                    follow_->setChecked(false);
            }
        }
        return QWidget::eventFilter(watched, event);
    }

    void hideEvent(QHideEvent *event) override {
        follow_->setChecked(false);
        QWidget::hideEvent(event);
    }

    void clearHighlight() {
        active_.reset();
        panel_->setExtraSelections({});
    }

    QTextCharFormat timeFormat(qint64 ms, bool enabled) const {
        if (enabled)
            return linkFormat("timestamp:" + QString::number(ms));
        QTextCharFormat format;
        format.setForeground(palette().placeholderText());
        format.setToolTip(tr("Play this video to seek to a comment."));
        return format;
    }

    void syncPlayback() {
        if (follow_->isHidden())
            return;
        const bool enabled = canSeek();
        if (enabled != follow_->isEnabled()) {
            follow_->setEnabled(enabled);
            if (!enabled)
                follow_->setChecked(false);
            QTextCursor cursor(panel_->document());
            cursor.beginEditBlock();
            for (const auto &anchor : std::as_const(anchors_)) {
                cursor.setPosition(anchor.start);
                cursor.setPosition(anchor.start + timecode(anchor.ms).size(), QTextCursor::KeepAnchor);
                cursor.setCharFormat(timeFormat(anchor.ms, enabled));
            }
            cursor.endEditBlock();
        }
        if (!follow_->isChecked())
            return;
        const auto next = std::upper_bound(anchors_.cbegin(), anchors_.cend(), app_.state().positionMs,
            [](qint64 ms, const Anchor &anchor) { return ms < anchor.ms; });
        const auto row = next - anchors_.cbegin() - 1;
        if (active_ == row)
            return;
        auto *scroll = panel_->verticalScrollBar();
        if (row < 0) {
            clearHighlight();
            active_ = row;
            scroll->setValue(0);
            return;
        }
        active_ = row;
        const auto &anchor = anchors_.at(row);
        QTextEdit::ExtraSelection highlight;
        highlight.format.setBackground(palette().highlight());
        highlight.format.setForeground(palette().highlightedText());
        highlight.cursor = QTextCursor(panel_->document());
        highlight.cursor.setPosition(anchor.start);
        const auto top = panel_->cursorRect(highlight.cursor).top();
        highlight.cursor.setPosition(anchor.end, QTextCursor::KeepAnchor);
        const auto bottom = panel_->cursorRect(highlight.cursor).bottom();
        panel_->setExtraSelections({highlight});
        if (top < 0 || bottom >= panel_->viewport()->height())
            scroll->setValue(scroll->value() + top);
    }

    void resetRows() {
        follow_->setChecked(false);
        follow_->hide();
        rows_.clear();
        clearIndex();
        authors_.clear();
        threads_.clear();
        panel_->clear();
    }

    void clearIndex() {
        anchors_.clear();
        indexedIds_.clear();
        indexedRows_ = 0;
    }

    void indexRows() {
        if (indexedRows_ == rows_.size())
            return;
        QUrl provider;
        for (const auto &instance : app_.store().instances()) {
            if (instance.id == query_.instanceId)
                provider = instance.url;
        }
        for (qsizetype row = indexedRows_; row < rows_.size(); ++row) {
            const auto &comment = rows_.at(row);
            const auto id = comment.id.trimmed();
            if (indexedIds_.contains(id))
                continue;
            const auto ms = earliestCommentTime(comment.description, item_, provider);
            if (ms < 0)
                continue;
            if (!id.isEmpty())
                indexedIds_.insert(id);
            anchors_.append({ms, row});
        }
        indexedRows_ = rows_.size();
        std::stable_sort(anchors_.begin(), anchors_.end(),
            [](const Anchor &a, const Anchor &b) { return a.ms < b.ms; });
    }

    void openThread(const QString &continuation) {
        auto *dialog = new QDialog(this);
        dialog->setWindowTitle(tr("Replies"));
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        dialog->resize(size());
        auto *layout = new QVBoxLayout(dialog);
        auto *replies = new Discussion(app_, owner_, true);
        layout->addWidget(replies);
        connect(dialog, &QDialog::finished, replies, &Discussion::clear);
        replies->load(item_, continuation);
        thread_ = dialog;
        dialog->open();
    }

    void request() {
        if (pending_)
            return;
        if (query_.page == 1)
            resetRows();
        status_->setText(tr("Loading…"));
        status_->setToolTip({});
        more_->hide();
        query_.options["sort"] = providerSort();
        pending_ = app_.query(query_);
    }

    void receive(const Result &result) {
        failed_ = !result.error.isEmpty();
        if (failed_) {
            status_->clear();
            if (query_.page == 1)
                panel_->setPlainText(result.error);
            else {
                status_->setText(result.error);
                status_->setToolTip(Qt::convertFromPlainText(result.error));
            }
            more_->setText(tr("Try again"));
            more_->show();
            return;
        }
        const auto from = rows_.size();
        for (const auto &comment : result.items) {
            if (comment.kind == Kind::Comment)
                rows_.append(comment);
        }
        more_->setText(tr("Load more"));
        more_->setVisible(!result.continuation.isEmpty() && query_.continuation != result.continuation);
        query_.continuation = result.continuation;
        if (!result.instanceId.isEmpty() && result.instanceId != query_.instanceId) {
            query_.instanceId = result.instanceId;
            clearIndex();
        }
        ++query_.page;
        render(timed() ? 0 : from);
    }

    void render(qsizetype from) {
        const bool byTime = timed();
        const auto offset = from || byTime ? panel_->verticalScrollBar()->value() : 0;
        if (!from) {
            clearHighlight();
            authors_.clear();
            threads_.clear();
            panel_->clear();
        }
        if (byTime) {
            indexRows();
            follow_->setEnabled(canSeek());
        }
        const auto size = byTime ? anchors_.size() : rows_.size();
        QTextCursor cursor(panel_->document());
        cursor.movePosition(QTextCursor::End);
        cursor.beginEditBlock();
        for (qsizetype index = from; index < size; ++index) {
            auto *anchor = byTime ? &anchors_[index] : nullptr;
            const auto &comment = rows_.at(anchor ? anchor->row : index);
            if (!cursor.atStart())
                cursor.insertText("\n\n", QTextCharFormat());
            if (anchor) {
                anchor->start = cursor.position();
                cursor.insertText(timecode(anchor->ms), timeFormat(anchor->ms, follow_->isEnabled()));
                cursor.insertText("   ", QTextCharFormat());
            }
            const auto name = comment.title.isEmpty() ? comment.author : comment.title;
            if (comment.authorId.isEmpty()) {
                QTextCharFormat author;
                author.setFontWeight(QFont::DemiBold);
                cursor.insertText(name, author);
            } else {
                insertLinkedText(cursor, name, "author:" + QString::number(authors_.size()));
                auto author = creatorFor(comment);
                preserveOrigin(author, item_);
                authors_.append(author);
            }
            const auto published = comment.extra.value("publishedText").toString();
            if (!published.isEmpty())
                cursor.insertText("   ·   " + published, QTextCharFormat());
            const auto likes = comment.extra.value("likeCount").toInteger();
            if (likes > 0)
                cursor.insertText(tr("   ·   %1 likes").arg(locale().toString(likes)), QTextCharFormat());
            cursor.insertText("\n", QTextCharFormat());
            if (anchor)
                cursor.insertText(comment.description, QTextCharFormat());
            else
                insertTimestamps(cursor, comment.description, item_.durationMs);
            const auto replies = comment.extra.value("replies").toObject();
            const auto token = replies.value("continuation").toString();
            if (!token.isEmpty() && !sort_->isHidden()) {
                cursor.insertText("\n", QTextCharFormat());
                insertLinkedText(cursor, tr("View replies"), "replies:" + QString::number(threads_.size()));
                threads_.append(token);
            }
            if (anchor)
                anchor->end = cursor.position();
        }
        if (byTime && !size)
            cursor.insertText(tr("No valid timestamps in the loaded comments."));
        cursor.endEditBlock();
        panel_->verticalScrollBar()->setValue(offset);
        follow_->setVisible(byTime && size);
        syncPlayback();
        if (pending_ || failed_)
            return;
        if (byTime) {
            status_->setText(more_->isHidden() ? tr("Uses Top comments available from your provider.")
                : tr("Uses loaded Top comments from your provider. More comments are available."));
            status_->setToolTip(status_->text());
        } else {
            status_->setText(cursor.atStart() ? tr("No comments yet") : QString());
            status_->setToolTip({});
        }
    }

    App &app_;
    Details &owner_;
    MediaItem item_;
    Query query_;
    quint64 pending_ = 0;
    QComboBox *sort_;
    QLabel *status_;
    QTextBrowser *panel_;
    QPushButton *more_;
    QPushButton *follow_;
    Items rows_;
    QList<Anchor> anchors_;
    QSet<QString> indexedIds_;
    qsizetype indexedRows_ = 0;
    std::optional<qsizetype> active_;
    bool failed_ = false;
    Items authors_;
    QStringList threads_;
    QPointer<QDialog> thread_;
};

Details::Details(App &app, QWidget *parent) : QWidget(parent), app_(app) {
    auto *layout = new QVBoxLayout(this);
    auto *header = new QHBoxLayout;
    artwork_ = new Artwork;
    artwork_->setObjectName("detailArtwork");
    header->addWidget(artwork_, 0, Qt::AlignVCenter);
    auto *summary = new QVBoxLayout;
    title_ = new ElidedLabel;
    title_->setObjectName("title");
    summary->addWidget(title_);
    auto *byline = new QHBoxLayout;
    creatorButton_ = new QPushButton;
    creatorButton_->setFlat(true);
    creatorButton_->setMinimumWidth(1);
    creatorButton_->setSizePolicy(QSizePolicy::Preferred, QSizePolicy::Preferred);
    byline->addWidget(creatorButton_);
    connect(creatorButton_, &QPushButton::clicked, this, [this] {
        emit activated(creator_);
    });
    stats_ = new ElidedLabel;
    stats_->setObjectName("muted");
    byline->addWidget(stats_, 1);
    summary->addLayout(byline);

    auto *controls = new QHBoxLayout;
    playButton_ = new QPushButton(tr("Play"));
    playButton_->setIcon(style()->standardIcon(QStyle::SP_MediaPlay));
    playButton_->setObjectName("primary");
    connect(playButton_, &QPushButton::clicked, this, [this] {
        emit actionRequested("play", item_);
    });
    subscribeButton_ = new QPushButton;
    connect(subscribeButton_, &QPushButton::clicked, this, [this] {
        emit subscribe(creator_, !app_.store().contains("subscriptions", creator_));
    });
    moreButton_ = new QToolButton;
    moreButton_->setText(tr("More"));
    moreButton_->setAccessibleName(tr("More actions"));
    moreButton_->setPopupMode(QToolButton::InstantPopup);
    auto *actions = new QMenu(moreButton_);
    moreButton_->setMenu(actions);
    connect(actions, &QMenu::aboutToShow, this, [this, actions] {
        actions->clear();
        const auto add = [this, actions](const QString &label, const QString &name) {
            actions->addAction(label, this, [this, name] { emit actionRequested(name, item_); });
        };
        if (!channel_) {
            add(tr("Play next"), "play-next");
            add(tr("Add to queue"), "queue");
            const auto &store = app_.store();
            add(store.contains("watchLater", item_) ? tr("Remove from Watch Later") : tr("Watch later"), "later");
            add(store.contains("favorites", item_) ? tr("Remove from favorites") : tr("Add to favorites"), "favorite");
            add(tr("Add to local playlist"), "playlist");
            if (item_.kind == Kind::Song) {
                actions->addAction(tr("Lyrics…"), this, [this] {
                    if (item_.kind == Kind::Song)
                        emit PlaybackSources::forApp(app_).lyricsRequested(item_);
                });
            }
            if (item_.url.isLocalFile() || item_.kind == Kind::LocalAudio || item_.kind == Kind::LocalVideo)
                return;
            add(tr("Download"), "download");
            actions->addSeparator();
        }
        const auto instances = app_.store().instances();
        if (!instances.isEmpty() && accountOriginAllowed(item_, instances.first().id)
            && AccountActions::forApp(app_).capture(instances.first().id)) {
            if (remoteVideo(item_)) {
                add(tr("Add to account playlist…"), "account-playlist-add");
                add(tr("Add to account history…"), "account-history-add");
            }
            if (!creator_.id.isEmpty() && (channel_ || remoteVideo(item_)))
                add(tr("Account subscription…"), "account-subscription");
            actions->addSeparator();
        }
        if (!communityLabels().isEmpty()) {
            actions->addAction(tr("Community filters…"), this,
                               [this, key = item_.key(), profile = app_.store().profileId()] {
                if (profile == app_.store().profileId() && key == item_.key() && !communityLabels().isEmpty())
                    emit CommunityServices::forApp(app_).itemSettingsRequested(item_, musicDetails(item_));
            });
        }
        if (channel_)
            Subscriptions::addNotificationAction(*actions, app_, item_);
        add(tr("Copy link"), "copy-link");
        add(tr("Share…"), "share");
        if (!channel_ && item_.isPublic)
            add(tr("Hide from recommendations"), "hide");
        if (!creator_.id.isEmpty())
            add(tr("Block channel"), "block-channel");
    });
    controls->addWidget(playButton_);
    controls->addWidget(subscribeButton_);
    controls->addWidget(moreButton_);
    controls->addStretch();
    summary->addLayout(controls);
    header->addLayout(summary, 1);
    layout->addLayout(header);

    tabs_ = new QTabWidget;
    tabs_->setDocumentMode(true);
    description_ = textPanel(tr("Description"));
    catalog_ = new Catalog(app_);
    auto *mediaTab = new QWidget;
    auto *media = new QVBoxLayout(mediaTab);
    media->setContentsMargins(0, 0, 0, 0);
    channelTools_ = new QWidget;
    auto *tools = new QHBoxLayout(channelTools_);
    tools->setContentsMargins(0, 4, 0, 0);
    category_ = new QComboBox;
    category_->setAccessibleName(tr("Channel section"));
    category_->addItem(tr("Latest"), "");
    category_->addItem(tr("Videos"), "videos");
    category_->addItem(tr("Shorts"), "shorts");
    category_->addItem(tr("Streams"), "streams");
    category_->addItem(tr("Playlists"), "playlists");
    category_->addItem(tr("Releases"), "releases");
    sort_ = new QComboBox;
    sort_->setAccessibleName(tr("Sort videos by"));
    sort_->addItem(tr("Newest"), "newest");
    sort_->addItem(tr("Oldest"), "oldest");
    sort_->addItem(tr("Popular"), "popular");
    sort_->hide();
    search_ = new QLineEdit;
    search_->setMinimumWidth(1);
    search_->setClearButtonEnabled(true);
    search_->setPlaceholderText(tr("Search this channel"));
    search_->setAccessibleName(search_->placeholderText());
    tools->addWidget(category_);
    tools->addWidget(sort_);
    tools->addWidget(search_, 1);
    connect(sort_, &QComboBox::activated, this, [this] { browseChannel("videos"); });
    connect(category_, &QComboBox::activated, this, [this] {
        search_->clear();
        browseChannel(category_->currentData().toString());
    });
    connect(search_, &QLineEdit::returnPressed, this, [this] {
        const auto text = search_->text().trimmed();
        if (!text.isEmpty())
            browseChannel("search", text);
    });
    connect(search_, &QLineEdit::textEdited, this, [this](const QString &text) {
        if (text.isEmpty() && mediaQuery_.options.value("tab") == "search")
            browseChannel(category_->currentData().toString());
    });
    media->addWidget(channelTools_);
    media->addWidget(catalog_);
    discussion_ = new Discussion(app_, *this);
    transcriptTab_ = new QWidget;
    auto *captionLayout = new QVBoxLayout(transcriptTab_);
    captionLayout->setContentsMargins(0, 4, 0, 0);
    language_ = new QComboBox;
    language_->setAccessibleName(tr("Transcript language"));
    language_->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
    transcript_ = textPanel(tr("Transcript"));
    retryTranscript_ = new QPushButton(tr("Try again"));
    auto *captionControls = new QHBoxLayout;
    exportTranscript_ = new QPushButton(tr("Export transcript…"));
    exportTranscript_->setObjectName("exportTranscript");
    captionControls->addWidget(language_, 1);
    captionControls->addWidget(exportTranscript_);
    captionLayout->addLayout(captionControls);
    captionLayout->addWidget(transcript_);
    captionLayout->addWidget(retryTranscript_, 0, Qt::AlignHCenter);
    connect(retryTranscript_, &QPushButton::clicked, this, &Details::requestTranscript);
    connect(language_, &QComboBox::currentIndexChanged, this, &Details::requestTranscript);
    connect(exportTranscript_, &QPushButton::clicked, this, [this] {
        if (!transcriptLines_.isEmpty())
            emit PlaybackSources::forApp(app_).transcriptExportRequested(item_, transcriptLines_, language_->currentText());
    });
    clearTranscript();
    auto *overview = new QWidget;
    auto *details = new QVBoxLayout(overview);
    details->setContentsMargins(0, 0, 0, 0);
    details->addWidget(description_);
    retryDescription_ = new QPushButton(tr("Try again"));
    connect(retryDescription_, &QPushButton::clicked, this, &Details::requestMedia);
    details->addWidget(retryDescription_, 0, Qt::AlignHCenter);
    tabs_->addTab(overview, tr("Description"));
    tabs_->addTab(mediaTab, tr("Related"));
    tabs_->addTab(discussion_, tr("Comments"));
    tabs_->addTab(transcriptTab_, tr("Transcript"));
    notesTab_ = new QWidget;
    auto *noteLayout = new QVBoxLayout(notesTab_);
    noteLayout->setContentsMargins(0, 4, 0, 0);
    notes_ = textPanel(tr("Video notes"));
    auto *addNote = new QPushButton(tr("Add note"));
    noteLayout->addWidget(notes_);
    noteLayout->addWidget(addNote, 0, Qt::AlignLeading);
    tabs_->addTab(notesTab_, tr("Notes"));
    tabs_->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Ignored);
    tabs_->setMinimumHeight(tabs_->tabBar()->minimumSizeHint().height() + fontMetrics().lineSpacing());
    connect(addNote, &QPushButton::clicked, this, [this] { editNote(); });
    connect(notes_, &QTextBrowser::anchorClicked, this, [this](const QUrl &url) {
        bool valid;
        const auto index = url.path().toInt(&valid);
        if (url.scheme() == "edit" && valid && index >= 0 && index < noteRows_.size())
            editNote(noteRows_.at(index));
        else
            playTimestamp(app_, item_, url);
    });
    layout->addWidget(tabs_, 1);
    connect(tabs_, &QTabWidget::currentChanged, this, [this] {
        if (tabs_->currentWidget() == notesTab_)
            displayNotes();
        if (tabs_->currentWidget() == discussion_)
            discussion_->load(item_);
        if (tabs_->currentWidget() == transcriptTab_ && !transcriptId_ && transcript_->document()->isEmpty())
            requestTranscript();
    });
    connect(catalog_, &Catalog::activated, this, &Details::activated);
    connect(catalog_, &Catalog::actionRequested, this, &Details::actionRequested);
    connect(catalog_, &Catalog::playAllRequested, this, &Details::playAllRequested);
    connect(catalog_, &Catalog::retryRequested, this, &Details::requestMedia);
    connect(catalog_, &Catalog::moreRequested, this, &Details::requestMedia);
    for (auto *panel : {description_, transcript_}) {
        connect(panel, &QTextBrowser::anchorClicked, this, [this](const QUrl &url) {
            if (!channel_)
                playTimestamp(app_, item_, url);
        });
    }

    connect(&CommunityServices::forApp(app_), &CommunityServices::changed, this, [this] {
        if (isVisible() && !item_.id.isEmpty()) {
            moreButton_->menu()->close();
            updateStats();
        }
    });
    connect(&WatchServices::forApp(app_), &WatchServices::changed, this, [this](const QString &id) {
        if (!channel_ && isVisible() && !item_.id.isEmpty() && (id.isEmpty() || id == item_.id))
            updatePresentation();
    });
    connect(&app_.store(), &Store::settingChanged, this, [this](const QString &key) {
        if (key != "showThumbnails" || item_.id.isEmpty())
            return;
        showThumbnails_ = app_.store().setting(key, true).toBool();
        cancel(app_, imageId_);
        artwork_->setImage({});
        if (showThumbnails_ && !item_.thumbnail.isEmpty())
            imageId_ = app_.image(item_, channel_ ? QSize(320, 320) : QSize(640, 360));
        updateLayout();
        updatePresentation();
    });
    connect(&app_, &App::queryFinished, this, &Details::receive);
    connect(&app_, &App::imageReady, this, [this](quint64 id, const QImage &image) {
        if (id && id == imageId_) {
            imageId_ = 0;
            artwork_->setImage(image);
        }
    });
    connect(&app_.store(), &Store::profileAboutToChange, this, &Details::clear);
    auto refreshAccount = [this] {
        moreButton_->menu()->close();
        updateSubscription();
        updateLayout();
    };
    connect(&app_.store(), &Store::instancesChanged, this, refreshAccount);
    connect(&app_, &App::accountSessionChanged, this, refreshAccount);
    connect(&app_.store(), &Store::collectionChanged, this, [this](const QString &collection) {
        if (collection == "notes" && tabs_->currentWidget() == notesTab_ && !item_.id.isEmpty())
            displayNotes();
        if (collection == "subscriptions") {
            updateSubscription();
            updateLayout();
        }
    });
}

void Details::clear() {
    const QSignalBlocker blocker(tabs_);
    cancel(app_, mediaId_);
    cancel(app_, imageId_);
    clearTranscript();
    moreButton_->menu()->close();
    if (noteEditor_)
        noteEditor_->reject();
    notes_->clear();
    noteRows_.clear();
    discussion_->clear();
    catalog_->setPage({}, {}, {});
    mediaQuery_ = {};
    item_ = {};
    creator_ = {};
    title_->clear();
    title_->setToolTip({});
    statsFields_.clear();
    stats_->clear();
    stats_->setToolTip({});
    artwork_->reset(false, {});
    creatorButton_->setText({});
    creatorButton_->setToolTip({});
    creatorButton_->setAccessibleName({});
    search_->clear();
    category_->setCurrentIndex(0);
    sort_->setCurrentIndex(0);
    sort_->hide();
    description_->clear();
    const QSignalBlocker languageBlocker(language_);
    language_->clear();
    retryDescription_->hide();
}

void Details::showVideo(const MediaItem &item) {
    open(item, false);
}

void Details::showChannel(const MediaItem &item) {
    open(item, true);
}

void Details::open(const MediaItem &item, bool channel) {
    const auto requested = item;
    clear();
    const bool missingSource = requested.instanceId.isEmpty() && restrictedPlaybackOrigin(requested)
        && !requested.url.isLocalFile();
    if (missingSource) {
        item_.title = requested.title;
        item_.description = tr("This item needs its original instance. Open it from that instance to continue.");
    } else {
        item_ = requested;
        preserveOrigin(item_, requested);
        if (!item_.url.isEmpty() || preferences::restrictedSuggestion(item_))
            item_.isPublic = false;
    }
    channel_ = channel;
    const QSignalBlocker blocker(tabs_);
    mediaQuery_.id = item_.id;
    mediaQuery_.instanceId = item_.instanceId;
    if (channel_)
        mediaQuery_.type = item_.kind == Kind::Artist ? QueryType::Artist : QueryType::Channel;
    else {
        mediaQuery_.type = QueryType::Video;
        mediaQuery_.options["music"] = item_.isAudio();
        if (remoteVideo(item_) && item_.isPublic && !item_.instanceId.isEmpty()
            && !restrictedPlaybackOrigin(item_)) {
            mediaQuery_.options["knownPublic"] = true;
            mediaQuery_.options["knownPublicId"] = item_.id;
        }
    }
    const bool remote = !item_.id.isEmpty() && !item_.url.isLocalFile()
        && (channel_ || item_.kind == Kind::Video || item_.kind == Kind::Song);
    tabs_->setTabText(0, channel_ ? tr("About") : tr("Description"));
    tabs_->setTabText(1, channel_ ? tr("Browse") : tr("Related"));
    const auto &store = app_.store();
    showThumbnails_ = store.setting("showThumbnails", true).toBool();
    tabs_->setTabVisible(1, remote && (channel_ || store.setting("showRelated", true).toBool()));
    tabs_->setTabVisible(2, remote && !channel_ && store.setting("showComments", true).toBool());
    tabs_->setTabVisible(3, false);
    tabs_->setTabVisible(4, remote && !channel_);
    tabs_->setCurrentIndex(channel_ && remote ? 1 : 0);
    channelTools_->setVisible(channel_);
    playButton_->setVisible(!channel_ && !missingSource);
    moreButton_->setVisible(!missingSource);
    artwork_->reset(channel_, item_.title);
    if (showThumbnails_ && !item_.thumbnail.isEmpty())
        imageId_ = app_.image(item_, channel_ ? QSize(320, 320) : QSize(640, 360));
    updateHeader();
    if (remote)
        requestMedia();
}

void Details::updatePresentation() {
    const bool images = showThumbnails_ && !artwork_->isHidden();
    WatchData data;
    if (isVisible() && !channel_ && item_.kind == Kind::Video && remoteVideo(item_) && item_.isPublic && item_.url.isEmpty()
        && !restrictedPlaybackOrigin(item_))
        data = WatchServices::forApp(app_).view(item_, true, images);
    artwork_->setOverride(images ? data.thumbnail : QImage{});
    const auto title = data.title.isEmpty() ? item_.title : data.title;
    const auto name = title.isEmpty() ? item_.id : title;
    title_->setText(name.simplified());
    title_->setToolTip(Qt::convertFromPlainText(name));

    QStringList fields;
    if (!channel_ && (item_.live || item_.durationMs > 0))
        fields << (item_.live ? tr("Live") : timecode(item_.durationMs));
    auto count = [&](const QString &key, const QString &label) {
        const auto value = item_.extra.value(key).toInteger(-1);
        if (value >= 0)
            fields << label.arg(locale().toString(value));
    };
    if (channel_) {
        count("subCount", tr("%1 subscribers"));
        count("videoCount", tr("%1 videos"));
    } else {
        count("viewCount", tr("%1 views"));
        count("likeCount", tr("%1 likes"));
        if (item_.extra.value("likeCount").toInteger(-1) < 0 && data.estimatedLikes >= 0)
            fields << tr("%1 estimated likes").arg(locale().toString(data.estimatedLikes));
        if (data.dislikes >= 0)
            fields << tr("%1 estimated dislikes").arg(locale().toString(data.dislikes));
        const auto published = item_.extra.value("publishedText").toString();
        if (!published.isEmpty())
            fields << published;
    }
    statsFields_ = std::move(fields);
    updateStats();
}

QStringList Details::communityLabels() const {
    const bool music = musicDetails(item_);
    if (!isVisible() || item_.id.isEmpty() || (!music && item_.kind != Kind::Video && item_.kind != Kind::Channel)
        || item_.url.isLocalFile() || item_.extra.value("libraryPath").toBool())
        return {};
    const auto match = CommunityServices::forApp(app_).view(item_, music);
    if (match.hidden && match.labels.isEmpty())
        return {tr("Hidden in browsing")};
    return match.labels;
}

void Details::updateStats() {
    const auto fields = communityLabels() + statsFields_;
    stats_->setText(fields.join("   ·   "));
    stats_->setToolTip(Qt::convertFromPlainText(stats_->text()));
    stats_->setVisible(!fields.isEmpty());
    updateLayout();
}

void Details::updateHeader() {
    creator_ = channel_ ? item_ : creatorFor(item_);
    creatorButton_->setVisible(!channel_ && !creator_.title.isEmpty());
    creatorButton_->setEnabled(!creator_.id.isEmpty());
    creatorButton_->setToolTip(Qt::convertFromPlainText(creator_.title));
    creatorButton_->setAccessibleName(creator_.title);
    updateSubscription();

    updateLayout();
    updatePresentation();

    description_->clear();
    QTextCursor cursor(description_->document());
    cursor.beginEditBlock();
    if (channel_)
        cursor.insertText(item_.description);
    else
        insertTimestamps(cursor, item_.description, item_.durationMs);
    const auto chapters = item_.extra.value("chapters").toArray();
    for (const auto &entry : chapters) {
        const auto chapter = entry.toObject();
        const auto start = chapter.value("startMs").toInteger(-1);
        if (start < 0)
            continue;
        if (!cursor.atStart())
            cursor.insertText("\n", QTextCharFormat());
        insertLinkedText(cursor, timecode(start), "timestamp:" + QString::number(start));
        cursor.insertText("   " + chapter.value("title").toString(), QTextCharFormat());
    }
    if (cursor.atStart())
        cursor.insertText(tr("No description available."));
    cursor.endEditBlock();
    const QSignalBlocker blocker(language_);
    const auto selected = language_->currentText();
    language_->clear();
    const auto captions = item_.extra.value("captions").toArray();
    for (const auto &entry : captions) {
        const auto label = entry.toObject().value("label").toString();
        if (!label.isEmpty())
            language_->addItem(label);
    }
    if (!selected.isEmpty()) {
        language_->setCurrentText(selected);
        if (selected != language_->currentText())
            clearTranscript();
    }
    tabs_->setTabVisible(3, !channel_ && !item_.id.isEmpty() && language_->count() > 0);
    if (tabs_->currentWidget() == transcriptTab_ && !transcriptId_ && transcript_->document()->isEmpty())
        requestTranscript();
}

void Details::updateSubscription() {
    subscribeButton_->setVisible(!creator_.id.isEmpty());
    if (!creator_.id.isEmpty()) {
        const bool subscribed = app_.store().contains("subscriptions", creator_);
        const auto instances = app_.store().instances();
        if (!instances.isEmpty() && AccountActions::forApp(app_).capture(instances.first().id))
            subscribeButton_->setText(subscribed ? tr("Unsubscribe locally") : tr("Subscribe locally"));
        else
            subscribeButton_->setText(subscribed ? tr("Unsubscribe") : tr("Subscribe"));
    }
}

void Details::showEvent(QShowEvent *event) {
    QWidget::showEvent(event);
    if (!item_.id.isEmpty())
        updatePresentation();
}

void Details::resizeEvent(QResizeEvent *event) {
    QWidget::resizeEvent(event);
    const bool wasHidden = artwork_->isHidden();
    updateLayout();
    if (artwork_->isHidden() != wasHidden && !item_.id.isEmpty())
        updatePresentation();
}

void Details::updateLayout() {
    const int available = width() - layout()->contentsMargins().left() - layout()->contentsMargins().right();
    const int artHeight = qBound(80, qMin(height() / 4, available / 6), 180);
    const int artWidth = channel_ ? artHeight : artHeight * 16 / 9;
    const int buttons = moreButton_->sizeHint().width() + (channel_ ? 0 : playButton_->sizeHint().width())
        + (creator_.id.isEmpty() ? 0 : subscribeButton_->sizeHint().width());
    const int summarySpace = available - 3 * layout()->spacing();
    const bool artworkFits = showThumbnails_ && summarySpace - artWidth >= buttons;
    artwork_->setVisible(artworkFits);
    artwork_->setPreferredSize({artWidth, artHeight});
    if (!channel_) {
        const int bylineWidth = summarySpace - (artworkFits ? artWidth : 0);
        const int nameWidth = stats_->isHidden() ? bylineWidth : bylineWidth / 2;
        auto text = creatorButton_->fontMetrics().elidedText(creator_.title, Qt::ElideRight, qMax(0, nameWidth - 30));
        creatorButton_->setText(text.replace("&", "&&"));
    }
}

void Details::browseChannel(const QString &tab, const QString &text) {
    cancel(app_, mediaId_);
    mediaQuery_.continuation.clear();
    mediaQuery_.page = 1;
    mediaQuery_.text = text;
    mediaQuery_.options["tab"] = tab;
    sort_->setVisible(tab == "videos");
    if (tab == "videos")
        mediaQuery_.options["sort"] = sort_->currentData().toString();
    else
        mediaQuery_.options.remove("sort");
    requestMedia();
}

void Details::requestMedia() {
    if (mediaId_)
        return;
    if (mediaQuery_.page == 1) {
        catalog_->setLoading({});
        if (mediaQuery_.options.value("tab").toString().isEmpty()) {
            retryDescription_->hide();
            if (item_.description.isEmpty())
                description_->setPlainText(tr("Loading…"));
        }
    }
    mediaId_ = app_.query(mediaQuery_);
}

void Details::displayNotes() {
    noteRows_.clear();
    notes_->clear();
    QTextCursor cursor(notes_->document());
    cursor.beginEditBlock();
    const auto saved = app_.store().items("notes");
    for (const auto &note : saved) {
        if (note.extra.value("videoId").toString() != item_.id)
            continue;
        if (!cursor.atStart())
            cursor.insertText("\n\n", QTextCharFormat());
        const auto position = note.extra.value("positionMs").toInteger(-1);
        if (position >= 0) {
            insertLinkedText(cursor, timecode(position), "timestamp:" + QString::number(position));
            cursor.insertText("   ", QTextCharFormat());
        }
        insertLinkedText(cursor, tr("Edit"), "edit:" + QString::number(noteRows_.size()));
        cursor.insertText("\n" + note.extra.value("text").toString(), QTextCharFormat());
        noteRows_.append(note);
    }
    if (noteRows_.isEmpty())
        cursor.insertText(tr("Notes you add here are saved to this profile."));
    cursor.endEditBlock();
}

void Details::editNote(const MediaItem &existing) {
    const auto &state = app_.state();
    const bool sameVideo = canSeekOriginal(state, item_);
    const auto position = existing.extra.value("positionMs").toInteger(sameVideo ? state.positionMs : -1);
    auto *dialog = new QDialog(this);
    noteEditor_ = dialog;
    dialog->setWindowTitle(existing.id.isEmpty() ? tr("Add note") : tr("Edit note"));
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    auto *layout = new QVBoxLayout(dialog);
    auto *body = new QPlainTextEdit;
    body->setAccessibleName(tr("Note text"));
    body->setPlainText(existing.extra.value("text").toString());
    layout->addWidget(body);
    auto *stamp = new QCheckBox;
    stamp->setVisible(position >= 0);
    if (position >= 0) {
        stamp->setText(tr("Include timestamp at %1").arg(timecode(position)));
        stamp->setChecked(existing.id.isEmpty() || existing.extra.contains("positionMs"));
    }
    layout->addWidget(stamp);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Save | QDialogButtonBox::Cancel);
    layout->addWidget(buttons);
    auto *save = buttons->button(QDialogButtonBox::Save);
    save->setEnabled(!body->toPlainText().trimmed().isEmpty());
    connect(body, &QPlainTextEdit::textChanged, dialog, [body, save] {
        save->setEnabled(!body->toPlainText().trimmed().isEmpty());
    });
    connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    connect(buttons, &QDialogButtonBox::accepted, dialog, &QDialog::accept);
    const auto current = [this, dialog, profile = app_.store().profileId(), id = item_.id] {
        return noteEditor_ == dialog && app_.store().profileId() == profile && item_.id == id;
    };
    if (!existing.id.isEmpty()) {
        auto *remove = buttons->addButton(tr("Delete"), QDialogButtonBox::DestructiveRole);
        connect(remove, &QPushButton::clicked, dialog, [this, dialog, existing, current] {
            auto *confirm = new QMessageBox(QMessageBox::Warning, tr("Delete note"),
                tr("Permanently delete this note from your profile?"),
                QMessageBox::Yes | QMessageBox::Cancel, dialog);
            confirm->setDefaultButton(QMessageBox::Cancel);
            confirm->setAttribute(Qt::WA_DeleteOnClose);
            connect(confirm, &QDialog::finished, dialog, [this, dialog, existing, current](int result) {
                if (result == QMessageBox::Yes && current()) {
                    app_.store().remove("notes", existing);
                    dialog->reject();
                }
            });
            confirm->open();
        });
    }
    connect(dialog, &QDialog::accepted, this, [this, existing, body, position, stamp, current] {
        if (!current())
            return;
        auto note = existing;
        if (note.id.isEmpty()) {
            note.id = QUuid::createUuid().toString(QUuid::WithoutBraces);
            note.kind = Kind::Comment;
            note.extra["videoId"] = item_.id;
        } else if (!app_.store().contains("notes", note)) {
            app_.notice(tr("This note no longer exists."));
            return;
        }
        preserveOrigin(note, item_);
        note.extra["text"] = body->toPlainText().trimmed();
        if (position >= 0 && stamp->isChecked())
            note.extra["positionMs"] = position;
        else
            note.extra.remove("positionMs");
        app_.store().save("notes", note);
    });
    dialog->open();
}

void Details::clearTranscript() {
    cancel(app_, transcriptId_);
    transcriptLines_ = {};
    exportTranscript_->setEnabled(false);
    exportTranscript_->hide();
    retryTranscript_->hide();
    transcript_->clear();
}

void Details::requestTranscript() {
    clearTranscript();
    if (channel_ || item_.id.isEmpty() || language_->currentIndex() < 0)
        return;
    transcript_->setPlainText(tr("Loading…"));
    Query query;
    query.type = QueryType::Lyrics;
    query.id = item_.id;
    query.instanceId = item_.instanceId;
    query.options["label"] = language_->currentText();
    transcriptId_ = app_.query(query);
}

void Details::receive(quint64 id, const Result &result) {
    if (id && id == mediaId_) {
        mediaId_ = 0;
        displayMedia(result);
    } else if (id && id == transcriptId_) {
        transcriptId_ = 0;
        displayTranscript(result);
    }
}

void Details::displayMedia(const Result &result) {
    const auto section = mediaQuery_.options.value("tab").toString();
    const bool first = mediaQuery_.page == 1;
    const bool initialDetails = first && section.isEmpty();
    MediaItem detail;
    if (initialDetails)
        detail = channel_ ? MediaItem::fromJson(result.extra.value("channel").toObject()) : result.items.value(0);
    const bool pinned = !item_.instanceId.isEmpty() && !item_.isPublic;
    const bool mismatched = pinned && !matchesPinnedInstance(item_.instanceId, result, detail);
    const auto error = mismatched ? tr("This response came from a different instance.") : result.error;
    if (!error.isEmpty()) {
        if (!first) {
            catalog_->setMoreError(error);
            return;
        }
        catalog_->setMessage({}, error, true);
        if (section.isEmpty()) {
            const auto prefix = item_.description.isEmpty() ? QString() : item_.description + "\n\n";
            description_->setPlainText(prefix + error);
            retryDescription_->show();
        }
        return;
    }
    auto items = result.items;
    if (initialDetails) {
        if (detail.id == item_.id && detail.kind == item_.kind) {
            if (!channel_)
                items.removeFirst();
            const auto previousImage = item_.thumbnail;
            if (pinned && detail.instanceId.isEmpty())
                detail.instanceId = item_.instanceId;
            if (item_.instanceId != detail.instanceId)
                clearTranscript();
            preserveOrigin(detail, item_);
            if (pinned || preferences::restrictedSuggestion(item_) || preferences::restrictedSuggestion(detail)
                || !item_.url.isEmpty() || !detail.url.isEmpty())
                detail.isPublic = false;
            detail.extra.remove("playlistId");
            detail.extra.remove("playlistTitle");
            detail.extra.remove("playlistOccurrence");
            const auto playlist = item_.extra.value("playlistId").toString();
            if (!channel_ && detail.isPublic && validResumePlaylistId(playlist)
                && !app_.store().setting("incognito", false).toBool()
                && app_.store().setting("rememberHistory", true).toBool()
                && !(item_.isAudio() && app_.store().setting("musicHistoryRecordingPaused", false).toBool())) {
                profile::copyPlaylistContext(item_.extra, detail.extra);
                detail.extra["playlistTitle"] = item_.extra.value("playlistTitle").toString();
            }
            item_ = detail;
            discussion_->updateMedia(item_);
            if (item_.thumbnail.isEmpty())
                item_.thumbnail = previousImage;
            if (showThumbnails_ && item_.thumbnail != previousImage) {
                cancel(app_, imageId_);
                imageId_ = app_.image(item_, channel_ ? QSize(320, 320) : QSize(640, 360));
            }
        }
        updateHeader();
    }

    if (!tabs_->isTabVisible(1))
        return;
    if (pinned || restrictedPlaybackOrigin(item_)) {
        for (auto &entry : items) {
            if (entry.instanceId.isEmpty())
                entry.instanceId = item_.instanceId;
            preserveOrigin(entry, item_);
        }
    }
    if (first)
        catalog_->setPage({}, {}, items, item_.kind == Kind::Artist || item_.isAudio());
    else
        catalog_->appendItems(items);
    const bool hasToken = !result.continuation.isEmpty() && mediaQuery_.continuation != result.continuation;
    const bool hasMore = section == "search" ? result.extra.value("hasMore").toBool(!items.isEmpty())
                                            : channel_ && hasToken;
    if (hasMore && section.isEmpty())
        mediaQuery_.options["tab"] = "videos";
    catalog_->setHasMore(hasMore);
    if (!result.instanceId.isEmpty())
        mediaQuery_.instanceId = result.instanceId;
    mediaQuery_.continuation = result.continuation;
    ++mediaQuery_.page;
}

void Details::displayTranscript(const Result &result) {
    if (!result.error.isEmpty()) {
        transcript_->setPlainText(result.error);
        retryTranscript_->show();
        return;
    }
    transcript_->clear();
    QTextCursor cursor(transcript_->document());
    cursor.beginEditBlock();
    const auto lines = result.extra.value("lines").toArray();
    for (const auto &entry : lines) {
        const auto line = entry.toObject();
        const auto start = line.value("startMs").toInteger(-1);
        if (start < 0 || line.value("text").toString().trimmed().isEmpty())
            continue;
        if (!cursor.atStart())
            cursor.insertText("\n", QTextCharFormat());
        insertLinkedText(cursor, timecode(start), "timestamp:" + QString::number(start));
        cursor.insertText("   " + line.value("text").toString(), QTextCharFormat());
    }
    if (cursor.atStart()) {
        cursor.insertText(tr("No transcript available."));
    } else {
        transcriptLines_ = lines;
        exportTranscript_->setEnabled(true);
        exportTranscript_->show();
    }
    cursor.endEditBlock();
}

}
