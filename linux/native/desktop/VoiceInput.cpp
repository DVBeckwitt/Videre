#include "VoiceInput.h"
#include "Navigation.h"
#include "core/app.h"

#include <QAbstractButton>
#include <QApplication>
#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QDBusServiceWatcher>
#include <QDialog>
#include <QDialogButtonBox>
#include <QLabel>
#include <QLineEdit>
#include <QPointer>
#include <QPushButton>
#include <QTimer>
#include <QVBoxLayout>

namespace videre {
namespace {

const QString speech = QStringLiteral("org.mkiol.Speech");

QDBusMessage command(const QString &owner, const QString &path, const QString &name, const QVariantList &args) {
    auto call = QDBusMessage::createMethodCall(owner, path, speech, name);
    call.setArguments(args);
    return call;
}

class SpeechNote final : public SpeechService {
    Q_OBJECT
public:
    explicit SpeechNote(QObject *parent) : SpeechService(parent) {
        auto *watcher = new QDBusServiceWatcher(speech, bus, QDBusServiceWatcher::WatchForOwnerChange, this);
        connect(watcher, &QDBusServiceWatcher::serviceOwnerChanged, this,
                [this](const QString &, const QString &, const QString &next) {
            const bool interrupted = active;
            cancel();
            ++probeId;
            owner.clear();
            model.clear();
            if (interrupted)
                emit failed();
            emit available(false);
            if (!next.isEmpty())
                probe();
        });
        connect(qApp, &QCoreApplication::aboutToQuit, this, &SpeechNote::cancel);
    }

    ~SpeechNote() override { cancel(); }

    void probe() override {
        if (!bus.isConnected() || active)
            return;
        const auto ticket = ++probeId;
        auto call = QDBusMessage::createMethodCall("org.freedesktop.DBus", "/org/freedesktop/DBus",
                                                   "org.freedesktop.DBus", "GetNameOwner");
        call << speech;
        auto *reply = new QDBusPendingCallWatcher(bus.asyncCall(call), this);
        connect(reply, &QDBusPendingCallWatcher::finished, this, [this, ticket](QDBusPendingCallWatcher *pending) {
            QDBusPendingReply<QString> result = *pending;
            pending->deleteLater();
            if (ticket != probeId || active)
                return;
            if (result.isError() || result.value().isEmpty()) {
                owner.clear();
                model.clear();
                emit available(false);
                return;
            }
            owner = result.value();
            inspect(QStringLiteral("/"), ticket);
        });
    }

    void start() override {
        if (active || owner.isEmpty() || model.isEmpty()) {
            emit failed();
            return;
        }
        active = true;
        emit available(false);
        const auto ticket = ++revision;
        const auto endpoint = owner;
        const auto target = path;
        constexpr int oneSentence = 2;
        const auto call = command(endpoint, target, "SttStartListen2", {oneSentence, model, QString(), QVariantMap{}});
        auto *reply = new QDBusPendingCallWatcher(bus.asyncCall(call), qApp);
        connect(reply, &QDBusPendingCallWatcher::finished, qApp,
                [self = QPointer<SpeechNote>(this), ticket, endpoint, target](QDBusPendingCallWatcher *pending) {
            QDBusPendingReply<int> result = *pending;
            pending->deleteLater();
            const auto id = result.isError() ? -1 : result.value();
            if (!self || !self->active || self->revision != ticket) {
                if (id >= 0)
                    QDBusConnection::sessionBus().asyncCall(command(endpoint, target, "Cancel", {id}));
                return;
            }
            if (id < 0) {
                self->finish({});
                return;
            }
            self->task = id;
            self->keepAlive(ticket);
        });
    }

    void cancel() override {
        if (!active)
            return;
        if (task >= 0)
            bus.asyncCall(command(owner, path, "Cancel", {task}));
        active = false;
        task = -1;
        ++revision;
    }

private slots:
    void changed(const QDBusMessage &notification) {
        if (!active && notification.service() == owner)
            probe();
    }

    void decodedText(const QString &text, const QString &, int id, const QDBusMessage &signal) {
        if (active && id >= 0 && id == task && signal.service() == owner)
            finish(text.simplified());
    }

    void serviceError(int, const QDBusMessage &signal) {
        if (active && signal.service() == owner) {
            cancel();
            emit failed();
            probe();
        }
    }

private:
    void inspect(const QString &target, quint64 ticket) {
        auto call = QDBusMessage::createMethodCall(owner, target, "org.freedesktop.DBus.Properties", "GetAll");
        call.setAutoStartService(false);
        call << speech;
        auto *reply = new QDBusPendingCallWatcher(bus.asyncCall(call), this);
        connect(reply, &QDBusPendingCallWatcher::finished, this, [this, target, ticket](QDBusPendingCallWatcher *pending) {
            QDBusPendingReply<QVariantMap> result = *pending;
            pending->deleteLater();
            if (ticket != probeId || active)
                return;
            if (result.isError()) {
                if (target == "/" && (result.error().type() == QDBusError::UnknownObject ||
                                      result.error().type() == QDBusError::UnknownInterface ||
                                      result.error().type() == QDBusError::UnknownMethod)) {
                    inspect("/org/mkiol/Speech", ticket);
                    return;
                }
                model.clear();
                emit available(false);
                return;
            }
            const auto properties = result.value();
            if (target == "/" && !properties.contains("SttModels")) {
                inspect("/org/mkiol/Speech", ticket);
                return;
            }
            const auto models = qdbus_cast<QVariantMap>(properties.value("SttModels"));
            const auto selected = properties.value("DefaultSttModel").toString();
            constexpr int idle = 3;
            if (path != target) {
                if (!path.isEmpty())
                    bus.disconnect(speech, path, speech, {}, this, nullptr);
                path = target;
                bus.connect(speech, path, speech, "StatePropertyChanged", this, SLOT(changed(QDBusMessage)));
                bus.connect(speech, path, speech, "DefaultSttModelPropertyChanged", this, SLOT(changed(QDBusMessage)));
                bus.connect(speech, path, speech, "SttModelsPropertyChanged", this, SLOT(changed(QDBusMessage)));
                bus.connect(speech, path, speech, "SttTextDecoded", this,
                            SLOT(decodedText(QString,QString,int,QDBusMessage)));
                bus.connect(speech, path, speech, "ErrorOccured", this, SLOT(serviceError(int,QDBusMessage)));
            }
            model = models.contains(selected) && properties.value("State").toInt() == idle ? selected : QString();
            emit available(!model.isEmpty());
        });
    }

