#include "adaptive.h"
#include "core/modules.h"
#include "discovery.h"
#include "fcast.h"
#include "tv.h"
#include "vlc.h"
#include <QApplication>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFormLayout>
#include <QLabel>
#include <QLineEdit>
#include <QNetworkInterface>
#include <QPointer>
#include <QPushButton>
#include <QScreen>
#include <QScrollArea>
#include <QSlider>
#include <QStyle>
#include <QTabWidget>
#include <QVBoxLayout>

namespace videre::cast {
namespace {

QLabel *message(const QString &text = {}) {
    auto *label = new QLabel(text);
    label->setTextFormat(Qt::PlainText);
    label->setWordWrap(true);
    return label;
}

QPushButton *button(const QString &title) {
    auto *result = new QPushButton(title);
    result->setAutoDefault(false);
    return result;
}

QString timestamp(qint64 ms) {
    const auto seconds = qMax<qint64>(0, ms) / 1000;
    return QString("%1:%2").arg(seconds / 60).arg(seconds % 60, 2, 10, QChar('0'));
}

class CastDialog final : public QDialog {
    Q_OBJECT
public:
    CastDialog(App &app, QWidget *parent) : QDialog(parent), app_(app) {
        setObjectName("castDialog");
        setWindowTitle(tr("Cast and remote control"));
        auto *outer = new QVBoxLayout(this);
        auto *scroll = new QScrollArea;
        scroll->setFrameShape(QFrame::NoFrame);
        scroll->setWidgetResizable(true);
        outer->addWidget(scroll, 1);
        auto *content = new QWidget;
        auto *layout = new QVBoxLayout(content);
        layout->setContentsMargins(0, 0, 0, 0);
        layout->setSizeConstraint(QLayout::SetMinAndMaxSize);
        layout->addWidget(message(tr("Use a trusted local network. Playback and remote controls use "
                                     "unencrypted connections to the device you choose.")));
        tabs_ = new QTabWidget(this);
        tabs_->addTab(fcastPage(), tr("FCast"));
        tabs_->addTab(tvPage(), tr("Videre TV"));
        tabs_->addTab(receivePage(), tr("Receive"));
        tabs_->addTab(vlcPage(), tr("Google Cast"));
        layout->addWidget(tabs_);
        scroll->setWidget(content);
        connect(tabs_, &QTabWidget::currentChanged, this, [this](int index) {
            if (index != 0)
                cancelSearch();
        });
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close);
        close_ = buttons->button(QDialogButtonBox::Close);
        close_->setIcon({});
        outer->addWidget(buttons);
        connect(buttons, &QDialogButtonBox::rejected, this, &QDialog::reject);
        connect(&app_, &App::stateChanged, this, &CastDialog::playerChanged);
        connect(&app_, &App::stopRequested, this, [this] {
            stopVlc();
            returnToPlayer_ = false;
            if (cast_)
                cast_->stop();
            sentSource_.clear();
            pendingVideo_.clear();
        });
        connect(&app_, &App::pauseRequested, this, [this](bool paused) {
            if (!paused)
                stopVlc();
            if (cast_ && app_.state().casting)
                cast_->pause(paused);
        });
        connect(&app_, &App::seekRequested, this, [this](qint64 ms) {
            const auto &state = app_.state();
            if (cast_ && state.casting && state.seekable)
                cast_->seek(qBound<qint64>(0, ms, state.durationMs));
        });
        connect(&app_.store(), &Store::profileAboutToChange, this, &CastDialog::reset);
        connect(&app_.store(), &Store::instancesChanged, this, &CastDialog::reset);
        connect(&app_, &App::accountSessionChanged, this, &CastDialog::reset);
        connect(&app_.store(), &Store::settingChanged, this, [this](const QString &key) {
            if (key.startsWith("network/proxy"))
                reset();
        });
        connect(qApp, &QApplication::applicationStateChanged, this, [this](Qt::ApplicationState state) {
            if (state == Qt::ApplicationHidden || state == Qt::ApplicationSuspended)
                reset();
        });
        connect(qApp, &QApplication::aboutToQuit, this, &CastDialog::reset);
        connect(&app_, &QObject::destroyed, this, &QObject::deleteLater);
        refresh();
        auto available = screen()->availableGeometry().size();
        available.rheight() -= style()->pixelMetric(QStyle::PM_TitleBarHeight);
        const auto margins = outer->contentsMargins();
        const auto height = content->sizeHint().height() + buttons->sizeHint().height() + outer->spacing() +
                            margins.top() + margins.bottom();
        resize(QSize(480, height).boundedTo(available));
    }

