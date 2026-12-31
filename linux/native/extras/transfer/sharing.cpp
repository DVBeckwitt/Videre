#include "sharing.h"
#include "core/app.h"
#include "files.h"
#include "panel.h"

#include <QApplication>
#include <QCheckBox>
#include <QClipboard>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QLabel>
#include <QLineEdit>
#include <QPainter>
#include <QPlainTextEdit>
#include <QPushButton>
#include <QRegularExpression>
#include <QUrlQuery>
#include <QVBoxLayout>

namespace videre::transfer {
namespace {
QString tr(const char *text) {
    return QCoreApplication::translate("Share", text);
}

bool instanceAddress(const QUrl &url) {
    if (!url.isValid() || url.host().isEmpty() || (url.scheme() != "https" && url.scheme() != "http"))
        return false;
    static const QRegularExpression official(
        R"((?:^|\.)(?:(?:youtube|google)(?:\.com(?:\.[a-z]{2})?|\.co\.[a-z]{2}|\.[a-z]{2})?|youtu\.be|yt\.be|g\.co|youtube-nocookie\.com|youtubeeducation\.com|youtubekids\.com|googleapis\.com|googlevideo\.com|ytimg\.com|ggpht\.com|googleusercontent\.com|gstatic\.com)\.*$)",
        QRegularExpression::CaseInsensitiveOption);
    return !official.match(url.host()).hasMatch();
}

struct CardColors {
    QColor background;
    QColor foreground;
    QColor accent;
};

const CardColors colors[] = {{QColor("#221733"), QColor("#faf7ff"), QColor("#bb9cf5")},
                             {QColor("#0d314d"), QColor("#ffffff"), QColor("#8ed6fb")},
                             {QColor("#11372e"), QColor("#f2fff4"), QColor("#87e8b2")},
                             {QColor("#fff0d6"), QColor("#361b12"), QColor("#a74424")}};

bool drawFitted(QPainter &painter, const QRect &area, const QString &text, int maxSize) {
    if (text.isEmpty())
        return true;
    const int flags = Qt::AlignVCenter | Qt::TextWordWrap | Qt::TextWrapAnywhere;
    QFont font = painter.font();
    font.setWeight(QFont::DemiBold);
    for (int size = maxSize; size >= 28; size -= 2) {
        font.setPixelSize(size);
        const auto bounds = QFontMetrics(font).boundingRect(area, flags, text);
        if (bounds.height() > area.height() || bounds.width() > area.width())
            continue;
        painter.setFont(font);
        painter.drawText(area, flags, text);
        return true;
    }
    return false;
}

QLabel *messageLabel(QWidget *parent) {
    auto *label = new QLabel(parent);
    label->setTextFormat(Qt::PlainText);
    label->setWordWrap(true);
    return label;
}
}

QUrl shareLink(const MediaItem &item, const QUrl &instance, bool youtube, qint64 seconds) {
    static const QRegularExpression video(R"(\A[A-Za-z0-9_-]{11}\z)");
    static const QRegularExpression channel(R"(\AUC[A-Za-z0-9_-]{22}\z)");
    static const QRegularExpression playlist(R"(\A[A-Za-z0-9_-]{1,256}\z)");
    if (!item.isPublic || (!youtube && !instanceAddress(instance)))
        return {};
    QUrl url;
    if (youtube) {
        url = QUrl("https://www.youtube.com");
    } else {
        url.setScheme(instance.scheme());
        url.setHost(instance.host());
        url.setPort(instance.port());
    }
    auto path = youtube ? QString() : instance.path(QUrl::FullyEncoded);
    if (!path.endsWith('/'))
        path += '/';
    QUrlQuery query;
    switch (item.kind) {
    case Kind::Video:
    case Kind::Song:
        if (!video.match(item.id).hasMatch())
            return {};
        path += "watch";
        query.addQueryItem("v", item.id);
        if (seconds >= 0)
            query.addQueryItem("t", QString::number(seconds));
        break;
    case Kind::Channel:
    case Kind::Artist:
        if (!channel.match(item.id).hasMatch())
            return {};
        path += "channel/" + item.id;
        break;
    case Kind::Playlist:
    case Kind::Album:
        if (item.id.startsWith("IVP") || !playlist.match(item.id).hasMatch())
            return {};
        path += "playlist";
        query.addQueryItem("list", item.id);
        break;
    default:
        return {};
    }
    url.setPath(path, QUrl::StrictMode);
    url.setQuery(query);
    return url;
}

QImage renderCard(const QString &text, const QString &attribution, int palette) {
    if (text.trimmed().isEmpty() || text.size() > 4096 || attribution.size() > 1024 || palette < 0 ||
        palette >= static_cast<int>(std::size(colors)))
        return {};
    QImage image(1080, 1080, QImage::Format_RGB32);
    const auto &color = colors[palette];
    image.fill(color.background);
    QPainter painter(&image);
    painter.setRenderHint(QPainter::TextAntialiasing);
    painter.setPen(color.accent);
    drawFitted(painter, QRect(72, 62, 936, 64), "Videre", 42);
    painter.fillRect(QRect(72, 154, 96, 6), color.accent);
    painter.setPen(color.foreground);
    if (!drawFitted(painter, QRect(72, 206, 936, attribution.isEmpty() ? 802 : 592), text, 76))
        return {};
    painter.setPen(color.accent);
    if (!drawFitted(painter, QRect(72, 848, 936, 160), attribution, 42))
        return {};
    painter.end();
    return image;
}

void showSharing(App &app, const MediaItem &item, QWidget *parent) {
    auto *dialog = new QDialog(parent);
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    dialog->setWindowTitle(tr("Share"));
    fitDialog(*dialog, QSize(450, 470));
    auto *frame = new QVBoxLayout(dialog);
    auto *panel = new DialogPanel(frame);
    auto *layout = panel->content();
    auto *status = messageLabel(dialog);
    auto &store = app.store();
    const auto profile = store.profileId();
    const auto current = [dialog, &store, profile] {
        return dialog->isVisible() && store.profileId() == profile;
    };
    QObject::connect(&store, &Store::profileAboutToChange, dialog, &QDialog::reject);
    QObject::connect(&store, &Store::instancesChanged, dialog, &QDialog::reject);

    const auto instances = store.instances();
    const auto instance = instances.isEmpty() ? QUrl() : instances.first().url;
    const auto &player = app.state();
    const bool hasTime = item.isPublic && player.item.key() == item.key() &&
                         (item.kind == Kind::Song || item.kind == Kind::Video) && player.positionMs > 0;
    const auto seconds = player.positionMs / 1000;
    auto *stamp =
        new QCheckBox(tr("Start at %1:%2").arg(seconds / 60).arg(seconds % 60, 2, 10, QChar('0')), dialog);
    stamp->setVisible(hasTime);
    layout->addWidget(stamp);
    auto copy = [current, status](const QString &text) {
        if (!current())
            return;
        QApplication::clipboard()->setText(text);
        status->setText(tr("Copied to clipboard."));
    };
    for (bool youtube : {false, true}) {
        const auto url = shareLink(item, instance, youtube);
        if (url.isEmpty())
            continue;
        auto *row = new QHBoxLayout;
        auto *field = new QLineEdit(url.toString(QUrl::FullyEncoded), dialog);
        field->setReadOnly(true);
        field->setAccessibleName(youtube ? tr("YouTube link") : tr("Invidious link"));
        auto *button = new QPushButton(youtube ? tr("Copy YouTube link") : tr("Copy Invidious link"), dialog);
        QObject::connect(stamp, &QCheckBox::toggled, field, [=](bool enabled) {
            field->setText(
                shareLink(item, instance, youtube, enabled ? seconds : -1).toString(QUrl::FullyEncoded));
        });
        QObject::connect(button, &QPushButton::clicked, field, [=] { copy(field->text()); });
        row->addWidget(field, 1);
        row->addWidget(button);
        layout->addLayout(row);
    }

    const auto selected = item.extra.value("shareText").toString().trimmed();
    const bool lyrics = item.extra.value("shareAsLyrics").toBool();
    const auto text = selected.isEmpty() ? item.title : selected;
    QStringList labels;
    if (!selected.isEmpty() && !item.title.isEmpty())
        labels.append(item.title);
    if (!item.author.isEmpty())
        labels.append(item.author);
    const auto attribution = labels.join(" · ");
    const auto message = attribution.isEmpty() ? text : text + "\n\n" + attribution;
    auto *preview = new QPlainTextEdit(dialog);
    preview->setReadOnly(true);
    preview->setPlainText(message);
    preview->setMaximumHeight(124);
    preview->setAccessibleName(tr("Text to share"));
    layout->addWidget(preview);

    auto *permission = new QCheckBox(tr("I have permission to share these lyrics"), dialog);
    permission->setVisible(lyrics);
    permission->setChecked(!lyrics);
    layout->addWidget(permission);
    auto *actions = new QHBoxLayout;
    auto *copyText = new QPushButton(tr("Copy text"), dialog);
    auto *saveText = new QPushButton(tr("Save text…"), dialog);
    auto *card = new QPushButton(tr("Create image"), dialog);
    actions->addWidget(copyText);
    actions->addWidget(saveText);
    actions->addWidget(card);
    layout->addLayout(actions);

    auto *imagePanel = new QWidget(dialog);
    auto *imageLayout = new QVBoxLayout(imagePanel);
    imageLayout->setContentsMargins(0, 0, 0, 0);
    auto *imagePreview = new QLabel(imagePanel);
    imagePreview->setAlignment(Qt::AlignCenter);
    auto *palette = new QComboBox(imagePanel);
    palette->addItems({tr("Violet"), tr("Ocean"), tr("Forest"), tr("Parchment")});
    palette->setAccessibleName(tr("Card colors"));
    auto *copyImage = new QPushButton(tr("Copy image"), imagePanel);
    auto *saveImage = new QPushButton(tr("Save image…"), imagePanel);
    auto *imageActions = new QHBoxLayout;
    imageActions->addWidget(palette);
    imageActions->addWidget(copyImage);
    imageActions->addWidget(saveImage);
    imageLayout->addWidget(imagePreview);
    imageLayout->addLayout(imageActions);
    imagePanel->hide();
    layout->addWidget(imagePanel);
    auto updatePermission = [=](bool allowed) {
        preview->setTextInteractionFlags(allowed ? Qt::TextSelectableByMouse | Qt::TextSelectableByKeyboard
                                                 : Qt::NoTextInteraction);
        copyText->setEnabled(allowed && !text.isEmpty());
        saveText->setEnabled(allowed && !text.isEmpty());
        card->setEnabled(allowed && !text.isEmpty());
        imagePanel->setEnabled(allowed);
    };
    updatePermission(permission->isChecked());
    QObject::connect(permission, &QCheckBox::toggled, dialog, updatePermission);

    const auto permitted = [=] { return current() && permission->isChecked(); };
    QObject::connect(copyText, &QPushButton::clicked, dialog, [=] {
        if (permitted())
            copy(message);
    });
    QObject::connect(saveText, &QPushButton::clicked, dialog, [=] {
        chooseDestination(dialog, "videre.txt", tr("Text (*.txt)"), [=](const QString &path) {
            QString error;
            status->setText(saveDocument(path, message.toUtf8(), permitted, error) ? tr("Text saved.")
                                                                                   : error);
        });
    });
    auto image = std::make_shared<QImage>();
    const auto draw = [=] {
        *image = renderCard(text, attribution, palette->currentIndex());
        const bool ready = !image->isNull();
        copyImage->setEnabled(ready);
        saveImage->setEnabled(ready);
        if (ready) {
            imagePreview->setPixmap(QPixmap::fromImage(image->scaledToWidth(224, Qt::SmoothTransformation)));
        } else {
            imagePreview->setText(tr("This text is too long for a card. Choose fewer lines."));
        }
        imagePanel->show();
        card->hide();
        dialog->adjustSize();
        panel->ensureWidgetVisible(saveImage);
    };
    QObject::connect(card, &QPushButton::clicked, dialog, draw);
    QObject::connect(palette, &QComboBox::currentIndexChanged, dialog, draw);
    QObject::connect(copyImage, &QPushButton::clicked, dialog, [=] {
        if (permitted()) {
            QApplication::clipboard()->setImage(*image);
            status->setText(tr("Image copied."));
        }
    });
    QObject::connect(saveImage, &QPushButton::clicked, dialog, [=] {
        chooseDestination(dialog, lyrics ? "videre-lyrics.png" : "videre-card.png", tr("PNG image (*.png)"),
                          [=](const QString &path) {
                              QString error;
                              status->setText(savePng(path, *image, permitted, error) ? tr("Image saved.")
                                                                                      : error);
                          });
    });
    auto *close = new QDialogButtonBox(QDialogButtonBox::Close, dialog);
    QObject::connect(close, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    layout->addWidget(status);
    frame->addWidget(close);
    dialog->open();
}
}