    void finish(const QString &text) {
        active = false;
        task = -1;
        ++revision;
        if (text.isEmpty())
            emit failed();
        else
            emit decoded(text);
        probe();
    }

    void keepAlive(quint64 ticket) {
        if (!active || ticket != revision)
            return;
        auto *reply = new QDBusPendingCallWatcher(bus.asyncCall(command(owner, path, "KeepAliveTask", {task})), this);
        connect(reply, &QDBusPendingCallWatcher::finished, this, [this, ticket](QDBusPendingCallWatcher *pending) {
            QDBusPendingReply<int> result = *pending;
            pending->deleteLater();
            if (!active || ticket != revision)
                return;
            if (result.isError() || result.value() <= 0) {
                cancel();
                emit failed();
                probe();
                return;
            }
            QTimer::singleShot(qMax(1, result.value() / 2), this, [this, ticket] { keepAlive(ticket); });
        });
    }

    QDBusConnection bus = QDBusConnection::sessionBus();
    QString owner, path, model;
    quint64 revision = 0, probeId = 0;
    int task = -1;
    bool active = false;
};

}

void installVoiceInput(App &app, QLineEdit *field, QAbstractButton *mic, Header *header,
                       SpeechService *service) {
    if (!service)
        service = new SpeechNote(mic);
    mic->hide();
    mic->setEnabled(false);
    const auto keys = QKeySequence(Qt::CTRL | Qt::SHIFT | Qt::Key_M);
    mic->setToolTip(SpeechService::tr("Voice search  %1").arg(keys.toString(QKeySequence::NativeText)));
    QObject::connect(service, &SpeechService::available, mic, [mic, keys](bool ready) {
        mic->setVisible(ready);
        mic->setEnabled(ready);
        mic->setShortcut(ready ? keys : QKeySequence());
    });
    QObject::connect(mic, &QAbstractButton::clicked, mic, [field, mic, service, header, &app] {
        auto *dialog = new QDialog(mic);
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        dialog->setObjectName("voiceConsent");
        dialog->setWindowTitle(SpeechService::tr("Voice search"));
        auto *layout = new QVBoxLayout(dialog);
        auto *status = new QLabel(SpeechService::tr(
            "Allow Speech Note to use the microphone for one sentence? Its local model converts speech "
            "to text. Videre adds the text to your draft for review. Press Enter to search."));
        status->setWordWrap(true);
        layout->addWidget(status);
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Cancel);
        auto *start = buttons->addButton(SpeechService::tr("Start listening"), QDialogButtonBox::ActionRole);
        start->setObjectName("voiceStart");
        start->setAutoDefault(false);
        buttons->button(QDialogButtonBox::Cancel)->setDefault(true);
        layout->addWidget(buttons);
        const auto profile = app.store().profileId();
        const auto draft = field->text();
        QObject::connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
        QObject::connect(&app.store(), &Store::profileAboutToChange, dialog, &QDialog::reject);
        QObject::connect(field, &QLineEdit::textChanged, dialog, &QDialog::reject);
        QObject::connect(header, &Header::musicChanged, dialog, &QDialog::reject);
        QObject::connect(dialog, &QDialog::rejected, service, [service, start] {
            if (!start->isEnabled()) {
                service->cancel();
                service->probe();
            }
        });
        QObject::connect(start, &QPushButton::clicked, dialog, [status, start, service] {
            start->setEnabled(false);
            status->setText(SpeechService::tr("Listening for one sentence…"));
            service->start();
        });
        QObject::connect(service, &SpeechService::failed, dialog, [dialog, &app] {
            if (!dialog->isVisible())
                return;
            dialog->reject();
            app.notice(SpeechService::tr("Speech Note could not transcribe. Check the microphone and model."));
        });
        QObject::connect(service, &SpeechService::decoded, dialog,
                         [field, dialog, draft, start, profile, &app](const QString &text) {
            if (!dialog->isVisible() || start->isEnabled() || text.trimmed().isEmpty()
                || field->text() != draft || profile != app.store().profileId())
                return;
            QObject::disconnect(field, nullptr, dialog, nullptr);
            dialog->accept();
            const auto space = draft.isEmpty() || draft.back().isSpace() ? QString() : QStringLiteral(" ");
            field->setText(draft + space + text.trimmed());
            field->setFocus(Qt::OtherFocusReason);
        });
        dialog->open();
    });
    service->probe();
}

}

#include "VoiceInput.moc"
