#include "diagnostics.h"
#include "internal.h"
#include "models.h"
#include "update_job.h"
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
#include <QStatusBar>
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
        alert = window.statusBar();
        alert->setSizeGripEnabled(false);
        alertText = paragraph();
        alert->addWidget(alertText, 1);
        auto *review = new QPushButton(tr("Review update…"));
        review->setObjectName("reviewUpdate");
        auto *later = new QPushButton(tr("Later"));
        later->setObjectName("remindLater");
        later->setIcon(later->style()->standardIcon(QStyle::SP_TitleBarCloseButton));
        alert->addPermanentWidget(review);
        alert->addPermanentWidget(later);
        connect(review, &QPushButton::clicked, this, [this] { emit this->app.windowRequested("updates"); });
        connect(later, &QPushButton::clicked, this, [this] {
            dismissed = status.available;
            alert->hide();
        });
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
            dismissed.clear();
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
        connect(dialog, &QDialog::finished, this, [this, &target, dialog] {
            if (target != dialog)
                return;
            const bool wasUpdates = dialog == updates;
            target.clear();
            if (wasUpdates) {
                stopDownload();
                refresh();
                schedule();
            }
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
        return automatic && !pending && !job && QGuiApplication::applicationState() == Qt::ApplicationActive &&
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
        fitDialog(*dialog, {540, 460});
        auto *outer = new QVBoxLayout(dialog);
        auto *panel = scrollPanel(outer);
        panel->addWidget(paragraph(tr("Installed version %1").arg(installed)));
        panel->addWidget(paragraph(
            tr("Videre checks public releases on api.github.com through your configured connection. "
               "It compares versions on this device. No update is downloaded or installed automatically.")));
        enabled = new QCheckBox(tr("Show daily update alerts when Videre is idle"));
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
        details = paragraph(tr("Download the official Linux build and verify its SHA-256 checksum. "
                               "You’ll confirm installation in Videre. Your profiles and downloads stay on this computer. "
                               "An official build replaces any custom features and server presets."));
        panel->addWidget(details);
        install = new QPushButton(tr("Download and open installer…"));
        install->setObjectName("downloadUpdate");
        panel->addWidget(install, 0, Qt::AlignLeft);
        connect(install, &QPushButton::clicked, dialog, [this] {
            if (job) {
                stopDownload();
                refresh();
                schedule();
                return;
            }
            idleTimer.stop();
            job = new UpdateJob(app.store(), network, updates);
            connect(job, &UpdateJob::progress, result, &QLabel::setText);
            connect(job, &UpdateJob::finished, this, [this](const QString &message) {
                job->deleteLater();
                job = nullptr;
                refresh();
                result->setText(message);
                schedule();
            });
            refresh();
            job->start(status.available);
        });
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
        alertText->setText(tr("Videre %1 is available.").arg(status.available));
        alert->setVisible(!updates && !status.available.isEmpty() && dismissed != status.available);
        if (!updates)
            return;
        const bool supported = !releasesEndpoint(installed).isEmpty();
        enabled->setChecked(automatic);
        enabled->setEnabled(supported && !job);
        checkButton->setEnabled(supported && !pending && !job);
        const bool offered = !status.link().isEmpty();
        const bool supportedPackage = !systemAsset().isEmpty();
        copy->setVisible(offered && !job);
        install->setVisible(offered && supportedPackage);
        install->setEnabled(!pending);
        install->setText(job ? tr("Cancel download") : tr("Download and open installer…"));
        details->setVisible(offered && supportedPackage && !job);
        if (job)
            return;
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
        if (offered) {
            lines << tr("Version %1 is available.").arg(status.available);
            if (!supportedPackage)
                lines << tr("Use the release link to find installation options for your system.");
        }
        if (status.checked.isValid())
            lines << tr("Last checked %1")
                         .arg(QLocale().toString(status.checked.toLocalTime(), QLocale::ShortFormat));
        result->setText(lines.join('\n'));
    }

    void stopDownload() {
        delete job;
        job = nullptr;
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
            status.available = published->newer ? published->version : QString{};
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
    QStatusBar *alert = nullptr;
    QLabel *alertText = nullptr;
    QString dismissed;
    UpdateJob *job = nullptr;
    QPushButton *install = nullptr;
    QLabel *details = nullptr;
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
