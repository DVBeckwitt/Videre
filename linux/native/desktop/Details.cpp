#include "Details.h"
#include "Catalog.h"
#include "AccountHistory.h"
#include "PlaylistResume.h"
#include "Subscriptions.h"
#include "TouchScroll.h"
#include "core/community.h"
#include "core/durable.h"
#include "core/portable.h"
#include "core/sources.h"
#include "core/watch.h"
#include "recommendations/learning.h"

#include <QAbstractTextDocumentLayout>
#include <QApplication>
#include <QCheckBox>
#include <QClipboard>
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
#include <QMouseEvent>
#include <QPaintEvent>
#include <QPainter>
#include <QPainterPath>
#include <QPlainTextEdit>
#include <QPushButton>
#include <QRegularExpression>
#include <QResizeEvent>
#include <QScrollArea>
#include <QScrollBar>
#include <QSet>
#include <QShortcut>
#include <QSignalBlocker>
#include <QStyle>
#include <QTabWidget>
#include <QTextBlock>
#include <QTextBoundaryFinder>
#include <QTextBrowser>
#include <QToolButton>
#include <QUrlQuery>
#include <QUuid>
#include <QVBoxLayout>
#include <QWheelEvent>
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

    bool hasImageResult() const { return image_.has_value(); }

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
        image_.reset();
        update();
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
        const auto &image = override_.isNull() && image_ ? *image_ : override_;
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
    std::optional<QImage> image_;
    QImage override_;
    QSize preferred_;
};

namespace {

class ElidedLabel : public QLabel {
public:
    ElidedLabel() {
        setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
        setTextFormat(Qt::PlainText);
    }

    void setAction(QToolButton *button) {
        action_ = button;
        setCursor(Qt::PointingHandCursor);
    }

protected:
    void mouseReleaseEvent(QMouseEvent *event) override {
        if (action_ && event->button() == Qt::LeftButton && rect().contains(event->pos()))
            action_->click();
        else
            QLabel::mouseReleaseEvent(event);
    }

    void paintEvent(QPaintEvent *) override {
        QPainter painter(this);
        painter.setPen(palette().color(foregroundRole()));
        painter.drawText(contentsRect(), Qt::AlignLeading | Qt::AlignVCenter,
                         fontMetrics().elidedText(text(), Qt::ElideRight, contentsRect().width()));
    }

    QToolButton *action_ = nullptr;
};

constexpr int avatarGap = 10;
constexpr int avatarProperty = QTextFormat::UserProperty;
constexpr int colorRoleProperty = QTextFormat::UserProperty + 1;
constexpr int authorLinkProperty = QTextFormat::UserProperty + 2;

QString monogram(QString name) {
    if (name.startsWith('@'))
        name.remove(0, 1);
    if (name.isEmpty())
        return {};
    QTextBoundaryFinder grapheme(QTextBoundaryFinder::Grapheme, name);
    return name.left(grapheme.toNextBoundary()).toUpper();
}

void drawAvatar(QPainter &painter, const QRect &rect, const QString &glyph, const QPalette &palette) {
    painter.save();
    painter.setRenderHint(QPainter::Antialiasing);
    auto tint = palette.highlight().color();
    tint.setAlphaF(0.16);
    painter.setPen(Qt::NoPen);
    painter.setBrush(tint);
    painter.drawEllipse(rect);
    auto font = painter.font();
    font.setWeight(QFont::Bold);
    painter.setFont(font);
    painter.setPen(palette.link().color());
    painter.drawText(rect, Qt::AlignCenter, glyph);
    painter.restore();
}

QString commentAuthor(const MediaItem &comment) {
    const auto name = (comment.title.isEmpty() ? comment.author : comment.title).simplified();
    return name.isEmpty() ? comment.authorId : name;
}

class CommentPreview final : public ElidedLabel {
public:
    bool onAuthor(const QPoint &point) const {
        const auto pos = QStyle::visualPos(layoutDirection(), contentsRect(), point);
        const int line = fontMetrics().lineSpacing();
        const int start = 2 * line + avatarGap;
        if (!contentsRect().contains(point))
            return false;
        if (pos.x() < 2 * line && pos.y() < 2 * line)
            return true;
        auto heading = font();
        heading.setWeight(QFont::DemiBold);
        return pos.y() < line && pos.x() >= start
            && pos.x() < start + QFontMetrics(heading).horizontalAdvance(text().section('\n', 0, 0));
    }

private:
    void paintEvent(QPaintEvent *event) override {
        const auto split = text().indexOf('\n');
        if (split <= 0) {
            ElidedLabel::paintEvent(event);
            return;
        }
        QPainter painter(this);
        const auto name = text().left(split);
        const int line = fontMetrics().lineSpacing();
        const int diameter = 2 * line;
        const auto visual = [this](const QRect &rect) {
            return QStyle::visualRect(layoutDirection(), contentsRect(), rect);
        };
        drawAvatar(painter, visual(QRect(0, 0, diameter, diameter)), monogram(name), palette());
        const int start = diameter + avatarGap;
        auto heading = font();
        heading.setWeight(QFont::DemiBold);
        painter.setFont(heading);
        const QRect row(start, 0, qMax(0, width() - start), line);
        painter.setPen(palette().windowText().color());
        painter.drawText(visual(row), Qt::AlignLeading | Qt::AlignVCenter,
                         painter.fontMetrics().elidedText(name, Qt::ElideRight, row.width()));
        painter.setFont(font());
        painter.setPen(palette().placeholderText().color());
        painter.drawText(visual(row.translated(0, line)), Qt::AlignLeading | Qt::AlignVCenter,
                         fontMetrics().elidedText(text().mid(split + 1), Qt::ElideRight, row.width()));
    }
};

void setTextColorRole(QTextCharFormat &format, const QPalette &palette, QPalette::ColorRole role) {
    format.setProperty(colorRoleProperty, int(role));
    format.setForeground(palette.brush(role));
}

QScrollArea *watchScroller(QWidget *content) {
    QScrollArea *flow = nullptr;
    for (auto *parent = content->parentWidget(); parent; parent = parent->parentWidget()) {
        if (auto *scroll = qobject_cast<QScrollArea *>(parent)) {
            if (scroll->objectName() == "watchScroll" && scroll->verticalScrollBar()->maximum() > 0)
                return scroll;
            if (scroll->objectName() == "flowWatch")
                flow = scroll;
        }
        if (parent->isWindow())
            break;
    }
    return flow;
}

bool scrollWatchKey(QWidget *content, QKeyEvent *key) {
    if (key->modifiers())
        return false;
    QAbstractSlider::SliderAction action;
    switch (key->key()) {
    case Qt::Key_Home: action = QAbstractSlider::SliderToMinimum; break;
    case Qt::Key_End: action = QAbstractSlider::SliderToMaximum; break;
    case Qt::Key_PageUp: action = QAbstractSlider::SliderPageStepSub; break;
    case Qt::Key_PageDown: action = QAbstractSlider::SliderPageStepAdd; break;
    case Qt::Key_Up: action = QAbstractSlider::SliderSingleStepSub; break;
    case Qt::Key_Down: action = QAbstractSlider::SliderSingleStepAdd; break;
    default: return false;
    }
    auto *scroll = watchScroller(content);
    if (!scroll)
        return false;
    scroll->verticalScrollBar()->triggerAction(action);
    return true;
}

class CommentSort final : public QComboBox {
public:
    CommentSort() { setFocusPolicy(Qt::StrongFocus); }

private:
    void wheelEvent(QWheelEvent *event) override { event->ignore(); }
};

enum class PanelStyle { Plain, Description, Discussion };

class TextPanel final : public QTextBrowser {
public:
    explicit TextPanel(PanelStyle style) : style_(style) {
        if (style != PanelStyle::Description)
            enableTouchScroll(this);
        if (style != PanelStyle::Plain) {
            setFrameShape(QFrame::NoFrame);
            setStyleSheet("QTextBrowser, QTextBrowser:focus { background: transparent;"
                          " border: none; margin: 0; padding: 0; }");
            viewport()->setAutoFillBackground(false);
            document()->setDocumentMargin(0);
        }
    }

private:
    QRect avatarRect(const QTextBlock &block) const {
        const int diameter = 2 * fontMetrics().lineSpacing();
        return {isRightToLeft() ? viewport()->width() - diameter : 0, cursorRect(QTextCursor(block)).top(),
                diameter, diameter};
    }

    QUrl avatarAt(const QPoint &point) const {
        if (style_ != PanelStyle::Discussion || !viewport()->rect().contains(point))
            return {};
        const int x = isRightToLeft() ? viewport()->width() - 1 - point.x() : point.x();
        if (x >= 2 * fontMetrics().lineSpacing())
            return {};
        for (auto block = cursorForPosition(point).block(); block.isValid(); block = block.previous()) {
            const auto rect = avatarRect(block);
            if (rect.bottom() < point.y())
                break;
            if (rect.contains(point) && block.blockFormat().hasProperty(avatarProperty))
                return QUrl(block.blockFormat().stringProperty(authorLinkProperty));
        }
        return {};
    }

    void mousePressEvent(QMouseEvent *event) override {
        pressedAvatar_ = event->button() == Qt::LeftButton ? avatarAt(event->pos()) : QUrl();
        if (pressedAvatar_.isEmpty())
            QTextBrowser::mousePressEvent(event);
    }

    void mouseMoveEvent(QMouseEvent *event) override {
        if (pressedAvatar_.isEmpty())
            QTextBrowser::mouseMoveEvent(event);
        if (!avatarAt(event->pos()).isEmpty())
            viewport()->setCursor(Qt::PointingHandCursor);
    }

    void mouseReleaseEvent(QMouseEvent *event) override {
        const auto pressed = std::exchange(pressedAvatar_, QUrl());
        if (pressed.isEmpty())
            QTextBrowser::mouseReleaseEvent(event);
        else if (event->button() == Qt::LeftButton && pressed == avatarAt(event->pos()))
            emit anchorClicked(pressed);
    }

    void paintEvent(QPaintEvent *event) override {
        QTextBrowser::paintEvent(event);
        if (style_ != PanelStyle::Discussion)
            return;
        QPainter painter(viewport());
        const int diameter = 2 * fontMetrics().lineSpacing();
        const auto first = cursorForPosition(QPoint(0, event->rect().top() - diameter)).block();
        for (auto block = first; block.isValid(); block = block.next()) {
            const auto rect = avatarRect(block);
            if (rect.top() > event->rect().bottom())
                break;
            const auto glyph = block.blockFormat().stringProperty(avatarProperty);
            if (!glyph.isEmpty())
                drawAvatar(painter, rect, glyph, palette());
        }
    }

