#include "diagnostics.h"
#include "internal.h"
#include "models.h"
#include "core/app.h"

#include <QApplication>
#include <QCheckBox>
#include <QClipboard>
#include <QDialog>
#include <QDialogButtonBox>
#include <QLabel>
#include <QMainWindow>
#include <QPointer>
#include <QPushButton>
#include <QScrollArea>
#include <QScreen>
#include <QStyle>
#include <QVBoxLayout>

namespace videre::support {

void fitDialog(QDialog &dialog, const QSize &preferred) {
    const auto edge = dialog.style()->pixelMetric(QStyle::PM_LayoutLeftMargin, nullptr, &dialog);
    const auto title = dialog.style()->pixelMetric(QStyle::PM_TitleBarHeight, nullptr, &dialog);
    const auto screen = dialog.parentWidget()->screen()->availableGeometry().size();
    dialog.resize(preferred.boundedTo(screen - QSize(2 * edge, 2 * edge + title)));
}

QVBoxLayout *scrollPanel(QVBoxLayout *outer) {
    auto *area = new QScrollArea;
    area->setFrameShape(QFrame::NoFrame);
    area->setWidgetResizable(true);
    auto *content = new QWidget;
    auto *layout = new QVBoxLayout(content);
    layout->setAlignment(Qt::AlignTop);
    layout->setSizeConstraint(QLayout::SetMinAndMaxSize);
    layout->setContentsMargins(0, 0, 0, 0);
    area->setWidget(content);
    outer->addWidget(area, 1);
    return layout;
}

QLabel *paragraph(const QString &text) {
    auto *label = new QLabel(text);
    label->setWordWrap(true);
    label->setTextFormat(Qt::PlainText);
    label->setTextInteractionFlags(Qt::TextSelectableByMouse | Qt::TextSelectableByKeyboard);
    label->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
    return label;
}

namespace {

const QString installed = QStringLiteral(VIDERE_VERSION);

class Support final : public QObject {
    Q_DECLARE_TR_FUNCTIONS(Support)
public:
    Support(App &app, QMainWindow &window, const Network &network)
        : QObject(&window), app(app), window(window), network(network), diagnostics(app) {
        idleTimer.setSingleShot(true);
        connect(&idleTimer, &QTimer::timeout, this, [this] {
            const auto now = QDateTime::currentDateTimeUtc();
            if (status.checked.isValid() && now >= status.checked && now < status.checked.addDays(1))
                schedule();
            else if (canCheck())
                check(true);
        });
        connect(&app, &App::windowRequested, this, [this](const QString &action) {
            if (action == "feedback")
                show(feedback, [this] { return feedbackDialog(this->app, this->window, this->network); });
            else if (action == "updates")
                show(updates, [this] { return updatesDialog(); });
            else if (action == "diagnostics")
                show(events, [this] { return diagnostics.dialog(this->window); });
            else if (action == "release-notes")
                show(notes, [this] { return notesDialog(this->window); });
        });
        connect(&app.store(), &Store::profileAboutToChange, this, [this] {
            idleTimer.stop();
            cancel();
            for (const auto &dialog : {feedback, updates, events, notes})
                if (dialog)
                    dialog->reject();
        });
        connect(&app.store(), &Store::profileChanged, this, &Support::loadProfile);
        connect(&app.store(), &Store::settingChanged, this, [this](const QString &key) {
            if (key == automaticKey)
                loadProfile();
        });
        connect(qApp, &QGuiApplication::applicationStateChanged, this, &Support::schedule);
        connect(&app, &App::stateChanged, this, [this](const PlayerState &state) {
            if (state.status != playback) {
                playback = state.status;
                schedule();
            }
        });
        playback = app.state().status;
        loadProfile();
    }

private:
    template <typename Factory> void show(QPointer<QDialog> &target, Factory create) {
        if (target) {
            target->raise();
            target->activateWindow();
            return;
        }
        auto *dialog = create();
        target = dialog;
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        connect(dialog, &QDialog::finished, this, [&target, dialog] {
            if (target == dialog)
                target.clear();
        });
        if (dialog == updates)
            refresh();
        dialog->open();
    }

    void loadProfile() {
        failure.clear();
        try {
            const auto preference = app.store().setting(automaticKey, false);
            automatic = preference.metaType() == QMetaType::fromType<bool>() && preference.toBool();
            status = Update::read(app.store().setting(statusKey).toMap(), installed);
        } catch (const std::exception &) {
            automatic = false;
            status = {};
            failure = tr("Unable to read update settings for this profile.");
        }
        if (!automatic && background)
            cancel();
        refresh();
        schedule();
    }

    bool canCheck() const {
        return automatic && !pending && QGuiApplication::applicationState() == Qt::ApplicationActive &&
               (playback == PlaybackStatus::Stopped || playback == PlaybackStatus::Error) &&
               !releasesEndpoint(installed).isEmpty();
    }

    void schedule() {
        idleTimer.stop();
        if (canCheck())
            idleTimer.start(int(status.nextCheckMs(QDateTime::currentDateTimeUtc())));
    }