    void done(int result) override {
        cancelSearch();
        tvCode_->clear();
        QDialog::done(result);
        releaseIfIdle();
    }

private:
    void releaseIfIdle() {
        if (!isVisible() && !cast_ && !vlc_ && !sender_.paired() && !sender_.busy() &&
            !receiver_.isListening())
            deleteLater();
    }

    void sessionChanged() {
        refresh();
        releaseIfIdle();
    }

    QWidget *vlcPage() {
        auto *page = new QWidget;
        auto *layout = new QVBoxLayout(page);
        layout->addWidget(message(tr("Cast with VLC")));
        layout->addWidget(message(tr("Open this video in a separate VLC window. Videre pauses here and "
                                     "shares the video with VLC through a temporary local connection.")));
        layout->addWidget(message(tr("In VLC, choose Playback → Renderer → your Chromecast, then press Play. "
                                     "VLC handles device discovery and playback controls.")));
        launchVlc_ = button(tr("Open current video in VLC"));
        launchVlc_->setObjectName("vlcLaunch");
        layout->addWidget(launchVlc_);
        vlcStatus_ = message();
        vlcStatus_->setObjectName("vlcStatus");
        layout->addWidget(vlcStatus_);
        if (!VlcSession::available()) {
            launchVlc_->setEnabled(false);
            vlcStatus_->setText(
                tr("Install the VLC desktop app with Chromecast support to use this option."));
        }
        stopVlc_ = button(tr("Close VLC and return"));
        stopVlc_->setObjectName("vlcStop");
        layout->addWidget(stopVlc_);
        layout->addStretch();
        connect(launchVlc_, &QPushButton::clicked, this, &CastDialog::launchVlc);
        connect(stopVlc_, &QPushButton::clicked, this, [this] {
            if (vlc_)
                vlc_->stop();
        });
        return page;
    }

    void launchVlc() {
        if (vlc_ || cast_ || receiver_.isListening() || sender_.paired() || sender_.busy())
            return;
        const auto &state = app_.state();
        auto media = progressiveMedia(app_.source());
        if (!media)
            media = adaptiveMedia(app_.source(), state.durationMs);
        if (!media || (state.status != PlaybackStatus::Playing && state.status != PlaybackStatus::Paused))
            return vlcStatus_->setText(tr("Open a compatible video before casting."));
        vlc_ = new VlcSession(this);
        vlcStatus_->setText(tr("Opening VLC…"));
        connect(vlc_, &VlcSession::started, this, [this] {
            resumeAfterVlc_ = app_.state().status == PlaybackStatus::Playing;
            if (resumeAfterVlc_)
                emit app_.pauseRequested(true);
            vlcStatus_->setText(tr("Close this VLC window to return to your original position in Videre."));
        });
        connect(vlc_, &VlcSession::finished, this, [this](const QString &error) {
            std::exchange(vlc_, nullptr)->deleteLater();
            if (std::exchange(resumeAfterVlc_, false) && app_.state().status == PlaybackStatus::Paused)
                emit app_.pauseRequested(false);
            vlcStatus_->setText(error.isEmpty() ? tr("VLC disconnected.") : error);
            if (!isVisible() && !error.isEmpty())
                app_.notice(error);
            sessionChanged();
        });
        refresh();
        vlc_->start(std::move(*media), state.positionMs);
    }

    void stopVlc() {
        resumeAfterVlc_ = false;
        if (vlc_)
            vlc_->stop();
    }