    void changeEvent(QEvent *event) override {
        QTextBrowser::changeEvent(event);
        if (style_ == PanelStyle::Plain || event->type() != QEvent::PaletteChange || document()->isEmpty())
            return;
        QTextCursor cursor(document());
        cursor.beginEditBlock();
        for (auto block = document()->begin(); block.isValid(); block = block.next()) {
            for (auto it = block.begin(); !it.atEnd(); ++it) {
                const auto fragment = it.fragment();
                auto format = fragment.charFormat();
                if (!format.hasProperty(colorRoleProperty))
                    continue;
                const auto role = static_cast<QPalette::ColorRole>(format.intProperty(colorRoleProperty));
                format.setForeground(palette().brush(role));
                cursor.setPosition(fragment.position());
                cursor.setPosition(fragment.position() + fragment.length(), QTextCursor::KeepAnchor);
                cursor.setCharFormat(format);
            }
        }
        cursor.endEditBlock();
    }

    void resizeEvent(QResizeEvent *event) override {
        QTextBrowser::resizeEvent(event);
        if (verticalScrollBarPolicy() == Qt::ScrollBarAlwaysOff)
            verticalScrollBar()->setValue(0);
    }

    void keyPressEvent(QKeyEvent *event) override {
        if (style_ == PanelStyle::Description && verticalScrollBarPolicy() == Qt::ScrollBarAlwaysOff
            && scrollWatchKey(this, event))
            return;
        QTextBrowser::keyPressEvent(event);
    }

    void wheelEvent(QWheelEvent *event) override {
        if (verticalScrollBarPolicy() == Qt::ScrollBarAlwaysOff || !verticalScrollBar()->maximum())
            event->ignore();
        else
            QTextBrowser::wheelEvent(event);
    }

    PanelStyle style_;
    QUrl pressedAvatar_;
};

QTextBrowser *textPanel(const QString &name, PanelStyle style = PanelStyle::Plain) {
    auto *panel = new TextPanel(style);
    panel->setAccessibleName(name);
    panel->setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Preferred);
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

QTextCharFormat readingLink(const QString &href, const QPalette &palette) {
    auto format = linkFormat(href);
    format.setFontUnderline(false);
    setTextColorRole(format, palette, QPalette::Link);
    return format;
}

void insertTimestamps(QTextCursor &cursor, const QString &text, qint64 duration, const QPalette &palette) {
    if (!text.contains(':')) {
        cursor.insertText(text, QTextCharFormat());
        return;
    }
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
        cursor.insertText(match.captured(), readingLink("timestamp:" + QString::number(ms), palette));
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
    if (!text.contains(':') && !text.contains('/'))
        return -1;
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

bool sameWatchVideo(const MediaItem &current, const MediaItem &next) {
    return current.kind == Kind::Video && next.kind == Kind::Video && !current.id.isEmpty()
        && current.id == next.id && current.instanceId == next.instanceId
        && !current.url.isLocalFile() && !next.url.isLocalFile();
}

void cancel(App &app, quint64 &id) {
    if (id)
        app.cancel(std::exchange(id, 0));
}

bool hasTranscript(const MediaItem &item) {
    if (!remoteVideo(item))
        return false;
    const auto captions = item.extra.value("captions").toArray();
    return std::any_of(captions.begin(), captions.end(), [](const QJsonValue &entry) {
        return !entry.toObject().value("label").toString().trimmed().isEmpty();
    });
}

bool canDownloadVideo(const MediaItem &item) {
    return !item.live && !item.extra.value("isUpcoming").toBool();
}

QString preferredTranscript(const Store &store, const QJsonArray &captions) {
    const auto preferences = store.setting("playbackCaptions").toMap();
    const auto label = preferences.value("label").toString();
    const auto language = preferences.value("language").toString();
    QString first, match;
    for (const auto &entry : captions) {
        const auto caption = entry.toObject();
        const auto name = caption.value("label").toString().trimmed();
        if (name.isEmpty())
            continue;
        if (!preferences.value("remember").toBool())
            return name;
        if (first.isEmpty())
            first = name;
        if (!language.isEmpty() && language.compare(caption.value("languageCode").toString(), Qt::CaseInsensitive))
            continue;
        if (name == label)
            return name;
        if (!language.isEmpty() && match.isEmpty())
            match = name;
    }
    return match.isEmpty() ? first : match;
}

Query transcriptQuery(const MediaItem &item, const QString &label) {
    Query query;
    query.type = QueryType::Lyrics;
    query.id = item.id;
    query.instanceId = item.instanceId;
    query.options["label"] = label;
    return query;
}

void copyTranscriptLines(App &app, const QJsonArray &lines) {
    QStringList text;
    for (const auto &entry : lines) {
        const auto line = entry.toObject();
        const auto words = line.value("text").toString().simplified();
        if (line.value("startMs").toInteger(-1) >= 0 && !words.isEmpty() && (text.isEmpty() || text.last() != words))
            text.append(words);
    }
    if (text.isEmpty()) {
        app.notice(Details::tr("No transcript available."));
        return;
    }
    QApplication::clipboard()->setText(text.join('\n'));
    app.notice(Details::tr("Transcript copied"));
}

void readingCard(QWidget *card, QToolButton *heading) {
    card->setObjectName("watchReadingCard");
    card->setAttribute(Qt::WA_StyledBackground);
    card->layout()->setContentsMargins(12, 10, 12, 10);
    card->layout()->setSpacing(4);
    card->setStyleSheet("QWidget#watchReadingCard { background: palette(alternate-base); border-radius: 13px; }"
                        "QToolButton { background: transparent; border: 1px solid transparent;"
                        " border-radius: 8px; padding: 3px; }"
                        "QToolButton:hover { background: palette(button); }"
                        "QToolButton:focus { border-color: palette(highlight); }");
    heading->setCursor(Qt::PointingHandCursor);
}

QToolButton *sectionButton(const QString &label) {
    auto *button = new QToolButton;
    button->setText(label);
    button->setAccessibleName(label);
    button->setToolButtonStyle(Qt::ToolButtonTextBesideIcon);
    button->setCheckable(true);
    button->setAutoRaise(true);
    button->setArrowType(Qt::RightArrow);
    auto font = button->font();
    font.setWeight(QFont::DemiBold);
    button->setFont(font);
    QObject::connect(button, &QToolButton::toggled, button, [button](bool expanded) {
        button->setArrowType(expanded ? Qt::DownArrow : Qt::RightArrow);
    });
    return button;
}

}

class WatchSection final : public QWidget {
public:
    WatchSection(const QString &label, QWidget *content, QWidget *preview = nullptr, QWidget *tools = nullptr)
        : toggle(sectionButton(label)) {
        auto *layout = new QVBoxLayout(this);
        layout->setContentsMargins(0, 0, 0, 0);
        if (tools) {
            header_ = new QHBoxLayout;
            header_->addWidget(toggle, 0, Qt::AlignLeading);
            header_->addWidget(tools, 1);
            layout->addLayout(header_);
            tools->hide();
        } else {
            layout->addWidget(toggle, 0, Qt::AlignLeading);
        }
        if (preview) {
            layout->addWidget(preview);
            connect(toggle, &QToolButton::toggled, preview, &QWidget::setHidden);
        }
        layout->addWidget(content, 1);
        content->hide();
        connect(toggle, &QToolButton::toggled, content, &QWidget::setVisible);
    }

    QToolButton *toggle;

private:
    bool event(QEvent *event) override {
        if (header_ && (event->type() == QEvent::Resize || event->type() == QEvent::LayoutRequest)) {
            const int needed = toggle->sizeHint().width() + header_->spacing() + header_->itemAt(1)->minimumSize().width();
            header_->setDirection(width() < needed ? QBoxLayout::TopToBottom : QBoxLayout::LeftToRight);
        }
        return QWidget::event(event);
    }

    QBoxLayout *header_ = nullptr;
};

class ChapterList final : public QWidget {
public:
    explicit ChapterList(App &app) : app_(app) {
        auto *layout = new QBoxLayout(QBoxLayout::LeftToRight, this);
        layout->setContentsMargins(0, 0, 0, 0);
        auto *header = new QHBoxLayout;
        toggle_ = sectionButton(tr("Chapters"));
        header->addWidget(toggle_);
        current_ = new ElidedLabel;
        current_->setObjectName("watchCurrentChapter");
        header->addWidget(current_, 1);
        layout->addLayout(header);
        list_ = new QListWidget;
        list_->setAccessibleName(tr("Chapters"));
        list_->setObjectName("watchChapters");
        enableTouchScroll(list_);
        list_->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Fixed);
        list_->setMinimumWidth(1);
        list_->installEventFilter(this);
        list_->viewport()->installEventFilter(this);
        list_->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        list_->setHorizontalScrollMode(QAbstractItemView::ScrollPerPixel);
        list_->setVerticalScrollMode(QAbstractItemView::ScrollPerPixel);
        list_->setStyleSheet(QStringLiteral(
            "QListWidget { background: transparent; border: none; }"
            "QListWidget::item { background: palette(alternate-base); border-radius: 11px; padding: 3px %1px; }"
            "QListWidget::item:hover { background: palette(button); }"
            "QListWidget::item:selected { background: palette(highlight); color: palette(highlighted-text); }")
            .arg(chipPadding));
        layout->addWidget(list_, 1);
        connect(toggle_, &QToolButton::toggled, this, &ChapterList::arrange);
        connect(list_, &QListWidget::itemClicked, this, &ChapterList::jump);
        for (const auto key : {Qt::Key_Return, Qt::Key_Enter, Qt::Key_Space}) {
            auto *shortcut = new QShortcut(QKeySequence(key), list_);
            shortcut->setContext(Qt::WidgetShortcut);
            connect(shortcut, &QShortcut::activated, this, [this] { jump(list_->currentItem()); });
        }
    }

