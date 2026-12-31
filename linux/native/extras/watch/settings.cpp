#include "settings.h"
#include "core/publisher.h"
#include <QApplication>
#include <QCheckBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QLabel>
#include <QLineEdit>
#include <QPushButton>
#include <QScreen>
#include <QScrollArea>
#include <QStyle>
#include <QVBoxLayout>

namespace videre::watch {

QUrl serverBase(const QString &input) {
    const auto text = input.trimmed();
    if (text.isEmpty())
        return QUrl(defaultServer);
    auto url = publisherUrl(QUrl(text, QUrl::StrictMode));
    if (url.isEmpty() || url.hasQuery() || url.hasFragment() || !url.userInfo().isEmpty())
        return {};
    if (!url.path().endsWith('/'))
        url.setPath(url.path(QUrl::FullyEncoded) + '/', QUrl::StrictMode);
    return url;
}

Preferences preferences(const Store &store) {
    const auto value = QJsonObject::fromVariantMap(store.setting(preferenceKey).toMap());
    const bool titles = value["titles"].toBool();
    auto server = serverBase(value["server"].toString());
    if ((value["estimates"].toBool() && !value["server"].isString()) ||
        (server.scheme() == "http" && !value["http"].toBool()))
        server.clear();
    return {titles, titles && value["thumbnails"].toBool(), value["estimates"].toBool() && !server.isEmpty(),
            server};
}

namespace {
class SettingsDialog final : public QDialog {
public:
    explicit SettingsDialog(App &app) : QDialog(QApplication::activeWindow()), store(app.store()) {
        setWindowTitle(tr("Optional video services"));
        setObjectName("watchSettings");
        setAttribute(Qt::WA_DeleteOnClose);
        auto available = screen()->availableGeometry().size();
        available.rheight() -= style()->pixelMetric(QStyle::PM_TitleBarHeight);
        resize(QSize(530, 530).boundedTo(available));
        auto *frame = new QVBoxLayout(this);
        auto *scroll = new QScrollArea;
        scroll->setFrameShape(QFrame::NoFrame);
        scroll->setWidgetResizable(true);
        frame->addWidget(scroll, 1);
        auto *body = new QWidget;
        auto *layout = new QVBoxLayout(body);
        layout->setContentsMargins(0, 0, 0, 0);
        layout->setSizeConstraint(QLayout::SetMinAndMaxSize);
        auto note = [layout](const QString &text) {
            auto *view = new QLabel(text);
            view->setWordWrap(true);
            view->setTextFormat(Qt::PlainText);
            layout->addWidget(view);
        };
        auto option = [layout](const QString &name, const QString &text) {
            auto *box = new QCheckBox(text);
            box->setObjectName(name);
            layout->addWidget(box);
            return box;
        };
        note(tr("Choose which services may receive public video IDs in this profile. Incognito mode pauses "
                "these requests. The services use your profile’s proxy settings."));
        titles = option("useDeArrow", tr("Use DeArrow titles"));
        note(tr("Visible video cards and details send IDs to sponsor.ajay.app. The extra requests can slow "
                "browsing. Original titles stay in your library."));
        thumbnails = option("useDeArrowThumbnails", tr("Use DeArrow thumbnails"));
        note(tr("When artwork is visible, send the video ID and frame time to dearrow-thumb.ajay.app."));
        estimates = option("useDislikes", tr("Show Return YouTube Dislike estimates"));
        note(tr("Opening video details sends the video ID to the server below. Leave this field empty to use "
                "returnyoutubedislikeapi.com."));
        address = new QLineEdit;
        address->setObjectName("dislikeServer");
        address->setMaxLength(2048);
        address->setAccessibleName(tr("Dislike API base URL"));
        address->setPlaceholderText(defaultServer);
        layout->addWidget(address);
        insecure = option("allowDislikeHttp", tr("Allow unencrypted HTTP for this server"));
        error = new QLabel;
        error->setObjectName("watchError");
        error->setTextFormat(Qt::PlainText);
        error->setWordWrap(true);
        layout->addWidget(error);
        layout->addStretch();
        scroll->setWidget(body);
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Save | QDialogButtonBox::Cancel);
        frame->addWidget(buttons);
        buttons->button(QDialogButtonBox::Cancel)->setDefault(true);
        connect(buttons, &QDialogButtonBox::accepted, this, &SettingsDialog::save);
        connect(buttons, &QDialogButtonBox::rejected, this, &QDialog::reject);
        connect(&store, &Store::profileAboutToChange, this, &QDialog::reject);
        connect(&app, &QObject::destroyed, this, &QDialog::reject);
        const auto config = preferences(store);
        titles->setChecked(config.titles);
        thumbnails->setChecked(config.thumbnails);
        estimates->setChecked(config.estimates);
        if (config.server != QUrl(defaultServer))
            address->setText(config.server.toString(QUrl::FullyEncoded));
        insecure->setChecked(config.server.scheme() == "http");
        connect(titles, &QCheckBox::toggled, this, &SettingsDialog::refresh);
        connect(estimates, &QCheckBox::toggled, this, &SettingsDialog::refresh);
        connect(address, &QLineEdit::textChanged, this, [this] {
            insecure->setChecked(false);
            refresh();
        });
        refresh();
    }

private:
    Store &store;
    QCheckBox *titles;
    QCheckBox *thumbnails;
    QCheckBox *estimates;
    QCheckBox *insecure;
    QLineEdit *address;
    QLabel *error;

    void refresh() {
        error->clear();
        thumbnails->setEnabled(titles->isChecked());
        if (!titles->isChecked())
            thumbnails->setChecked(false);
        address->setEnabled(estimates->isChecked());
        insecure->setVisible(estimates->isChecked() && serverBase(address->text()).scheme() == "http");
    }

    void save() {
        const bool enabled = estimates->isChecked();
        const auto server = serverBase(address->text());
        if (enabled && server.isEmpty()) {
            error->setText(tr("Enter a server URL without credentials, query or fragment."));
            address->setFocus();
            return;
        }
        if (enabled && server.scheme() == "http" && !insecure->isChecked()) {
            error->setText(tr("HTTP exposes video IDs in transit. Use HTTPS or confirm HTTP above."));
            return;
        }
        const QVariantMap value{{"titles", titles->isChecked()},
                                {"thumbnails", thumbnails->isChecked()},
                                {"estimates", enabled},
                                {"http", enabled && server.scheme() == "http"},
                                {"server", enabled ? server.toString(QUrl::FullyEncoded) : QString()}};
        store.setSetting(preferenceKey, value);
        accept();
    }
};
}

QDialog *openSettings(App &app) {
    auto *dialog = new SettingsDialog(app);
    dialog->show();
    return dialog;
}
}