    QWidget *fcastPage() {
        auto *page = new QWidget;
        auto *layout = new QVBoxLayout(page);
        castHint_ = message(tr("Find an FCast receiver on your local network or enter its IP address. "
                               "Local playback will pause when the receiver starts playing."));
        layout->addWidget(castHint_);
        search_ = button(tr("Find FCast devices"));
        search_->setObjectName("findFcast");
        devices_ = new QComboBox;
        devices_->setObjectName("fcastDevices");
        devices_->setPlaceholderText(tr("Choose an FCast receiver"));
        devices_->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        devices_->hide();
        layout->addWidget(search_);
        layout->addWidget(devices_);
        castAddress_ = new QLineEdit;
        castAddress_->setObjectName("fcastAddress");
        castAddress_->setPlaceholderText("192.168.1.10");
        castAddress_->setAccessibleName(tr("FCast receiver IP address"));
        layout->addWidget(castAddress_);
        castStart_ = button(tr("Cast current video"));
        castStart_->setObjectName("castStart");
        layout->addWidget(castStart_);
        castStatus_ = message();
        castStatus_->setObjectName("castStatus");
        layout->addWidget(castStatus_);
        position_ = new QSlider(Qt::Horizontal);
        position_->setAccessibleName(tr("Playback position on receiver"));
        layout->addWidget(position_);
        auto *row = new QHBoxLayout;
        toggle_ = button(tr("Pause"));
        castStop_ = button(tr("Return to this computer"));
        castStop_->setObjectName("castStop");
        row->addWidget(toggle_);
        row->addWidget(castStop_);
        layout->addLayout(row);
        layout->addStretch();
        connect(search_, &QPushButton::clicked, this, &CastDialog::findDevices);
        connect(devices_, &QComboBox::activated, this, [this](int index) {
            castAddress_->setText(devices_->itemData(index).toString());
            castStatus_->setText(tr("Check the address, then select Cast current video."));
        });
        connect(castAddress_, &QLineEdit::returnPressed, castStart_, &QPushButton::click);
        connect(castStart_, &QPushButton::clicked, this, &CastDialog::startCast);
        connect(castStop_, &QPushButton::clicked, this, [this] {
            if (cast_)
                cast_->stop();
        });
        connect(toggle_, &QPushButton::clicked, &app_, &App::toggle);
        connect(position_, &QSlider::sliderReleased, this, [this] {
            if (cast_)
                emit app_.seekRequested(position_->value() * 1000LL);
        });
        connect(position_, &QSlider::actionTriggered, this, [this](int action) {
            if (cast_ && action != QAbstractSlider::SliderMove)
                emit app_.seekRequested(position_->sliderPosition() * 1000LL);
        });
        return page;
    }

    void cancelSearch() {
        if (discovery_) {
            discovery_->stop();
            discovery_->deleteLater();
            discovery_ = nullptr;
            castStatus_->clear();
        }
        devices_->clear();
        devices_->hide();
        search_->setText(tr("Find FCast devices"));
    }

    void findDevices() {
        if (discovery_)
            return cancelSearch();
        devices_->clear();
        devices_->hide();
        search_->setText(tr("Cancel search"));
        castStatus_->setText(tr("Looking for FCast receivers…"));
        discovery_ = new Discovery(QDBusConnection::systemBus(), this);
        connect(discovery_, &Discovery::complete, this, [this](bool available) {
            const auto results = discovery_->devices();
            cancelSearch();
            if (!available)
                return castStatus_->setText(
                    tr("Avahi discovery is unavailable. Enter the receiver’s IP address."));
            if (results.isEmpty())
                return castStatus_->setText(tr("No receivers found. You can still enter an IP address."));
            for (auto it = results.cbegin(); it != results.cend(); ++it)
                devices_->addItem(it.value() + " • " + it.key(), it.key());
            devices_->setCurrentIndex(-1);
            devices_->show();
        });
        discovery_->start();
    }