    void load(const MediaItem &item, bool inPlayer = false) {
        inPlayer_ = inPlayer;
        const bool refreshing = !starts_.isEmpty() && sameWatchVideo(item_, item);
        const bool available = !item.live && !item.extra.value("isUpcoming").toBool()
            && !profile::editedTimeline(item.extra);
        if (refreshing && available && item_.durationMs == item.durationMs
            && item_.extra.value("chapters") == item.extra.value("chapters")) {
            item_ = item;
            sync(app_.state());
            return;
        }
        item_ = item;
        starts_.clear();
        list_->clear();
        current_->clear();
        active_ = -1;
        if (!refreshing)
            toggle_->setChecked(false);
        if (available) {
            const auto chapters = item.extra.value("chapters").toArray();
            for (const auto &entry : chapters) {
                const auto chapter = entry.toObject();
                const auto start = chapter.value("startMs").toInteger(-1);
                if (start < 0 || (item.durationMs > 0 && start >= item.durationMs)
                    || (!starts_.isEmpty() && start <= starts_.last()))
                    continue;
                starts_.append(start);
                auto *row = new QListWidgetItem(list_);
                row->setData(Qt::UserRole, start);
                row->setData(Qt::UserRole + 1, chapter.value("title").toString().simplified());
            }
        }
        setVisible(!starts_.isEmpty());
        if (!starts_.isEmpty()) {
            arrange();
            sync(app_.state());
        }
    }

    void sync(const PlayerState &state) {
        if (starts_.isEmpty())
            return;
        const auto active = canSeekOriginal(state, item_)
            ? int(std::upper_bound(starts_.cbegin(), starts_.cend(), state.positionMs) - starts_.cbegin()) - 1
            : -1;
        if (active == active_)
            return;
        const bool browsing = list_->hasFocus() && list_->currentRow() != active_;
        active_ = active;
        if (!browsing)
            list_->setCurrentRow(active_);
        const auto *row = list_->item(active_);
        current_->setText(row ? row->text().simplified() : QString());
    }

private:
    bool eventFilter(QObject *watched, QEvent *event) override {
        if (inPlayer_ && watched == list_->viewport() && event->type() == QEvent::Wheel) {
            const auto *wheel = static_cast<QWheelEvent *>(event);
            if (wheel->pixelDelta().y() || wheel->angleDelta().y()) {
                event->ignore();
                return true;
            }
        }
        if (inPlayer_ && watched == list_ && toggle_->isChecked() && event->type() == QEvent::KeyRelease
            && list_->currentItem()) {
            if (auto *scroll = watchScroller(list_)) {
                const auto center = list_->visualItemRect(list_->currentItem()).center();
                const auto point = list_->viewport()->mapTo(scroll->widget(), center);
                scroll->ensureVisible(point.x(), point.y());
            }
        }
        if (watched == list_ && event->type() == QEvent::FocusOut && list_->currentRow() != active_)
            list_->setCurrentRow(active_);
        return QWidget::eventFilter(watched, event);
    }

    void jump(QListWidgetItem *row) {
        if (row)
            playTimestamp(app_, item_, QUrl("timestamp:" + row->data(Qt::UserRole).toString()));
    }

    void arrange() {
        const bool expanded = toggle_->isChecked();
        static_cast<QBoxLayout *>(layout())->setDirection(expanded ? QBoxLayout::TopToBottom : QBoxLayout::LeftToRight);
        current_->setVisible(expanded);
        const auto metrics = list_->fontMetrics();
        const auto line = metrics.lineSpacing();
        const auto gap = line / 8;
        const auto height = line + 10;
        const int textMargin = list_->style()->pixelMetric(QStyle::PM_FocusFrameHMargin, nullptr, list_) + 1;
        list_->setSpacing(gap);
        list_->setUniformItemSizes(expanded);
        list_->setFlow(expanded ? QListView::TopToBottom : QListView::LeftToRight);
        list_->setVerticalScrollBarPolicy(expanded ? Qt::ScrollBarAsNeeded : Qt::ScrollBarAlwaysOff);
        for (int i = 0; i < list_->count(); ++i) {
            auto *row = list_->item(i);
            const auto title = row->data(Qt::UserRole + 1).toString();
            const auto time = timecode(starts_.at(i));
            row->setText(time + "   " + title);
            row->setToolTip(Qt::convertFromPlainText(row->text()));
            const int width = expanded ? 1 : qMin(10 * line, metrics.horizontalAdvance(row->text())
                                                        + 2 * (chipPadding + textMargin));
            row->setSizeHint({width, height});
        }
        const int expandedRows = inPlayer_ ? list_->count() : qMin(list_->count(), 8);
        const int rows = expanded ? expandedRows : 1;
        list_->setFixedHeight(rows * (height + 2 * gap));
        if (active_ >= 0)
            list_->scrollToItem(list_->item(active_));
    }

    static constexpr int chipPadding = 9;
    App &app_;
    MediaItem item_;
    QToolButton *toggle_;
    QLabel *current_;
    QListWidget *list_;
    QList<qint64> starts_;
    int active_ = -1;
    bool inPlayer_ = false;
};

class CommentCover final : public QWidget {
public:
    CommentCover() {
        auto *layout = new QVBoxLayout(this);
        layout->setContentsMargins(12, 8, 12, 8);
        auto *label = new QLabel(tr("Comments hidden to avoid spoilers"));
        label->setAlignment(Qt::AlignCenter);
        label->setWordWrap(true);
        layout->addWidget(label);
        reveal = new QPushButton(tr("Reveal comments"));
        reveal->setObjectName("primary");
        reveal->setAccessibleDescription(label->text());
        reveal->setCursor(Qt::PointingHandCursor);
        layout->addWidget(reveal, 0, Qt::AlignHCenter);
    }

    QPushButton *reveal;

private:
    void paintEvent(QPaintEvent *) override {
        QPainter painter(this);
        painter.setRenderHint(QPainter::Antialiasing);
        const auto edge = QRectF(rect()).adjusted(0.5, 0.5, -0.5, -0.5);
        QPainterPath outline;
        outline.addRoundedRect(edge, 12, 12);
        painter.setClipPath(outline);
        const int blur = qMax(1, fontMetrics().height() / 2);
        QImage silhouettes(qMax(1, width() / blur), qMax(1, height() / blur), QImage::Format_ARGB32_Premultiplied);
        silhouettes.fill(Qt::transparent);
        QPainter rows(&silhouettes);
        if (isRightToLeft()) {
            rows.translate(silhouettes.width(), 0);
            rows.scale(-1, 1);
        }
        rows.setRenderHint(QPainter::Antialiasing);
        rows.setPen(Qt::NoPen);
        auto ghost = palette().text().color();
        ghost.setAlphaF(0.17);
        rows.setBrush(ghost);
        const auto line = silhouettes.height() / 2.0;
        for (int i = 0; i < 2; ++i) {
            const auto top = line * (i + 0.2);
            rows.drawEllipse(QRectF(1, top, 0.6 * line, 0.6 * line));
            rows.drawRect(QRectF(line, top, silhouettes.width() * 0.24, 1));
            rows.drawRect(QRectF(line, top + 0.4 * line, silhouettes.width() * (i ? 0.58 : 0.77), 1));
        }
        rows.end();
        painter.setRenderHint(QPainter::SmoothPixmapTransform);
        painter.drawImage(edge, silhouettes);
        auto tint = palette().highlight().color();
        auto frost = palette().button().color();
        QLinearGradient glass(edge.topLeft(), edge.bottomRight());
        tint.setAlphaF(0.22);
        glass.setColorAt(0, tint);
        glass.setColorAt(0.5, frost);
        tint.setAlphaF(0.12);
        glass.setColorAt(1, tint);
        painter.setPen(tint);
        painter.setBrush(glass);
        painter.drawPath(outline);
    }
};

