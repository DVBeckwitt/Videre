#include "network/provider.h"

#include <QByteArrayView>
#include <QCheckBox>
#include <QClipboard>
#include <QDialog>
#include <QDialogButtonBox>
#include <QGuiApplication>
#include <QLabel>
#include <QLineEdit>
#include <QPushButton>
#include <QVBoxLayout>
#include <algorithm>

namespace videre {
namespace {

constexpr auto onionHost = "nerdvpneaggggfdiurknszkbmhvjndks5z5k3g5yp4nhphflh3n3boad.onion";
constexpr QByteArrayView keyPrefix("nvpn_");
constexpr qsizetype keyChars = 32;

QString tr(const char *text) {
    return QCoreApplication::translate("NerdVpnAccess", text);
}

}

bool providerInstance(const Instance &instance) {
    const auto &url = instance.url;
    const auto path = url.path(QUrl::FullyEncoded);
    if (instance.id.trimmed().isEmpty() || !url.isValid() || url.authority().contains('@') ||
        url.hasQuery() || url.hasFragment() || (!path.isEmpty() && path != "/"))
        return false;
    const bool https = url.scheme() == "https" && url.port(443) == 443;
    if (url.host() == onionHost)
        return https || (url.scheme() == "http" && url.port(80) == 80);
    return https && url.host() == "invidious.nerdvpn.de";
}

bool providerKeyValid(const QByteArray &key) {
    if (key.size() != keyPrefix.size() + keyChars || !QByteArrayView(key).startsWith(keyPrefix))
        return false;
    return std::all_of(key.cbegin() + keyPrefix.size(), key.cend(), [](char c) {
        return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
    });
}

Headers providerHeaders(const Instance &instance, const QByteArray &key) {
    if (!providerInstance(instance) || !providerKeyValid(key))
        return {};
    return {{"X-Invidious-Token", key}};
}

std::optional<ProviderChoice> editProvider(const Instance &instance, bool configured, QWidget *parent) {
    if (!providerInstance(instance))
        return std::nullopt;

    QDialog dialog(parent);
    dialog.setObjectName("providerSetup");
    dialog.setWindowTitle(tr("NerdVPN API access"));
    auto *layout = new QVBoxLayout(&dialog);
    auto *instructions = new QLabel(
        instance.url.host() == onionHost
            ? tr("Enable a Tor SOCKS5 proxy in Videre. Open this address in Tor Browser, sign in and enable "
                 "API access after approval. Paste the key below.")
            : tr("Open this address in your browser, sign in and enable API access after approval. "
                 "Paste the key below."));
    instructions->setWordWrap(true);
    layout->addWidget(instructions);

    auto preferences = instance.url;
    preferences.setPath("/preferences");
    preferences.setFragment("api-access");
    auto *link = new QHBoxLayout;
    auto *address = new QLineEdit(preferences.toString(QUrl::FullyEncoded));
    address->setObjectName("providerAddress");
    address->setAccessibleName(tr("NerdVPN preferences address"));
    address->setReadOnly(true);
    auto *copy = new QPushButton(tr("Copy address"));
    copy->setObjectName("copyProviderAddress");
    copy->setAutoDefault(false);
    link->addWidget(address, 1);
    link->addWidget(copy);
    layout->addLayout(link);
    QObject::connect(copy, &QPushButton::clicked, &dialog,
                     [address] { QGuiApplication::clipboard()->setText(address->text()); });

    auto *entry = new QLineEdit;
    entry->setObjectName("providerKey");
    entry->setEchoMode(QLineEdit::Password);
    entry->setInputMethodHints(Qt::ImhHiddenText | Qt::ImhSensitiveData | Qt::ImhNoPredictiveText |
                               Qt::ImhNoAutoUppercase);
    auto *label = new QLabel(configured ? tr("Replacement API key") : tr("API key"));
    label->setBuddy(entry);
    layout->addWidget(label);
    layout->addWidget(entry);

    auto *status = new QLabel;
    status->setWordWrap(true);
    layout->addWidget(status);
    auto *remember = new QCheckBox(tr("Remember the key in the desktop keyring"));
    remember->setObjectName("rememberProvider");
    layout->addWidget(remember);
    auto *scope = new QLabel(tr("The key enables browsing and playback for this account and address only. "
                                "Library sync is unavailable with an API key."));
    scope->setWordWrap(true);
    layout->addWidget(scope);

    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Cancel);
    auto *clear = buttons->addButton(tr("Clear key and disable access"), QDialogButtonBox::DestructiveRole);
    clear->setObjectName("clearProvider");
    clear->setEnabled(configured);
    clear->setAutoDefault(false);
    auto *apply = buttons->addButton(tr("Use key"), QDialogButtonBox::AcceptRole);
    apply->setObjectName("applyProvider");
    apply->setDefault(true);
    apply->setEnabled(false);
    layout->addWidget(buttons);

    const auto key = [entry] { return entry->text().trimmed().toUtf8(); };
    QObject::connect(entry, &QLineEdit::textChanged, &dialog, [=] {
        const auto value = key();
        const bool valid = providerKeyValid(value);
        apply->setEnabled(valid);
        status->setText(valid || value.isEmpty() ? QString()
                                                 : tr("Check the key format in NerdVPN preferences."));
    });
    std::optional<ProviderChoice> choice;
    QObject::connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
    QObject::connect(clear, &QPushButton::clicked, &dialog, [&] {
        choice = ProviderChoice{};
        dialog.accept();
    });
    QObject::connect(apply, &QPushButton::clicked, &dialog, [&] {
        const auto value = key();
        if (providerKeyValid(value)) {
            choice = ProviderChoice{value, remember->isChecked()};
            dialog.accept();
        }
    });
    entry->setFocus();
    if (dialog.exec() != QDialog::Accepted)
        return std::nullopt;
    return choice;
}

}