    void startCast() {
        if (cast_ || vlc_)
            return;
        cancelSearch();
        const auto endpoint = parseEndpoint(castAddress_->text(), Fcast::defaultPort);
        if (!endpoint)
            return castStatus_->setText(tr("Enter the receiver’s private IP address."));
        const auto &state = app_.state();
        auto selected = adaptiveMedia(app_.source(), state.durationMs);
        auto fallback = progressiveMedia(app_.source());
        if (!selected)
            selected.swap(fallback);
        if (!selected || (state.status != PlaybackStatus::Playing && state.status != PlaybackStatus::Paused))
            return castStatus_->setText(tr("Open a compatible video before casting."));
        cast_ = new Fcast(this);
        castStatus_->setText(tr("Connecting to %1…").arg(endpoint->address.toString()));
        position_->setRange(0, qMax(0, int(state.durationMs / 1000)));
        returnToPlayer_ = false;
        connect(cast_, &Fcast::activated, this, [this] {
            localSeekable_ = app_.state().seekable;
            returnToPlayer_ = true;
            if (app_.state().status == PlaybackStatus::Paused)
                cast_->pause(true);
            else
                emit app_.pauseRequested(true);
            refresh();
        });
        connect(cast_, &Fcast::progress, this, [this](qint64 ms, bool playing) {
            auto current = app_.state();
            const auto status = playing ? PlaybackStatus::Playing : PlaybackStatus::Paused;
            if (!current.casting || current.positionMs != ms || current.status != status) {
                current.casting = true;
                current.status = status;
                current.positionMs = ms;
                current.bufferedMs = ms;
                current.seekable = current.durationMs > 0;
                app_.updateState(current);
            }
            if (!position_->isSliderDown())
                position_->setValue(ms / 1000);
            toggle_->setText(playing ? tr("Pause") : tr("Play"));
            castStatus_->setText(
                tr("On receiver • %1 / %2").arg(timestamp(ms), timestamp(app_.state().durationMs)));
        });
        connect(cast_, &Fcast::finished, this, [this](const QString &error) {
            auto *session = std::exchange(cast_, nullptr);
            session->deleteLater();
            castStatus_->setText(error.isEmpty() ? tr("Casting stopped.") : error);
            auto current = app_.state();
            if (current.casting) {
                current.casting = false;
                current.status = PlaybackStatus::Paused;
                current.seekable = localSeekable_;
                app_.updateState(current);
            }
            if (returnToPlayer_) {
                returnToPlayer_ = false;
                if (localSeekable_)
                    emit app_.seekRequested(session->positionMs());
                if (session->playing())
                    emit app_.pauseRequested(false);
            }
            if (!isVisible() && !error.isEmpty())
                app_.notice(error);
            sessionChanged();
        });
        refresh();
        cast_->start(*endpoint, std::move(*selected), state.item.title, state.positionMs,
                     std::move(fallback));
    }

    QWidget *tvPage() {
        auto *page = new QWidget;
        auto *layout = new QVBoxLayout(page);
        layout->addWidget(message(tr("Open Receive in Videre on the TV. Only the video ID, position and "
                                     "playback instructions are sent. The TV uses its own instance.")));
        tvForm_ = new QWidget;
        auto *form = new QFormLayout(tvForm_);
        form->setContentsMargins(0, 0, 0, 0);
        tvAddress_ = new QLineEdit;
        tvAddress_->setObjectName("tvAddress");
        tvAddress_->setPlaceholderText("192.168.1.10:12345");
        tvCode_ = new QLineEdit;
        tvCode_->setObjectName("tvPairingCode");
        tvCode_->setMaxLength(6);
        tvCode_->setPlaceholderText(tr("Six digits"));
        tvCode_->setInputMethodHints(Qt::ImhDigitsOnly | Qt::ImhSensitiveData);
        form->addRow(tr("TV address"), tvAddress_);
        form->addRow(tr("Pairing code"), tvCode_);
        auto *pair = button(tr("Connect to TV"));
        form->addRow(pair);
        layout->addWidget(tvForm_);
        tvStatus_ = message();
        layout->addWidget(tvStatus_);
        tvControls_ = new QWidget;
        auto *controls = new QVBoxLayout(tvControls_);
        controls->setContentsMargins(0, 0, 0, 0);
        send_ = button(tr("Send current video"));
        controls->addWidget(send_);
        auto *actions = new QHBoxLayout;
        auto *play = button(tr("Play on TV"));
        auto *pause = button(tr("Pause on TV"));
        auto *disconnect = button(tr("Disconnect"));
        actions->addWidget(play);
        actions->addWidget(pause);
        actions->addWidget(disconnect);
        controls->addLayout(actions);
        layout->addWidget(tvControls_);
        layout->addStretch();
        connect(tvCode_, &QLineEdit::returnPressed, pair, &QPushButton::click);
        connect(pair, &QPushButton::clicked, this, [this] {
            sender_.pair(tvAddress_->text(), tvCode_->text());
            tvCode_->clear();
        });
        connect(send_, &QPushButton::clicked, this, [this] {
            const auto &state = app_.state();
            sentSource_ = app_.source().url;
            sender_.load(state.item.id, state.positionMs, state.status == PlaybackStatus::Playing);
        });
        connect(play, &QPushButton::clicked, this, [this] { sender_.pause(false); });
        connect(pause, &QPushButton::clicked, this, [this] { sender_.pause(true); });
        connect(disconnect, &QPushButton::clicked, &sender_, &TvSender::disconnectFromTv);
        connect(&sender_, &TvSender::changed, this, &CastDialog::sessionChanged);
        connect(&sender_, &TvSender::failed, tvStatus_, &QLabel::setText);
        connect(&sender_, &TvSender::sent, this, [this](const QString &action) {
            if (action == "pair")
                tvStatus_->setText(tr("Connected to %1.").arg(sender_.address()));
            else if (action == "disconnect")
                tvStatus_->setText(tr("Disconnected."));
            else if (action == "load") {
                if (!sentSource_.isEmpty() && sentSource_ == app_.source().url)
                    emit app_.pauseRequested(true);
                tvStatus_->setText(tr("Sent to the TV at the current position."));
            } else {
                tvStatus_->setText(action == "pause" ? tr("Paused on TV.") : tr("Playing on TV."));
            }
        });
        return page;
    }