    QDialog *updatesDialog() {
        auto *dialog = new QDialog(&window);
        dialog->setWindowTitle(tr("Linux updates"));
        dialog->setObjectName("updatesDialog");
        fitDialog(*dialog, {520, 400});
        auto *outer = new QVBoxLayout(dialog);
        auto *panel = scrollPanel(outer);
        panel->addWidget(paragraph(tr("Installed version %1  ·  %2").arg(installed, linuxAsset())));
        panel->addWidget(paragraph(
            tr("Videre checks public releases on api.github.com through your configured connection. "
               "It compares versions on this device. No update is downloaded or installed automatically.")));
        enabled = new QCheckBox(tr("Check daily while idle in this profile"));
        enabled->setObjectName("automaticUpdates");
        panel->addWidget(enabled);
        connect(enabled, &QCheckBox::clicked, dialog, [this](bool value) {
            try {
                app.store().setSetting(automaticKey, value);
            } catch (const std::exception &) {
                failure = tr("Could not save your update preference.");
                refresh();
            }
        });
        checkButton = new QPushButton(tr("Check now"));
        checkButton->setObjectName("checkUpdates");
        panel->addWidget(checkButton, 0, Qt::AlignLeft);
        connect(checkButton, &QPushButton::clicked, dialog, [this] { check(false); });
        result = paragraph();
        result->setObjectName("updateResult");
        panel->addWidget(result);
        copy = new QPushButton(tr("Copy release link"));
        copy->setObjectName("copyRelease");
        panel->addWidget(copy, 0, Qt::AlignLeft);
        connect(copy, &QPushButton::clicked, dialog, [this] {
            const auto link = status.link();
            if (!link.isEmpty())
                QApplication::clipboard()->setText(link.toString());
        });
        auto *close = new QDialogButtonBox(QDialogButtonBox::Close);
        connect(close, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
        outer->addWidget(close);
        return dialog;
    }

    void refresh() {
        if (!updates)
            return;
        const bool supported = !releasesEndpoint(installed).isEmpty();
        enabled->setChecked(automatic);
        enabled->setEnabled(supported);
        checkButton->setEnabled(supported && !pending);
        copy->setVisible(!status.link().isEmpty());
        QStringList lines;
        if (!supported)
            lines << tr("No release channel matches this build.");
        else if (pending)
            lines << tr("Checking for Linux updates…");
        else if (!failure.isEmpty())
            lines << failure;
        else if (status.failed)
            lines << tr("The last check could not verify a Linux release.");
        else if (!status.checked.isValid())
            lines << tr("No checks yet.");
        else if (status.available.isEmpty())
            lines << tr("This build is up to date.");
        if (!status.available.isEmpty())
            lines << tr("Version %1 is available.").arg(status.available) << status.link().toString();
        if (status.checked.isValid())
            lines << tr("Last checked %1")
                         .arg(QLocale().toString(status.checked.toLocalTime(), QLocale::ShortFormat));
        result->setText(lines.join('\n'));
    }

    void cancel() {
        if (pending) {
            pending->cancel();
            pending = nullptr;
        }
    }

    void check(bool automaticCheck) {
        if (pending)
            return;
        idleTimer.stop();
        background = automaticCheck;
        pending = new Request(app.store(), network, this);
        connect(pending, &Request::finished, this, &Support::checked);
        refresh();
        pending->checkUpdates(installed);
    }

    void checked(const Response &response) {
        pending = nullptr;
        failure.clear();
        if (response.failure == Failure::RouteChanged) {
            failure = tr("Your network settings changed. Check again when ready.");
            refresh();
            schedule();
            return;
        }
        const auto published = response.httpStatus == 200 ? latest(response.json, installed) : std::nullopt;
        status.checked = QDateTime::currentDateTimeUtc();
        status.failed = !published;
        if (status.failed)
            diagnostics.updateFailed();
        if (published) {
            const auto previous = status.available;
            status.available = published->newer ? published->version : QString{};
            if (background && !status.available.isEmpty() && status.available != previous)
                app.notice(tr("Videre %1 is available. Open Settings → Updates to view the release.")
                               .arg(status.available));
        } else if (response.failure == Failure::Proxy)
            failure = tr("Check your proxy settings. No request was sent.");
        else if (response.failure == Failure::Timeout)
            failure = tr("The update check timed out.");
        else if (response.httpStatus == 200)
            failure = tr("No published Linux archive could be verified for this release.");
        else
            failure = tr("Could not check GitHub for updates. Try again later.");
        try {
            app.store().setSetting(statusKey, status.toMap(installed));
        } catch (const std::exception &) {
            failure = tr("Could not save the result of this check.");
        }
        refresh();
        schedule();
    }

    App &app;
    QMainWindow &window;
    Network network;
    Diagnostics diagnostics;
    QPointer<QDialog> events;
    QPointer<QDialog> notes;
    QPointer<QDialog> feedback;
    QPointer<QDialog> updates;
    QCheckBox *enabled = nullptr;
    QPushButton *checkButton = nullptr;
    QPushButton *copy = nullptr;
    QLabel *result = nullptr;
    QTimer idleTimer;
    PlaybackStatus playback = PlaybackStatus::Stopped;
    bool automatic = false;
    bool background = false;
    Update status;
    QString failure;
    Request *pending = nullptr;
};

}

void attach(App &app, QMainWindow &window, const Network &network) {
    new Support(app, window, network);
}

}

namespace videre {

void installSupport(App &app, QMainWindow &window) {
    support::attach(app, window, {});
}

}