class Discussion final : public QWidget {
public:
    Discussion(App &app, Details &owner, CommentPreview *preview = nullptr)
        : app_(app), owner_(owner), preview_(preview) {
        const bool replies = !preview;
        auto *layout = new QVBoxLayout(this);
        layout->setContentsMargins(0, 0, 0, 0);
        layout->setSpacing(6);
        tools_ = new QWidget(this);
        auto *toolbar = new QHBoxLayout(tools_);
        toolbar->setContentsMargins(0, 0, 0, 0);
        sort_ = new CommentSort;
        sort_->setAccessibleName(tr("Sort comments"));
        sort_->setCursor(Qt::PointingHandCursor);
        sort_->setStyleSheet("QComboBox { background: palette(button); border: 1px solid transparent;"
                             " border-radius: 12px; padding: 3px 10px; }"
                             "QComboBox:focus { border-color: palette(highlight); }"
                             "QComboBox:hover:enabled { background: palette(light); }");
        sort_->addItem(tr("Top comments"), "top");
        sort_->addItem(tr("Newest first"), "new");
        sort_->setVisible(!replies);
        status_ = new ElidedLabel;
        status_->setObjectName("muted");
        toolbar->addWidget(sort_);
        follow_ = new QPushButton(tr("Follow playback"));
        follow_->setCheckable(true);
        follow_->hide();
        toolbar->addWidget(follow_);
        toolbar->addWidget(status_, 1);
        if (replies)
            layout->addWidget(tools_);
        panel_ = textPanel(replies ? tr("Replies") : tr("Comments"), PanelStyle::Discussion);
        if (!replies) {
            preview_->installEventFilter(this);
            setFocusProxy(sort_);
            const auto fit = [this] {
                const int line = panel_->fontMetrics().lineSpacing();
                const int limit = timed() ? maxVisibleLines * line : QWIDGETSIZE_MAX;
                panel_->setFixedHeight(qCeil(qBound<qreal>(line, panel_->document()->size().height(), limit)));
            };
            connect(panel_->document()->documentLayout(), &QAbstractTextDocumentLayout::documentSizeChanged,
                    panel_, fit);
            fit();
        }
        layout->addWidget(panel_, 1);
        more_ = new QPushButton;
        more_->hide();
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
        connect(sort_, &QComboBox::currentIndexChanged, this, [this] {
            if (query_.id.isEmpty())
                return;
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
        if (preview_) {
            preview_->clear();
            hasProviderCount_ = false;
            setCommentCount(-1);
        }
        if (thread_)
            thread_->close();
        query_ = {};
        item_ = {};
        resetRows();
        sort_->setCurrentIndex(0);
        sort_->removeItem(sort_->findData("timed"));
        sort_->setEnabled(false);
        more_->hide();
    }

    QWidget *tools() const { return tools_; }

    void setHeading(QToolButton *heading) {
        heading_ = heading;
        auto font = heading->font();
        font.setWeight(QFont::Bold);
        font.setPointSizeF(fontInfo().pointSizeF() * 1.2);
        heading->setFont(font);
        heading->setCursor(Qt::PointingHandCursor);
        heading->setStyleSheet("QToolButton { background: transparent; border: 1px solid transparent;"
                               " border-radius: 10px; padding: 4px; }"
                               "QToolButton:hover { background: palette(button); }"
                               "QToolButton:focus { border-color: palette(highlight); }");
    }

    void showTools(bool expanded) {
        tools_->setVisible(expanded && !isHidden());
    }

    void waitForPlayback() {
        if (query_.id.isEmpty() && panel_->document()->isEmpty())
            panel_->setPlainText(tr("Start playback to load comments."));
    }

    void load(const MediaItem &item, const QString &continuation = {}) {
        if (!query_.id.isEmpty() || item.id.isEmpty())
            return;
        query_.id = item.id;
        sort_->setEnabled(true);
        updateMedia(item);
        query_.type = QueryType::Comments;
        query_.instanceId = item.instanceId;
        query_.continuation = continuation;
        request();
    }

    void updateMedia(const MediaItem &item) {
        if (query_.id.isEmpty() || query_.id != item.id)
            return;
        if (!hasProviderCount_)
            setCommentCount(item.extra.value("commentCount").toInteger(-1));
        if (item.durationMs != item_.durationMs)
            clearIndex();
        item_ = item;
        const bool available = !sort_->isHidden() && item.kind == Kind::Video && item.durationMs > 0
            && !item.live && !item.extra.value("isUpcoming").toBool();
        const auto index = sort_->findData("timed");
        if (available && index < 0)
            sort_->addItem(tr("Timed"), "timed");
        if (!available && index >= 0) {
            if (timed())
                sort_->setCurrentIndex(0);
            sort_->removeItem(index);
        }
        if (timed() && query_.page > 1)
            render(0);
    }

private:
    static constexpr int maxVisibleLines = 16;

    void setCommentCount(qint64 count) {
        if (!heading_)
            return;
        const auto text = count < 0 ? tr("Comments") : tr("%1 Comments").arg(locale().toString(count));
        heading_->setText(text);
        heading_->setAccessibleDescription(count < 0 ? QString() : text);
    }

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
        if (watched == preview_ && (event->type() == QEvent::MouseButtonPress
                                    || event->type() == QEvent::MouseButtonRelease)) {
            const auto *mouse = static_cast<QMouseEvent *>(event);
            if (mouse->button() == Qt::LeftButton) {
                const bool author = !rows_.isEmpty() && !rows_.first().authorId.isEmpty()
                    && preview_->onAuthor(mouse->pos());
                if (event->type() == QEvent::MouseButtonPress) {
                    previewAuthorPressed_ = author;
                } else {
                    const bool pressed = std::exchange(previewAuthorPressed_, false);
                    if (pressed != author)
                        return true;
                    if (author) {
                        emit owner_.activated(commentChannel(rows_.first()));
                        return true;
                    }
                }
            }
        }
        if (watched == panel_ && event->type() == QEvent::KeyPress && !timed()
            && scrollWatchKey(panel_, static_cast<QKeyEvent *>(event)))
            return true;
        if (watched == panel_ && event->type() == QEvent::KeyRelease && !timed() && panel_->hasFocus()) {
            const auto key = static_cast<QKeyEvent *>(event)->key();
            if ((key == Qt::Key_Tab || key == Qt::Key_Backtab) && panel_->textCursor().hasSelection()) {
                if (auto *scroll = watchScroller(panel_)) {
                    const auto point = panel_->viewport()->mapTo(scroll->widget(), panel_->cursorRect().center());
                    scroll->ensureVisible(point.x(), point.y());
                }
            }
        }
        if (follow_->isChecked()) {
            if (event->type() == QEvent::Wheel || event->type() == QEvent::Scroll)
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
            return readingLink("timestamp:" + QString::number(ms), panel_->palette());
        QTextCharFormat format;
        setTextColorRole(format, panel_->palette(), QPalette::PlaceholderText);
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
        previewAuthorPressed_ = false;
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
        dialog->resize(width(), maxVisibleLines * fontMetrics().lineSpacing());
        auto *layout = new QVBoxLayout(dialog);
        auto *replies = new Discussion(app_, owner_);
        layout->addWidget(replies);
        connect(dialog, &QDialog::finished, replies, &Discussion::clear);
        auto origin = item_;
        origin.instanceId = query_.instanceId;
        replies->load(origin, continuation);
        thread_ = dialog;
        dialog->open();
    }

    void request() {
        if (pending_)
            return;
        if (query_.page == 1)
            resetRows();
        status_->setText(tr("Loading…"));
        if (preview_ && query_.page == 1)
            preview_->setText(status_->text());
        status_->setToolTip({});
        more_->hide();
        query_.options["sort"] = providerSort();
        pending_ = app_.query(query_);
    }

    void receive(const Result &result) {
        const bool pinned = !item_.instanceId.isEmpty() && (!item_.isPublic || restrictedPlaybackOrigin(item_));
        const auto error = pinned && !matchesPinnedInstance(item_.instanceId, result, {})
            ? tr("This response came from a different instance.") : result.error;
        failed_ = !error.isEmpty();
        if (failed_) {
            if (preview_ && query_.page == 1)
                preview_->setText(error.simplified());
            status_->clear();
            if (query_.page == 1)
                panel_->setPlainText(error);
            else {
                status_->setText(error);
                status_->setToolTip(Qt::convertFromPlainText(error));
            }
            more_->setText(tr("Try again"));
            more_->show();
            return;
        }
        const auto count = result.extra.value("commentCount").toInteger(-1);
        if (count >= 0) {
            hasProviderCount_ = true;
            setCommentCount(count);
        }
        const auto from = rows_.size();
        for (const auto &comment : result.items) {
            if (comment.kind == Kind::Comment)
                rows_.append(comment);
        }
        if (preview_ && !from) {
            if (rows_.isEmpty())
                preview_->setText(tr("No comments yet"));
            else {
                const auto &first = rows_.constFirst();
                const auto author = commentAuthor(first);
                preview_->setText((author.isEmpty() ? QString() : author + "\n")
                                  + first.description.simplified());
            }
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

    MediaItem commentChannel(const MediaItem &comment) const {
        auto creator = creatorFor(comment);
        creator.title = commentAuthor(comment);
        if (creator.instanceId.isEmpty())
            creator.instanceId = query_.instanceId;
        preserveOrigin(creator, item_);
        return creator;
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
        const auto palette = panel_->palette();
        QTextCharFormat metadata;
        setTextColorRole(metadata, palette, QPalette::PlaceholderText);
        metadata.setFontPointSize(panel_->fontInfo().pointSizeF() * 0.92);
        QTextBlockFormat body;
        const int inset = 2 * panel_->fontMetrics().lineSpacing() + avatarGap;
        if (panel_->isRightToLeft())
            body.setRightMargin(inset);
        else
            body.setLeftMargin(inset);
        body.setTopMargin(4);
        body.setLineHeight(115, QTextBlockFormat::ProportionalHeight);
        QTextCursor cursor(panel_->document());
        cursor.movePosition(QTextCursor::End);
        cursor.beginEditBlock();
        for (qsizetype index = from; index < size; ++index) {
            auto *anchor = byTime ? &anchors_[index] : nullptr;
            const auto &comment = rows_.at(anchor ? anchor->row : index);
            const auto name = commentAuthor(comment);
            auto heading = body;
            heading.setLineHeight(100, QTextBlockFormat::ProportionalHeight);
            heading.setProperty(avatarProperty, monogram(name));
            if (!comment.authorId.isEmpty())
                heading.setProperty(authorLinkProperty, "author:" + QString::number(authors_.size()));
            heading.setTopMargin(cursor.atStart() ? 0 : panel_->fontMetrics().lineSpacing() + 4);
            if (cursor.atStart())
                cursor.setBlockFormat(heading);
            else
                cursor.insertBlock(heading, QTextCharFormat());
            if (anchor) {
                anchor->start = cursor.position();
                cursor.insertText(timecode(anchor->ms), timeFormat(anchor->ms, follow_->isEnabled()));
                cursor.insertText("   ", QTextCharFormat());
            }
            if (comment.authorId.isEmpty()) {
                QTextCharFormat author;
                author.setFontWeight(QFont::DemiBold);
                cursor.insertText(name, author);
            } else {
                cursor.insertText(name, readingLink(heading.stringProperty(authorLinkProperty), palette));
                authors_.append(commentChannel(comment));
            }
            const auto badge = [&](const char *key, const QString &text) {
                if (comment.extra.value(key).toBool())
                    cursor.insertText("   ·   " + text, metadata);
            };
            badge("authorVerified", tr("Verified"));
            badge("authorIsChannelOwner", tr("Creator"));
            badge("isPinned", tr("Pinned"));
            const auto published = comment.extra.value("publishedText").toString();
            if (!published.isEmpty())
                cursor.insertText("   ·   " + published.simplified(), metadata);
            badge("isEdited", tr("Edited"));
            cursor.insertBlock(body, QTextCharFormat());
            if (anchor)
                cursor.insertText(comment.description, QTextCharFormat());
            else
                insertTimestamps(cursor, comment.description, item_.durationMs, palette);
            const auto likes = comment.extra.value("likeCount").toInteger();
            const auto replies = comment.extra.value("replies").toObject();
            const auto token = replies.value("continuation").toString();
            const bool hasThread = !token.isEmpty() && !sort_->isHidden();
            if (likes > 0 || hasThread)
                cursor.insertBlock(body, QTextCharFormat());
            if (likes > 0)
                cursor.insertText(likes == 1 ? tr("1 like") : tr("%1 likes").arg(locale().toString(likes)), metadata);
            if (hasThread) {
                if (likes > 0)
                    cursor.insertText("     ", QTextCharFormat());
                const auto count = replies.value("replyCount").toInteger(-1);
                const auto label = count < 0 ? tr("View replies") : count == 1 ? tr("1 reply")
                    : tr("%1 replies").arg(locale().toString(count));
                cursor.insertText(label, readingLink("replies:" + QString::number(threads_.size()), palette));
                threads_.append(token);
            }
            if (anchor)
                anchor->end = cursor.position();
        }
        if (byTime && !size)
            cursor.insertText(tr("No valid timestamps in the loaded comments."));
        cursor.endEditBlock();
        if (!from && !byTime)
            panel_->moveCursor(QTextCursor::Start);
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
    CommentPreview *preview_;
    QToolButton *heading_ = nullptr;
    bool hasProviderCount_ = false;
    bool previewAuthorPressed_ = false;
    MediaItem item_;
    Query query_;
    quint64 pending_ = 0;
    QWidget *tools_;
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

class WatchActions final : public QWidget {
public:
    WatchActions(QPushButton *creator, QPushButton *play, QPushButton *subscribe, QLabel *stats, QToolButton *more)
        : creator_(creator), stats_(stats), more_(more) {
        row_ = new QBoxLayout(QBoxLayout::LeftToRight, this);
        row_->setContentsMargins(0, 0, 0, 0);
        identity_ = new QHBoxLayout;
        identity_->addWidget(creator, 0, Qt::AlignLeading);
        identity_->addWidget(play);
        identity_->addWidget(subscribe);
        identity_->addWidget(stats, 1);
        identity_->addStretch(0);
        row_->addLayout(identity_, 1);
        tools_ = new QHBoxLayout;
        tools_->setSpacing(6);
        tools_->addStretch();
        download = addButton(tr("Download"), tr("Download"));
        transcript = addButton(tr("Transcript"), tr("Open transcript…"));
        copy = addButton(tr("Copy"), tr("Copy transcript"));
        tools_->addWidget(more);
        row_->addLayout(tools_);
        setStyleSheet("QToolButton { background: palette(button); color: palette(button-text);"
                      " border: 1px solid transparent; border-radius: 16px; padding: 6px 10px; }"
                      "QToolButton::menu-indicator { image: none; }"
                      "QToolButton:hover { background: palette(light); }"
                      "QToolButton:focus { border-color: palette(highlight); }");
        refreshIcons();
    }

    void setVideo(const MediaItem &item, bool watch, QWidget *overview) {
        if (watch != (stats_->parentWidget() == overview)) {
            if (watch)
                static_cast<QVBoxLayout *>(overview->layout())->insertWidget(0, stats_);
            else
                identity_->addWidget(stats_, 1);
            stats_->setStyleSheet(watch ? "QLabel { color: palette(text); font-weight: 600; }" : "");
            more_->setText(watch ? QStringLiteral("•••") : tr("More"));
        }
        byline_.clear();
        initial_ = watch ? monogram(item.author) : QString();
        if (watch) {
            const auto count = item.extra.value("subCount").toInteger(-1);
            byline_ = item.extra.value("subCountText").toString().simplified();
            if (byline_.isEmpty() && count >= 0)
                byline_ = tr("%1 subscribers").arg(locale().toString(count));
        }
        creator_->setAccessibleDescription(byline_);
        refreshCreator();
    }

    bool setAvailable(bool canDownload, bool canRead) {
        if (download->isHidden() == !canDownload && transcript->isHidden() == !canRead)
            return false;
        download->setVisible(canDownload);
        transcript->setVisible(canRead);
        copy->setVisible(canRead);
        const auto measure = [this](Qt::ToolButtonStyle style) {
            int width = more_->sizeHint().width();
            for (auto *button : {download, transcript, copy}) {
                if (!button->isHidden()) {
                    button->setToolButtonStyle(style);
                    width += button->sizeHint().width() + tools_->spacing();
                }
            }
            return width;
        };
        compactWidth_ = measure(Qt::ToolButtonIconOnly);
        labelledWidth_ = measure(Qt::ToolButtonTextBesideIcon);
        return true;
    }

    void fit(int available, int fixedWidth, bool watch, const QString &name) {
        const int minimumName = creator_->isHidden() ? 0 : creator_->iconSize().width()
            + creator_->fontMetrics().horizontalAdvance("MMMMMM");
        const bool stack = watch && fixedWidth + minimumName + compactWidth_ > available;
        row_->setDirection(stack ? QBoxLayout::TopToBottom : QBoxLayout::LeftToRight);
        const int actionSpace = stack ? available : available - fixedWidth - minimumName;
        const auto style = labelledWidth_ > actionSpace ? Qt::ToolButtonIconOnly : Qt::ToolButtonTextBesideIcon;
        int toolHeight = more_->sizeHint().height();
        for (auto *button : {download, transcript, copy}) {
            button->setToolButtonStyle(style);
            if (!button->isHidden())
                toolHeight = qMax(toolHeight, button->sizeHint().height());
        }
        for (auto *button : {download, transcript, copy, more_})
            button->setMinimumHeight(toolHeight);
        const int toolWidth = style == Qt::ToolButtonIconOnly ? compactWidth_ : labelledWidth_;
        const int free = available - fixedWidth - (stack ? 0 : qMax(more_->sizeHint().width(), toolWidth));
        const int width = (watch || stats_->isHidden() ? free : qMin(free, available / 3))
            - (initial_.isEmpty() ? 0 : creator_->iconSize().width() + 4) - 10;
        const auto elide = [&](const QString &label) {
            return creator_->fontMetrics().elidedText(label, Qt::ElideRight, qMax(0, width));
        };
        auto text = elide(name);
        if (!byline_.isEmpty())
            text += "\n" + elide(byline_);
        creator_->setText(text.replace("&", "&&"));
    }

    QToolButton *download;
    QToolButton *transcript;
    QToolButton *copy;

private:
    QToolButton *addButton(const QString &label, const QString &name) {
        auto *button = new QToolButton;
        button->setText(label);
        button->setAccessibleName(name);
        button->setToolTip(name);
        button->setCursor(Qt::PointingHandCursor);
        button->hide();
        tools_->addWidget(button);
        return button;
    }

    void changeEvent(QEvent *event) override {
        QWidget::changeEvent(event);
        if (event->type() == QEvent::PaletteChange)
            refreshIcons();
    }

    void refreshCreator() {
        if (initial_.isEmpty()) {
            creator_->setIcon({});
            return;
        }
        const auto size = 2 * creator_->fontMetrics().lineSpacing();
        QPixmap image(size * 2, size * 2);
        image.setDevicePixelRatio(2);
        image.fill(Qt::transparent);
        QPainter painter(&image);
        drawAvatar(painter, {0, 0, size, size}, initial_, palette());
        painter.end();
        creator_->setIconSize({size, size});
        creator_->setIcon(image);
    }

    void refreshIcons() {
        refreshCreator();
        for (auto *button : {download, transcript, copy}) {
            QPixmap image(36, 36);
            image.setDevicePixelRatio(2);
            image.fill(Qt::transparent);
            QPainter painter(&image);
            painter.setRenderHint(QPainter::Antialiasing);
            painter.setPen(QPen(palette().buttonText(), 1.5, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
            if (button == download) {
                painter.drawLine(9, 2, 9, 12);
                painter.drawPolyline(QPolygon{{5, 8}, {9, 12}, {13, 8}});
                painter.drawLine(3, 15, 15, 15);
            } else if (button == transcript) {
                for (int y : {4, 9, 14}) {
                    painter.drawPoint(2, y);
                    painter.drawLine(6, y, 16, y);
                }
            } else {
                painter.drawRoundedRect(QRect(6, 6, 10, 10), 2, 2);
                painter.drawPolyline(QPolygon{{3, 12}, {2, 12}, {2, 2}, {12, 2}, {12, 3}});
            }
            painter.end();
            button->setIconSize({18, 18});
            button->setIcon(image);
        }
    }

    QPushButton *creator_;
    QLabel *stats_;
    QToolButton *more_;
    QBoxLayout *row_;
    QHBoxLayout *identity_;
    QHBoxLayout *tools_;
    int compactWidth_ = 0;
    int labelledWidth_ = 0;
    QString initial_;
    QString byline_;
};

Details::Details(App &app, QWidget *parent) : QWidget(parent), app_(app) {
    auto *outer = new QVBoxLayout(this);
    outer->setContentsMargins(0, 0, 0, 0);
    scroll_ = new QScrollArea;
    scroll_->setObjectName("flowWatch");
    enableTouchScroll(scroll_);
    scroll_->setWidgetResizable(true);
    scroll_->setFrameShape(QFrame::NoFrame);
    scroll_->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    scroll_->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Ignored);
    auto *body = new QWidget;
    body->setMinimumWidth(1);
    auto *layout = new QVBoxLayout(body);
    layout->setContentsMargins(10, 4, 10, 8);
    layout->setSpacing(5);
    scroll_->setWidget(body);
    outer->addWidget(scroll_);
    auto *header = new QHBoxLayout;
    artwork_ = new Artwork;
    artwork_->setObjectName("detailArtwork");
    header->addWidget(artwork_, 0, Qt::AlignVCenter);
    auto *summary = new QVBoxLayout;
    summary->setSpacing(1);
    title_ = new ElidedLabel;
    title_->setObjectName("title");
    title_->setStyleSheet("QLabel#title { font-size: 14pt; font-weight: 700; }");
    summary->addWidget(title_);
    creatorButton_ = new QPushButton;
    creatorButton_->setFlat(true);
    creatorButton_->setStyleSheet("QPushButton { padding: 3px 4px; font-weight: 600; }");
    creatorButton_->setCursor(Qt::PointingHandCursor);
    creatorButton_->setMinimumWidth(1);
    creatorButton_->setSizePolicy(QSizePolicy::Maximum, QSizePolicy::Preferred);
    connect(creatorButton_, &QPushButton::clicked, this, [this] {
        emit activated(creator_);
    });
    stats_ = new ElidedLabel;
    stats_->setObjectName("muted");

    playButton_ = new QPushButton(tr("Play"));
    playButton_->setIcon(style()->standardIcon(QStyle::SP_MediaPlay));
    playButton_->setObjectName("primary");
    connect(playButton_, &QPushButton::clicked, this, [this] {
        emit actionRequested("play", item_);
    });
    subscribeButton_ = new QPushButton;
    subscribeButton_->setObjectName("primary");
    connect(subscribeButton_, &QPushButton::clicked, this, [this] {
        emit subscribe(creator_, !app_.store().contains("subscriptions", creator_));
    });
    moreButton_ = new QToolButton;
    moreButton_->setText(tr("More"));
    moreButton_->setAccessibleName(tr("More actions"));
    moreButton_->setPopupMode(QToolButton::InstantPopup);
    for (auto *button : {playButton_, subscribeButton_}) {
        button->setCursor(Qt::PointingHandCursor);
        button->setStyleSheet("QPushButton { padding: 6px 12px; border-radius: 15px; }");
    }
    moreButton_->setCursor(Qt::PointingHandCursor);
    moreButton_->setToolTip(moreButton_->accessibleName());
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
            if (!inPlayer_ && hasTranscript(item_)) {
                auto *transcript = actions->addAction(tr("Open transcript…"), this, [this] {
                    openTranscript(TranscriptAction::Details);
                });
                transcript->setObjectName("showTranscript");
            }
            if (item_.kind == Kind::Song) {
                actions->addAction(tr("Lyrics…"), this, [this] {
                    if (item_.kind == Kind::Song)
                        emit PlaybackSources::forApp(app_).lyricsRequested(item_);
                });
            }
            if (item_.url.isLocalFile() || item_.kind == Kind::LocalAudio || item_.kind == Kind::LocalVideo)
                return;
            if (canDownloadVideo(item_))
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
    watchActions_ = new WatchActions(creatorButton_, playButton_, subscribeButton_, stats_, moreButton_);
    connect(watchActions_->download, &QToolButton::clicked, this, [this] {
        emit actionRequested("download", item_);
    });
    connect(watchActions_->transcript, &QToolButton::clicked, this, [this] {
        openTranscript(TranscriptAction::Player);
    });
    connect(watchActions_->copy, &QToolButton::clicked, this, [this] {
        openTranscript(TranscriptAction::Copy);
    });
    summary->addWidget(watchActions_);
    header->addLayout(summary, 1);
    layout->addLayout(header);

    tabs_ = new QTabWidget;
    tabs_->setDocumentMode(true);
    tabs_->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Ignored);
    tabs_->hide();
    layout->addWidget(tabs_, 1);
    description_ = textPanel(tr("Description"), PanelStyle::Description);
    catalog_ = new Catalog(app_);
    connect(catalog_, &Catalog::relatedHeightChanged, this, [this] {
        if (inPlayer_) {
            catalog_->setMinimumHeight(catalog_->relatedHeight());
            QMetaObject::invokeMethod(this, [this] {
                if (inPlayer_ && !related_->isHidden())
                    emit relatedAvailable();
            }, Qt::QueuedConnection);
        }
    });
    mediaTab_ = new QWidget;
    auto *media = new QVBoxLayout(mediaTab_);
    media->setContentsMargins(0, 0, 0, 0);
    channelTools_ = new QWidget;
    auto *tools = new QHBoxLayout(channelTools_);
    tools->setContentsMargins(0, 4, 0, 0);
    category_ = new QComboBox;
    category_->setAccessibleName(tr("Channel section"));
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
    auto *playlists = new QPushButton(tr("Playlists"));
    playlists->setCursor(Qt::PointingHandCursor);
    tools->addWidget(category_);
    tools->addWidget(sort_);
    tools->addWidget(playlists);
    tools->addWidget(search_, 1);
    connect(category_, &QComboBox::currentIndexChanged, playlists, [this, playlists] {
        playlists->setText(category_->currentData() == "playlists" ? tr("Videos") : tr("Playlists"));
    });
    connect(playlists, &QPushButton::clicked, this, [this] {
        const auto tab = category_->currentData() == "playlists" ? "videos" : "playlists";
        category_->setCurrentIndex(category_->findData(tab));
        search_->clear();
        browseChannel(tab);
    });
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
    auto *preview = new CommentPreview;
    preview->setObjectName("watchCommentPreview");
    preview->setAccessibleName(tr("Comment preview"));
    discussion_ = new Discussion(app_, *this, preview);
    auto *commentsBody = new QWidget;
    auto *commentsLayout = new QVBoxLayout(commentsBody);
    commentsLayout->setContentsMargins(0, 0, 0, 0);
    commentCover_ = new CommentCover;
    commentsLayout->addWidget(commentCover_);
    commentsLayout->addWidget(discussion_);
    comments_ = new WatchSection(tr("Comments"), commentsBody, preview, discussion_->tools());
    connect(comments_->toggle, &QToolButton::toggled, discussion_, &Discussion::showTools);
    comments_->layout()->setContentsMargins(0, 8, 0, 4);
    comments_->layout()->setSpacing(12);
    discussion_->setHeading(comments_->toggle);
    preview->setAction(comments_->toggle);
    connect(&app_, &App::windowRequested, this, [this](const QString &action) {
        if (action == "copy-transcript")
            openTranscript(TranscriptAction::Copy);
        else if (action == "show-transcript")
            openTranscript(TranscriptAction::Player);
    });
    connect(&app_.store(), &Store::profileAboutToChange, this, &Details::closeTranscript);
    connect(&app_, &App::accountSessionChanged, this, [this](const QString &instance) {
        if (instance == transcriptItem_.instanceId)
            closeTranscript();
    });
    overview_ = new QWidget;
    auto *details = new QVBoxLayout(overview_);
    details->setContentsMargins(0, 0, 0, 0);
    descriptionToggle_ = new QToolButton;
    descriptionToggle_->setAccessibleName(tr("Description"));
    descriptionToggle_->setToolTip(tr("Description"));
    descriptionToggle_->setText(tr("More"));
    descriptionToggle_->setToolButtonStyle(Qt::ToolButtonTextBesideIcon);
    descriptionToggle_->setCheckable(true);
    descriptionToggle_->setArrowType(Qt::DownArrow);
    descriptionToggle_->setStyleSheet("QToolButton { color: palette(link); background: palette(button);"
                                     " border-radius: 11px; padding: 4px; }"
                                     "QToolButton:hover { background: palette(light); }");
    readingCard(overview_, descriptionToggle_);
    auto *descriptionRow = new QHBoxLayout;
    descriptionRow->addWidget(description_, 1);
    descriptionRow->addWidget(descriptionToggle_, 0, Qt::AlignBottom);
    details->addLayout(descriptionRow);
    connect(descriptionToggle_, &QToolButton::toggled, this, [this](bool expanded) {
        descriptionToggle_->setText(expanded ? tr("Show less") : tr("More"));
        descriptionToggle_->setArrowType(expanded ? Qt::UpArrow : Qt::DownArrow);
        updateDescriptionHeight();
    });
    connect(description_->document()->documentLayout(), &QAbstractTextDocumentLayout::documentSizeChanged,
            this, &Details::updateDescriptionHeight);
    retryDescription_ = new QPushButton(tr("Try again"));
    connect(retryDescription_, &QPushButton::clicked, this, [this] {
        if (!channel_ || mediaQuery_.options.value("tab").toString().isEmpty()) {
            requestMedia();
            return;
        }
        Query profile;
        profile.type = mediaQuery_.type;
        profile.id = item_.id;
        profile.instanceId = item_.instanceId;
        retryDescription_->hide();
        description_->setPlainText(tr("Loading…"));
        channelProfileId_ = app_.query(profile);
    });
    details->addWidget(retryDescription_, 0, Qt::AlignHCenter);
    auto *notesPanel = new QWidget;
    auto *noteLayout = new QVBoxLayout(notesPanel);
    noteLayout->setContentsMargins(0, 4, 0, 0);
    notes_ = textPanel(tr("Video notes"));
    notes_->setMinimumHeight(fontMetrics().lineSpacing() * 6);
    auto *addNote = new QPushButton(tr("Add note"));
    noteLayout->addWidget(notes_);
    noteLayout->addWidget(addNote, 0, Qt::AlignLeading);
    chapters_ = new ChapterList(app_);
    notebook_ = new WatchSection(tr("Notes"), notesPanel);
    related_ = new WatchSection(tr("Related"), mediaTab_);
    related_->setObjectName("watchRelated");
    related_->toggle->setChecked(true);
    layout->addWidget(overview_);
    layout->addWidget(chapters_);
    layout->addWidget(comments_);
    layout->addWidget(notebook_);
    layout->addWidget(related_);
    layout->addStretch(1);
    connect(addNote, &QPushButton::clicked, this, [this] { editNote(); });
    connect(notes_, &QTextBrowser::anchorClicked, this, [this](const QUrl &url) {
        bool valid;
        const auto index = url.path().toInt(&valid);
        if (url.scheme() == "edit" && valid && index >= 0 && index < noteRows_.size())
            editNote(noteRows_.at(index));
        else
            playTimestamp(app_, item_, url);
    });
    connect(notebook_->toggle, &QToolButton::toggled, this, [this](bool expanded) {
        if (expanded)
            displayNotes();
    });
    connect(commentCover_->reveal, &QPushButton::clicked, this, [this] {
        if (comments_->isHidden() || commentCover_->isHidden() || !comments_->toggle->isChecked())
            return;
        commentCover_->hide();
        discussion_->show();
        discussion_->showTools(true);
        commentsPending_ = true;
        loadComments(app_.state());
        if (commentsPending_)
            comments_->toggle->setFocus(Qt::TabFocusReason);
        else
            discussion_->setFocus(Qt::TabFocusReason);
    });
    connect(comments_->toggle, &QToolButton::clicked, this, [this](bool expanded) {
        if (expanded) {
            loadComments(app_.state());
            QMetaObject::invokeMethod(this, [this, key = item_.key(), instance = item_.instanceId] {
                if (comments_->toggle->isChecked() && item_.key() == key && item_.instanceId == instance) {
                    if (auto *scroll = watchScroller(comments_))
                        scroll->verticalScrollBar()->setValue(comments_->mapTo(scroll->widget(), QPoint()).y());
                }
            }, Qt::QueuedConnection);
        }
    });
    connect(&app_, &App::stateChanged, this, &Details::updatePlayback);
    connect(&app_, &App::relatedChanged, this, [this] {
        if (!inPlayer_ || !related_->isHidden())
            return;
        const auto items = playingRelated();
        if (items.isEmpty())
            return;
        catalog_->setRelatedMode(item_.kind == Kind::Video, item_);
        catalog_->setPage({}, {}, items);
        related_->show();
        emit relatedAvailable();
    });
    connect(catalog_, &Catalog::activated, this, &Details::activated);
    connect(catalog_, &Catalog::actionRequested, this, &Details::actionRequested);
    connect(catalog_, &Catalog::playAllRequested, this, &Details::playAllRequested);
    connect(catalog_, &Catalog::retryRequested, this, &Details::requestMedia);
    connect(catalog_, &Catalog::moreRequested, this, &Details::requestMedia);
    connect(description_, &QTextBrowser::anchorClicked, this, [this](const QUrl &url) {
        if (!channel_)
            playTimestamp(app_, item_, url);
    });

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
        if (commentsAvailable_ && (key == "showComments" || key == "hideCommentsByDefault"))
            updateComments();
        if (key != "showThumbnails" || item_.id.isEmpty())
            return;
        showThumbnails_ = app_.store().setting(key, true).toBool();
        cancel(app_, imageId_);
        artwork_->reset(channel_, item_.title);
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
        if (collection == "notes" && notebook_->toggle->isChecked() && !item_.id.isEmpty())
            displayNotes();
        if (collection == "subscriptions") {
            updateSubscription();
            updateLayout();
        }
    });
}

void Details::clear() {
    awaitingVideoSource_ = false;
    commentsAvailable_ = false;
    commentsPending_ = false;
    inPlayer_ = false;
    cancel(app_, mediaId_);
    cancel(app_, channelProfileId_);
    cancel(app_, imageId_);
    if (!playerTranscript_)
        closeTranscript();
    moreButton_->menu()->close();
    watchActions_->setAvailable(false, false);
    if (noteEditor_)
        noteEditor_->reject();
    notes_->clear();
    noteRows_.clear();
    discussion_->clear();
    comments_->hide();
    comments_->toggle->setChecked(false);
    notebook_->toggle->setChecked(false);
    descriptionToggle_->setChecked(false);
    chapters_->load({});
    related_->hide();
    catalog_->setMinimumHeight(0);
    catalog_->setRelatedMode(false);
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
    retryDescription_->hide();
    scroll_->verticalScrollBar()->setValue(0);
}

void Details::showVideo(const MediaItem &item, bool inPlayer) {
    const auto &source = app_.source();
    if (awaitingVideoSource_ && inPlayer && sameWatchVideo(item_, item) && sameWatchVideo(item, source.item)
        && !source.url.isEmpty() && !source.url.isLocalFile()
        && (source.instanceId.isEmpty() || source.instanceId == item.instanceId)) {
        awaitingVideoSource_ = false;
        displayWatchVideo(item);
        return;
    }
    open(item, false, inPlayer);
}

void Details::showChannel(const MediaItem &item, const QVariantMap &state) {
    open(item, true, false);
    if (!mediaId_ || state.isEmpty())
        return;
    category_->setCurrentIndex(qMax(0, category_->findData(state.value("tab"))));
    sort_->setCurrentIndex(qMax(0, sort_->findData(state.value("sort"))));
    const auto tab = category_->currentData().toString();
    const auto search = state.value("search").toString().trimmed();
    search_->setText(search);
    if (!search.isEmpty())
        browseChannel("search", search);
    else if (tab != "videos" || sort_->currentData() != "newest")
        browseChannel(tab);
}

QVariantMap Details::channelState() const {
    if (!channel_ || item_.id.isEmpty())
        return {};
    return {{"tab", category_->currentData()}, {"sort", sort_->currentData()}, {"search", mediaQuery_.text}};
}

QWidget *Details::watchBody() const {
    return scroll_->widget();
}

QWidget *Details::relatedPane() const {
    return related_;
}

void Details::setRelatedDocked(bool docked) {
    if (relatedDocked_ == docked)
        return;
    relatedDocked_ = docked;
    related_->toggle->setVisible(!docked);
    auto *flow = static_cast<QVBoxLayout *>(scroll_->widget()->layout());
    if (docked) {
        related_->toggle->setChecked(true);
        flow->removeWidget(related_);
    } else {
        const bool visible = !related_->isHidden();
        flow->insertWidget(flow->count() - 1, related_);
        related_->setVisible(visible);
    }
    mediaTab_->setMinimumHeight(inPlayer_ || docked || channel_ ? 0 : fontMetrics().lineSpacing() * 20);
}

void Details::setChannelLayout(bool channel) {
    if (channel != channel_) {
        channel_ = channel;
        auto *flow = static_cast<QVBoxLayout *>(scroll_->widget()->layout());
        flow->setStretch(flow->count() - 1, channel ? 0 : 1);
        if (channel) {
            setRelatedDocked(false);
            tabs_->addTab(overview_, tr("About"));
            tabs_->addTab(mediaTab_, tr("Browse"));
            enableTouchScroll(description_);
            descriptionToggle_->hide();
            description_->setMinimumHeight(0);
            description_->setMaximumHeight(QWIDGETSIZE_MAX);
        } else {
            QScroller::scroller(description_->viewport())->stop();
            QScroller::ungrabGesture(description_->viewport());
            tabs_->clear();
            flow->insertWidget(flow->indexOf(chapters_), overview_);
            related_->layout()->addWidget(mediaTab_);
            overview_->show();
        }
        tabs_->setVisible(channel);
    }
    description_->setVerticalScrollBarPolicy(channel ? Qt::ScrollBarAsNeeded : Qt::ScrollBarAlwaysOff);
    mediaTab_->setMinimumHeight(inPlayer_ || channel || relatedDocked_ ? 0 : fontMetrics().lineSpacing() * 20);
    channelTools_->setVisible(channel);
    if (!channel) {
        related_->toggle->setChecked(true);
        mediaTab_->show();
    }
}

void Details::updatePlayback(const PlayerState &state) {
    if ((playerTranscript_ || copyAfterLoad_) && (state.item.kind != Kind::Video || state.item.id != transcriptItem_.id
        || state.item.instanceId != transcriptItem_.instanceId || state.item.url.isLocalFile()
        || app_.source().url.isLocalFile()
        || state.status == PlaybackStatus::Stopped || state.status == PlaybackStatus::Error)) {
        copyAfterLoad_ = false;
        if (playerTranscript_)
            closeTranscript();
    }
    if (inPlayer_) {
        const bool active = (state.status == PlaybackStatus::Playing || state.status == PlaybackStatus::Paused)
            && sameWatchVideo(item_, state.item) && !app_.source().url.isLocalFile();
        const bool download = active && canDownloadVideo(item_);
        const bool transcript = active && state.hasVideo && !state.casting && !item_.instanceId.isEmpty()
            && hasTranscript(state.item);
        if (watchActions_->setAvailable(download, transcript))
            updateLayout();
    }
    chapters_->sync(state);
    if (commentsPending_ && inPlayer_)
        loadComments(state);
}

void Details::updateComments() {
    const auto &store = app_.store();
    const bool show = commentsAvailable_ && store.setting("showComments", true).toBool();
    const bool covered = show && store.setting("hideCommentsByDefault", false).toBool();
    if (!show || covered)
        discussion_->clear();
    if (!show || comments_->isHidden())
        comments_->toggle->setChecked(show && inPlayer_);
    comments_->setVisible(show);
    commentCover_->setVisible(covered);
    discussion_->setVisible(show && !covered);
    discussion_->showTools(comments_->toggle->isChecked());
    commentsPending_ = show && !covered;
    loadComments(app_.state());
}

void Details::loadComments(const PlayerState &state) {
    if (!commentsPending_ || (!inPlayer_ && !comments_->toggle->isChecked()))
        return;
    if (inPlayer_ && (item_.kind != state.item.kind || item_.id != state.item.id
                      || item_.instanceId != state.item.instanceId
                      || (state.status != PlaybackStatus::Playing && state.status != PlaybackStatus::Paused))) {
        discussion_->waitForPlayback();
        return;
    }
    commentsPending_ = false;
    discussion_->load(item_);
}

void Details::updateDescriptionHeight() {
    if (channel_)
        return;
    const auto *document = description_->document();
    const int full = qCeil(document->size().height());
    const auto block = document->firstBlock().blockFormat();
    const int lines = inPlayer_ ? 3 : 2;
    const int preview = qCeil(lines * block.lineHeight(description_->fontMetrics().lineSpacing(), 1)
                              + 2 * document->documentMargin());
    const auto margins = description_->contentsMargins();
    const int frame = margins.top() + margins.bottom();
    descriptionToggle_->setVisible(full > preview);
    description_->setFixedHeight(frame + (descriptionToggle_->isChecked() ? full : qMin(full, preview)));
    description_->verticalScrollBar()->setValue(0);
}

void Details::open(const MediaItem &item, bool channel, bool inPlayer) {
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
    inPlayer_ = inPlayer;
    setChannelLayout(channel);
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
    const auto &store = app_.store();
    showThumbnails_ = store.setting("showThumbnails", true).toBool();
    if (channel_) {
        tabs_->setTabVisible(1, remote);
        tabs_->setCurrentIndex(remote ? 1 : 0);
        sort_->setVisible(remote);
    }
    commentsAvailable_ = remote && !channel_;
    updateComments();
    notebook_->setVisible(remote && !channel_);
    playButton_->setVisible(!inPlayer_ && !channel_ && !missingSource);
    moreButton_->setVisible(!missingSource);
    artwork_->reset(channel_, item_.title);
    if (inPlayer_ && remote) {
        const auto &state = app_.state();
        awaitingVideoSource_ = state.status == PlaybackStatus::Loading && app_.source().url.isEmpty()
            && sameWatchVideo(item_, state.item);
        displayWatchVideo(item_);
    } else {
        updateHeader();
        if (remote)
            requestMedia();
    }
}

void Details::displayWatchVideo(const MediaItem &item) {
    Result resolved;
    resolved.instanceId = item.instanceId;
    resolved.items.append(item);
    resolved.items += playingRelated();
    displayMedia(resolved);
    updatePlayback(app_.state());
}

Items Details::playingRelated() const {
    const auto &source = app_.source();
    if (source.item.id != item_.id || source.item.kind != item_.kind
        || source.item.instanceId != item_.instanceId || !app_.store().setting("showRelated", true).toBool())
        return {};
    Items items;
    const auto recommendations = source.extra.value("recommendations").toArray();
    for (const auto &entry : recommendations)
        items.append(MediaItem::fromJson(entry.toObject()));
    return items;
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
    watchActions_->setVideo(item_, inPlayer_, overview_);
    updateSubscription();

    updateLayout();
    updatePresentation();

    description_->clear();
    QTextCursor cursor(description_->document());
    cursor.beginEditBlock();
    QTextBlockFormat body;
    body.setLineHeight(120, QTextBlockFormat::ProportionalHeight);
    cursor.setBlockFormat(body);
    if (channel_)
        cursor.insertText(item_.description);
    else
        insertTimestamps(cursor, item_.description, item_.durationMs, description_->palette());
    if (cursor.atStart())
        cursor.insertText(tr("No description available."));
    cursor.endEditBlock();
    description_->moveCursor(QTextCursor::Start);
    updateDescriptionHeight();
    if (!channel_)
        chapters_->load(item_, inPlayer_);
    if (!playerTranscript_ && !transcriptItem_.id.isEmpty())
        updateTranscriptLanguages(item_);
}

void Details::updateTranscriptLanguages(const MediaItem &item) {
    const QSignalBlocker blocker(language_);
    const auto captions = item.extra.value("captions").toArray();
    const auto selected = language_->currentIndex() >= 0 ? language_->currentText()
                                                        : preferredTranscript(app_.store(), captions);
    language_->clear();
    for (const auto &entry : captions) {
        const auto label = entry.toObject().value("label").toString().trimmed();
        if (!label.isEmpty())
            language_->addItem(label);
    }
    if (!selected.isEmpty()) {
        language_->setCurrentText(selected);
        if (selected != language_->currentText())
            clearTranscript();
    }
    transcriptItem_ = item;
    if (language_->count() == 0)
        closeTranscript();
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
    const auto *flow = scroll_->widget()->layout();
    const int available = scroll_->viewport()->width() - flow->contentsMargins().left() - flow->contentsMargins().right();
    const int artHeight = qBound(80, qMin(height() / 4, available / 6), 180);
    const int artWidth = channel_ ? artHeight : artHeight * 16 / 9;
    const int buttons = moreButton_->sizeHint().width() + (playButton_->isHidden() ? 0 : playButton_->sizeHint().width())
        + (creator_.id.isEmpty() ? 0 : subscribeButton_->sizeHint().width());
    const int summarySpace = available - 3 * flow->spacing();
    const bool artworkFits = !inPlayer_ && showThumbnails_ && summarySpace - artWidth >= buttons;
    artwork_->setVisible(artworkFits);
    artwork_->setPreferredSize({artWidth, artHeight});
    if (!imageId_ && !artwork_->hasImageResult() && !item_.thumbnail.isEmpty() && artwork_->isVisible())
        imageId_ = app_.image(item_, channel_ ? QSize(320, 320) : QSize(640, 360));
    watchActions_->fit(summarySpace - (artworkFits ? artWidth : 0), buttons - moreButton_->sizeHint().width(),
                       inPlayer_, channel_ ? QString() : creator_.title);
}

void Details::browseChannel(const QString &tab, const QString &text) {
    if (mediaId_ && mediaQuery_.options.value("tab").toString().isEmpty())
        channelProfileId_ = std::exchange(mediaId_, 0);
    else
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

void Details::createTranscriptDialog() {
    transcriptDialog_ = new QDialog(this);
    transcriptDialog_->setObjectName("transcriptDialog");
    transcriptDialog_->setWindowTitle(tr("Transcript"));
    transcriptDialog_->resize(560, 420);
    auto *captionLayout = new QVBoxLayout(transcriptDialog_);
    language_ = new QComboBox;
    language_->setAccessibleName(tr("Transcript language"));
    language_->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
    transcript_ = textPanel(tr("Transcript"));
    transcript_->setMinimumHeight(fontMetrics().lineSpacing() * 10);
    retryTranscript_ = new QPushButton(tr("Try again"));
    auto *captionControls = new QDialogButtonBox(QDialogButtonBox::Close);
    copyTranscript_ = captionControls->addButton(tr("Copy transcript"), QDialogButtonBox::ActionRole);
    copyTranscript_->setObjectName("copyTranscriptText");
    exportTranscript_ = captionControls->addButton(tr("Export transcript…"), QDialogButtonBox::ActionRole);
    exportTranscript_->setObjectName("exportTranscript");
    captionLayout->addWidget(language_);
    captionLayout->addWidget(transcript_);
    captionLayout->addWidget(retryTranscript_, 0, Qt::AlignHCenter);
    captionLayout->addWidget(captionControls);
    connect(captionControls, &QDialogButtonBox::rejected, transcriptDialog_, &QDialog::reject);
    connect(transcriptDialog_, &QDialog::finished, this, [this] {
        if (transcriptId_ && !copyAfterLoad_)
            clearTranscript();
    });
    connect(copyTranscript_, &QPushButton::clicked, this, [this] {
        copyTranscriptLines(app_, transcriptLines_);
    });
    connect(transcript_, &QTextBrowser::anchorClicked, this, [this](const QUrl &url) {
        if (!transcriptItem_.id.isEmpty())
            playTimestamp(app_, transcriptItem_, url);
    });
    connect(retryTranscript_, &QPushButton::clicked, this, &Details::requestTranscript);
    connect(language_, &QComboBox::currentIndexChanged, this, &Details::requestTranscript);
    connect(exportTranscript_, &QPushButton::clicked, this, [this] {
        if (!transcriptLines_.isEmpty())
            emit PlaybackSources::forApp(app_).transcriptExportRequested(transcriptItem_, transcriptLines_, language_->currentText());
    });
    clearTranscript();
}

void Details::clearTranscript() {
    copyAfterLoad_ = false;
    cancel(app_, transcriptId_);
    transcriptLines_ = {};
    copyTranscript_->setEnabled(false);
    exportTranscript_->setEnabled(false);
    retryTranscript_->hide();
    transcript_->clear();
}

void Details::requestTranscript() {
    clearTranscript();
    if (transcriptItem_.id.isEmpty() || language_->currentIndex() < 0)
        return;
    transcript_->setPlainText(tr("Loading…"));
    transcriptId_ = app_.query(transcriptQuery(transcriptItem_, language_->currentText()));
}

void Details::closeTranscript() {
    if (!transcriptDialog_)
        return;
    transcriptDialog_->hide();
    clearTranscript();
    transcriptItem_ = {};
    playerTranscript_ = false;
    const QSignalBlocker blocker(language_);
    language_->clear();
}

void Details::openTranscript(TranscriptAction action) {
    const bool copy = action == TranscriptAction::Copy;
    const bool player = action != TranscriptAction::Details;
    const auto &item = player ? app_.state().item : item_;
    const auto status = app_.state().status;
    if (!remoteVideo(item) || (item.instanceId.isEmpty() && (player || restrictedPlaybackOrigin(item)))
        || (player && (item.kind != Kind::Video || app_.source().url.isLocalFile()
            || status == PlaybackStatus::Stopped || status == PlaybackStatus::Error))) {
        app_.notice(tr("No transcript available."));
        return;
    }
    if (!transcriptDialog_)
        createTranscriptDialog();
    else if (item.id != transcriptItem_.id || item.kind != transcriptItem_.kind
        || item.instanceId != transcriptItem_.instanceId)
        closeTranscript();
    updateTranscriptLanguages(item);
    if (language_->currentIndex() < 0) {
        app_.notice(tr("No transcript available."));
        return;
    }
    playerTranscript_ = player;
    if (!copy) {
        transcriptDialog_->show();
        transcriptDialog_->raise();
        transcriptDialog_->activateWindow();
    }
    if (!transcriptLines_.isEmpty()) {
        if (copy)
            copyTranscriptLines(app_, transcriptLines_);
        else if (transcript_->document()->isEmpty())
            displayTranscript(transcriptLines_);
        return;
    }
    if (!transcriptId_)
        requestTranscript();
    if (copy && !copyAfterLoad_) {
        copyAfterLoad_ = true;
        app_.notice(tr("Loading transcript…"));
    }
}

void Details::receive(quint64 id, const Result &result) {
    if (id && id == mediaId_) {
        mediaId_ = 0;
        displayMedia(result);
    } else if (id && id == channelProfileId_) {
        channelProfileId_ = 0;
        displayMedia(result, true);
    } else if (id && id == transcriptId_) {
        transcriptId_ = 0;
        const auto instance = transcriptItem_.instanceId;
        const auto label = language_->currentText();
        const auto receivedLabel = result.extra.value("label").toString().trimmed();
        auto error = result.error;
        if (!instance.isEmpty() && !matchesPinnedInstance(instance, result, {}))
            error = tr("This response came from a different instance.");
        else if (!receivedLabel.isEmpty() && receivedLabel != label)
            error = tr("The selected transcript language is unavailable.");
        const auto lines = result.extra.value("lines").toArray();
        displayTranscript(lines, error);
        if (std::exchange(copyAfterLoad_, false)) {
            if (!error.isEmpty())
                app_.notice(error);
            else
                copyTranscriptLines(app_, lines);
        }
    }
}

void Details::displayMedia(const Result &result, bool profileOnly) {
    const auto section = profileOnly ? QString() : mediaQuery_.options.value("tab").toString();
    const bool first = profileOnly || mediaQuery_.page == 1;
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
        if (!profileOnly)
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
        retryDescription_->hide();
        if (detail.id == item_.id && detail.kind == item_.kind) {
            if (!channel_)
                items.removeFirst();
            if (pinned && detail.instanceId.isEmpty())
                detail.instanceId = item_.instanceId;
            if (!playerTranscript_ && item_.instanceId != detail.instanceId)
                closeTranscript();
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
            const bool sameInstance = detail.instanceId == item_.instanceId;
            if (sameInstance && detail.thumbnail.isEmpty())
                detail.thumbnail = item_.thumbnail;
            if (!sameInstance || detail.thumbnail != item_.thumbnail) {
                cancel(app_, imageId_);
                artwork_->reset(channel_, detail.title);
            }
            item_ = detail;
            discussion_->updateMedia(item_);
        }
        updateHeader();
    }

    if (profileOnly)
        return;
    if (!channel_) {
        const bool show = !items.isEmpty() && app_.store().setting("showRelated", true).toBool();
        related_->setVisible(show);
        if (!show)
            return;
    }
    if (pinned || restrictedPlaybackOrigin(item_)) {
        for (auto &entry : items) {
            if (entry.instanceId.isEmpty())
                entry.instanceId = item_.instanceId;
            preserveOrigin(entry, item_);
            if (channel_ && (entry.kind == Kind::Playlist || entry.kind == Kind::Album) && authenticatedOrigin(item_.extra))
                entry.extra["fromChannel"] = true;
        }
    }
    if (first) {
        catalog_->setRelatedMode(!channel_ && item_.kind == Kind::Video, item_);
        catalog_->setPage({}, {}, items, item_.kind == Kind::Artist || item_.isAudio());
    } else {
        catalog_->appendItems(items);
    }
    const bool hasToken = !result.continuation.isEmpty() && mediaQuery_.continuation != result.continuation;
    const bool hasMore = section == "search" ? result.extra.value("hasMore").toBool(!items.isEmpty())
                                            : channel_ && hasToken;
    if (hasMore && section.isEmpty()) {
        mediaQuery_.options["tab"] = "videos";
        mediaQuery_.options["sort"] = sort_->currentData().toString();
    }
    catalog_->setHasMore(hasMore);
    if (!result.instanceId.isEmpty())
        mediaQuery_.instanceId = result.instanceId;
    mediaQuery_.continuation = result.continuation;
    ++mediaQuery_.page;
}

void Details::displayTranscript(const QJsonArray &lines, const QString &error) {
    if (!error.isEmpty()) {
        transcript_->setPlainText(error);
        retryTranscript_->show();
        return;
    }
    transcript_->clear();
    if (!transcriptDialog_->isVisible()) {
        transcriptLines_ = lines;
        return;
    }
    QTextCursor cursor(transcript_->document());
    cursor.beginEditBlock();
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
        retryTranscript_->show();
    } else {
        transcriptLines_ = lines;
        copyTranscript_->setEnabled(true);
        exportTranscript_->setEnabled(true);
    }
    cursor.endEditBlock();
}

}