    QWidget *receivePage() {
        auto *page = new QWidget;
        auto *layout = new QVBoxLayout(page);
        layout->addWidget(message(tr("Choose this computer’s private IPv4 address. A paired phone can start "
                                     "a video and control playback until you stop receiving.")));
        local_ = new QComboBox;
        local_->setObjectName("receiveAddress");
        local_->setEditable(true);
        local_->lineEdit()->setPlaceholderText("192.168.1.20");
        local_->setAccessibleName(tr("Local IP address"));
        list_ = button(tr("List local addresses"));
        auto *row = new QHBoxLayout;
        row->addWidget(local_, 1);
        row->addWidget(list_);
        layout->addLayout(row);
        receive_ = button(tr("Start receiving"));
        receive_->setObjectName("receiveToggle");
        layout->addWidget(receive_);
        receiveStatus_ = message();
        receiveStatus_->setObjectName("receiveStatus");
        receiveStatus_->setTextInteractionFlags(Qt::TextSelectableByMouse | Qt::TextSelectableByKeyboard);
        layout->addWidget(receiveStatus_);
        layout->addStretch();
        connect(list_, &QPushButton::clicked, this, [this] {
            local_->clear();
            for (const auto &ip : QNetworkInterface::allAddresses()) {
                if (ip.protocol() == QAbstractSocket::IPv4Protocol && !ip.isLoopback() && localAddress(ip))
                    local_->addItem(ip.toString());
            }
            if (local_->count() == 0)
                receiveStatus_->setText(tr("No private IPv4 address found. Connect to your local network."));
        });
        connect(receive_, &QPushButton::clicked, this, [this] {
            if (receiver_.isListening())
                return receiver_.stop();
            const auto input = local_->currentText().trimmed();
            const QHostAddress local(input);
            if (local.protocol() != QAbstractSocket::IPv4Protocol || local.toString() != input ||
                !receiver_.start(local))
                receiveStatus_->setText(tr("Select a private IPv4 address assigned to this computer."));
        });
        connect(&receiver_, &TvReceiver::changed, this, [this] {
            if (!receiver_.isListening()) {
                const auto &state = app_.state();
                if (!pendingVideo_.isEmpty() && pendingVideo_ == state.item.id &&
                    state.status == PlaybackStatus::Loading)
                    app_.stop();
                pendingVideo_.clear();
                receiveStatus_->setText(tr("Receiving stopped."));
            } else if (receiver_.paired()) {
                receiveStatus_->setText(tr("Phone connected. You can close this window and keep receiving."));
            } else {
                receiveStatus_->setText(tr("Enter %1:%2 on your phone.\nPairing code  %3\n"
                                           "This code works once and expires after five minutes.")
                                            .arg(receiver_.serverAddress().toString())
                                            .arg(receiver_.serverPort())
                                            .arg(receiver_.code()));
            }
            sessionChanged();
        });
        connect(&receiver_, &TvReceiver::pauseRequested, this, [this](bool paused) {
            if (!pendingVideo_.isEmpty())
                pauseOnStart_ = paused;
            else
                emit app_.pauseRequested(paused);
        });
        connect(&receiver_, &TvReceiver::loadRequested, this,
                [this](const QString &id, qint64 ms, bool play) {
                    MediaItem item;
                    item.id = id;
                    item.kind = Kind::Video;
                    app_.play(item, ms);
                    pendingVideo_ = id;
                    pauseOnStart_ = !play;
                });
        return page;
    }

    void playerChanged(const PlayerState &state) {
        if (!pendingVideo_.isEmpty() && state.status != PlaybackStatus::Loading) {
            const bool pause =
                pauseOnStart_ && pendingVideo_ == state.item.id && state.status == PlaybackStatus::Playing;
            pendingVideo_.clear();
            if (pause)
                emit app_.pauseRequested(true);
        }
        send_->setEnabled(
            state.item.kind == Kind::Video && validVideoId(state.item.id) &&
            (state.status == PlaybackStatus::Playing || state.status == PlaybackStatus::Paused));
    }

    void refresh() {
        const auto receiving = receiver_.isListening();
        const auto sending = sender_.busy() || sender_.paired();
        if (receiving)
            close_->setText(tr("Keep receiving"));
        else if (vlc_)
            close_->setText(tr("Keep VLC open"));
        else if (cast_)
            close_->setText(tr("Keep casting"));
        else if (sending)
            close_->setText(sender_.paired() ? tr("Stay connected") : tr("Continue pairing"));
        else
            close_->setText(tr("Close"));
        tabs_->setTabEnabled(0, !vlc_ && !sending && !receiving);
        tabs_->setTabEnabled(1, !vlc_ && !cast_ && !receiving);
        tabs_->setTabEnabled(2, !vlc_ && !cast_ && !sending);
        tabs_->setTabEnabled(3, !cast_ && !sending && !receiving);
        launchVlc_->setVisible(!vlc_);
        stopVlc_->setVisible(vlc_);
        castHint_->setVisible(!returnToPlayer_);
        castStart_->setVisible(!cast_);
        search_->setVisible(!cast_);
        castAddress_->setEnabled(!cast_);
        castStop_->setVisible(cast_);
        castStop_->setText(returnToPlayer_ ? tr("Return to this computer") : tr("Cancel"));
        toggle_->setVisible(returnToPlayer_);
        position_->setVisible(returnToPlayer_ && position_->maximum() > 0);
        tvForm_->setVisible(!sender_.paired());
        tvForm_->setEnabled(!sender_.busy());
        tvControls_->setVisible(sender_.paired());
        tvControls_->setEnabled(!sender_.busy());
        if (sender_.busy())
            tvStatus_->setText(tr("Contacting TV…"));
        receive_->setText(receiving ? tr("Stop receiving") : tr("Start receiving"));
        local_->setEnabled(!receiving);
        list_->setEnabled(!receiving);
        playerChanged(app_.state());
    }

    void reset() {
        stopVlc();
        returnToPlayer_ = false;
        if (cast_)
            cast_->stop();
        sender_.reset();
        receiver_.stop();
        tvCode_->clear();
        tvAddress_->clear();
        castAddress_->clear();
        local_->clear();
        local_->clearEditText();
        cancelSearch();
        if (isVisible())
            close();
        else
            deleteLater();
    }

    App &app_;
    TvSender sender_;
    TvReceiver receiver_;
    Fcast *cast_ = nullptr;
    VlcSession *vlc_ = nullptr;
    bool resumeAfterVlc_ = false;
    QPushButton *launchVlc_;
    QPushButton *stopVlc_;
    QLabel *vlcStatus_;
    bool returnToPlayer_ = false;
    bool localSeekable_ = false;
    QUrl sentSource_;
    QString pendingVideo_;
    bool pauseOnStart_ = false;
    QTabWidget *tabs_;
    QPushButton *close_;
    Discovery *discovery_ = nullptr;
    QPushButton *search_;
    QComboBox *devices_;
    QLineEdit *castAddress_;
    QPushButton *castStart_;
    QLabel *castHint_;
    QPushButton *castStop_;
    QLabel *castStatus_;
    QPushButton *toggle_;
    QSlider *position_;
    QWidget *tvForm_;
    QLineEdit *tvAddress_;
    QLineEdit *tvCode_;
    QWidget *tvControls_;
    QPushButton *send_;
    QLabel *tvStatus_;
    QComboBox *local_;
    QPushButton *list_;
    QPushButton *receive_;
    QLabel *receiveStatus_;
};

}
}

namespace videre {

void installCast(App &app) {
    QObject::connect(&app, &App::castRequested, &app,
                     [&app, dialog = QPointer<cast::CastDialog>{}]() mutable {
                         if (!dialog)
                             dialog = new cast::CastDialog(app, QApplication::activeWindow());
                         dialog->show();
                         dialog->raise();
                         dialog->activateWindow();
                     });
}

}

#include "cast.moc"
