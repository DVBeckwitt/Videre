#include "internal.h"
#include "models.h"
#include "picture.h"
#include "core/app.h"

#include <QApplication>
#include <QCheckBox>
#include <QClipboard>
#include <QComboBox>
#include <QDialog>
#include <QDir>
#include <QFileDialog>
#include <QImageReader>
#include <QLabel>
#include <QLineEdit>
#include <QMainWindow>
#include <QMessageBox>
#include <QPainter>
#include <QPlainTextEdit>
#include <QPushButton>
#include <QVBoxLayout>

namespace videre::support {
namespace {

class Feedback final : public QDialog {
    Q_DECLARE_TR_FUNCTIONS(Feedback)
public:
    Feedback(App &app, QMainWindow &window, const Network &network)
        : QDialog(&window), app(app), window(window), network(network),
          path(QDir(app.store().profileDir()).filePath("feedback.json")) {
        setObjectName("feedbackDialog");
        setWindowTitle(tr("Bugs and suggestions"));
        fitDialog(*this, {580, 650});
        const auto saved = Reports::load(path);
        if (saved)
            reports = *saved;
        unreadable = !saved;
        saveTimer.setSingleShot(true);
        saveTimer.setInterval(350);
        connect(&saveTimer, &QTimer::timeout, this, &Feedback::save);
        auto *outer = new QVBoxLayout(this);
        auto *panel = scrollPanel(outer);
        panel->addWidget(paragraph(tr("Drafts and recent receipts stay in this profile. "
                                      "Remove personal information before sharing.")));
        kind = new QComboBox;
        kind->setObjectName("reportKind");
        kind->setAccessibleName(tr("Report type"));
        kind->addItem(tr("Bug report"), "bug");
        kind->addItem(tr("Suggestion"), "suggestion");
        panel->addWidget(kind);
        title = new QLineEdit;
        title->setObjectName("reportTitle");
        title->setAccessibleName(tr("Title"));
        title->setPlaceholderText(tr("Title"));
        title->setMaxLength(titleLimit);
        panel->addWidget(title);
        description = new QPlainTextEdit;
        description->setObjectName("reportDescription");
        description->setAccessibleName(tr("Description"));
        description->setPlaceholderText(tr("Describe the issue, what happened and what you expected."));
        description->setMinimumHeight(100);
        panel->addWidget(description);
        count = paragraph();
        panel->addWidget(count);
        diagnostics = new QCheckBox(tr("Include technical details"));
        diagnostics->setObjectName("reportDiagnostics");
        panel->addWidget(diagnostics);
        details = paragraph();
        details->setObjectName("diagnosticPreview");
        panel->addWidget(details);
        auto *attachments = new QHBoxLayout;
        capture = button(tr("Capture app"), "captureApp", attachments, [this] { captureApp(); });
        attach = button(tr("Attach image…"), "attachPicture", attachments, [this] { chooseFile(); });
        remove = button(tr("Remove"), "removePicture", attachments, [this] { setPicture({}); });
        attachments->addStretch();
        panel->addLayout(attachments);
        picture = new QPushButton;
        picture->setObjectName("reportPicture");
        picture->setAccessibleName(tr("Review screenshot"));
        picture->setToolTip(tr("Review the screenshot or hide private details"));
        picture->setFlat(true);
        picture->setAutoDefault(false);
        panel->addWidget(picture, 0, Qt::AlignLeft);
        connect(picture, &QPushButton::clicked, this, &Feedback::enlarge);
        notice = paragraph(tr("The developer’s service at feedback.dvbeckwitt.duckdns.org will post your "
                              "title, description and any selected image or details as a public issue in "
                              "DVBeckwitt/Videre on GitHub. Anyone can see and copy them."));
        panel->addWidget(notice);
        consent = new QCheckBox(tr("I agree to publish this report and its attachments."));
        consent->setObjectName("reportConsent");
        panel->addWidget(consent);
        recent = new QComboBox;
        recent->setAccessibleName(tr("Recent issues"));
        recent->setObjectName("recentIssues");
        recent->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        panel->addWidget(recent);
        copy = new QPushButton(tr("Copy issue link"));
        copy->setAutoDefault(false);
        copy->setObjectName("copyIssue");
        panel->addWidget(copy, 0, Qt::AlignLeft);
        connect(copy, &QPushButton::clicked, this, [this] {
            const auto url = issueUrl(recent->currentData().toInt());
            if (!url.isEmpty())
                QApplication::clipboard()->setText(url.toString());
        });
        message = paragraph();
        message->setObjectName("reportStatus");
        outer->addWidget(message);
        auto *actions = new QHBoxLayout;
        reset = button(tr("Discard draft"), "discardReport", actions, [this] { discard(); });
        back = button(tr("Edit"), "editReport", actions, [this] { review(false); });
        actions->addStretch();
        next = button(tr("Review"), "reviewReport", actions, [this] { review(true); });
        send = button(tr("Post public issue"), "sendReport", actions, [this] { submit(); });
        button(tr("Close"), "closeReport", actions, [this] { reject(); });
        outer->addLayout(actions);
        populate();
        connect(title, &QLineEdit::textChanged, this, &Feedback::updateDraft);
        connect(description, &QPlainTextEdit::textChanged, this, &Feedback::updateDraft);
        connect(kind, &QComboBox::currentIndexChanged, this, &Feedback::updateDraft);
        connect(diagnostics, &QCheckBox::clicked, this, &Feedback::includeDetails);
        connect(consent, &QCheckBox::toggled, this, &Feedback::refresh);
        if (unreadable)
            message->setText(tr("Saved feedback is unreadable. Reset it only if you accept losing any "
                                "pending report and receipts."));
        else if (reports.draft.attempted)
            message->setText(tr(
                "This report may already be public. Retry with the same submission ID to check the result."));
    }

    ~Feedback() override {
        if (dirty && !closing)
            reports.save(path);
    }

    void done(int result) override {
        closing = true;
        if (job) {
            job->cancel();
            job = nullptr;
        }
        if (dirty && !save())
            app.notice(tr("Your last feedback changes could not be saved."));
        QDialog::done(result);
    }

private:
    template <class Action>
    QPushButton *button(const QString &text, const QString &name, QHBoxLayout *layout, Action action) {
        auto *widget = new QPushButton(text);
        widget->setObjectName(name);
        widget->setAutoDefault(false);
        connect(widget, &QPushButton::clicked, this, action);
        layout->addWidget(widget);
        return widget;
    }

    void populate() {
        populating = true;
        const auto &draft = reports.draft;
        kind->setCurrentIndex(kind->findData(draft.kind));
        title->setText(draft.title);
        description->setPlainText(draft.description);
        diagnostics->setChecked(!draft.diagnostics.isEmpty());
        thumbnail();
        recent->clear();
        for (const auto &receipt : std::as_const(reports.receipts)) {
            const auto data = receipt.toObject();
            const auto number = data.value("issueNumber").toInt();
            recent->addItem(tr("#%1 · %2").arg(number).arg(data.value("title").toString()), number);
        }
        populating = false;
        review(draft.attempted);
    }

    void refresh() {
        const auto &draft = reports.draft;
        const bool editable = !reviewing && !unreadable;
        kind->setEnabled(editable);
        title->setReadOnly(!editable);
        description->setReadOnly(!editable);
        count->setText(tr("%1 of %2 characters").arg(draft.description.size()).arg(descriptionLimit));
        diagnostics->setEnabled(editable);
        details->setVisible(!draft.diagnostics.isEmpty());
        details->setText(QString::fromUtf8(QJsonDocument(draft.diagnostics).toJson(QJsonDocument::Compact)));
        capture->setVisible(editable);
        attach->setVisible(editable);
        remove->setVisible(editable && !draft.picture.isEmpty());
        picture->setVisible(!draft.picture.isEmpty());
        notice->setVisible(reviewing);
        consent->setVisible(reviewing);
        consent->setEnabled(!job);
        next->setVisible(editable);
        next->setEnabled(draft.ready());
        reset->setText(unreadable ? tr("Reset feedback") : tr("Discard draft"));
        reset->setEnabled(!job && (unreadable || !draft.empty()));
        back->setVisible(reviewing && !draft.attempted);
        send->setVisible(reviewing);
        send->setText(job ? tr("Sending…") : draft.attempted ? tr("Retry report") : tr("Post public issue"));
        send->setEnabled(!job && reviewing && consent->isChecked() && draft.ready());
        recent->setVisible(!reviewing && !reports.receipts.isEmpty());
        copy->setVisible(!reviewing && !reports.receipts.isEmpty());
    }

    void review(bool enabled) {
        reviewing = enabled;
        consent->setChecked(false);
        refresh();
        if (reviewing)
            consent->setFocus();
    }

    void changed() {
        dirty = true;
        message->clear();
        saveTimer.start();
        refresh();
    }

    void updateDraft() {
        if (populating || reviewing || unreadable || closing)
            return;
        auto &draft = reports.draft;
        const auto text = description->toPlainText();
        if (!draft.setText(title->text(), text)) {
            const QSignalBlocker titleSignals(title);
            const QSignalBlocker descriptionSignals(description);
            if (title->text() != draft.title)
                title->setText(draft.title);
            if (text != draft.description) {
                description->undo();
                if (description->toPlainText() != draft.description)
                    description->setPlainText(draft.description);
            }
            message->setText(text.size() > descriptionLimit
                                 ? tr("Keep the description within %1 characters.").arg(descriptionLimit)
                                 : tr("Remove unsupported control characters before continuing."));
            return;
        }
        draft.kind = kind->currentData().toString();
        changed();
    }

    void includeDetails(bool value) {
        if (value) {
            const auto &state = app.state();
            const auto player = state.status == PlaybackStatus::Stopped ? "none"
                                : state.hasVideo                        ? "video"
                                                                        : "audio";
            try {
                reports.draft.diagnostics = {
                    {"appVersion", QStringLiteral(VIDERE_VERSION)},
                    {"playerType", player},
                    {"proxyEnabled", app.store().setting("network/proxyEnabled", false).toBool()}};
            } catch (const std::exception &) {
                diagnostics->setChecked(false);
                message->setText(tr("Could not collect technical details."));
                return;
            }
        } else
            reports.draft.diagnostics = {};
        changed();
    }

    void thumbnail() {
        if (reports.draft.picture.isEmpty()) {
            picture->setIcon({});
            return;
        }
        const auto image = QPixmap::fromImage(QImage::fromData(reports.draft.picture, "PNG"));
        const auto thumb = image.scaled(300, 175, Qt::KeepAspectRatio, Qt::SmoothTransformation);
        picture->setIcon(QIcon(thumb));
        picture->setIconSize(thumb.size());
    }

    bool setPicture(const QImage &image) {
        if (reviewing || closing || unreadable)
            return false;
        const auto bytes = encodePicture(image);
        if (!image.isNull() && bytes.isEmpty()) {
            message->setText(tr("Could not prepare the image. Select a smaller image under 2 MiB."));
            return false;
        }
        reports.draft.picture = bytes;
        thumbnail();
        changed();
        return true;
    }

    void captureApp() {
        auto size = window.size();
        if (qMax(size.width(), size.height()) > pictureSide)
            size.scale(pictureSide, pictureSide, Qt::KeepAspectRatio);
        if (size.isEmpty()) {
            message->setText(tr("Could not capture the app window."));
            return;
        }
        QImage image(size, QImage::Format_RGB32);
        image.fill(Qt::black);
        QPainter painter(&image);
        painter.scale(double(size.width()) / window.width(), double(size.height()) / window.height());
        window.render(&painter);
        painter.end();
        setPicture(image);
    }

    void chooseFile() {
        auto *dialog = new QFileDialog(this, tr("Choose a screenshot"));
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        dialog->setFileMode(QFileDialog::ExistingFile);
        dialog->setNameFilter(tr("Images (*.png *.jpg *.jpeg)"));
        connect(dialog, &QFileDialog::fileSelected, this, [this](const QString &file) {
            const QFileInfo info(file);
            if (!info.isFile() || info.size() > 10 * 1024 * 1024) {
                message->setText(tr("Choose a local image up to 10 MiB."));
                return;
            }
            QImageReader reader(file);
            reader.setAutoTransform(true);
            const auto size = reader.size();
            const auto format = reader.format().toLower();
            if ((format == "png" || format == "jpeg") && !size.isEmpty() && size.width() <= 4096 &&
                size.height() <= 4096) {
                if (qMax(size.width(), size.height()) > pictureSide)
                    reader.setScaledSize(size.scaled(pictureSide, pictureSide, Qt::KeepAspectRatio));
                const auto image = reader.read();
                if (!image.isNull()) {
                    setPicture(image);
                    return;
                }
            }
            message->setText(tr("Choose a readable PNG or JPEG up to 4096 pixels per side and 10 MiB."));
        });
        dialog->open();
    }

    void enlarge() {
        auto *dialog = new QDialog(this);
        dialog->setWindowTitle(tr("Review screenshot"));
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        auto *outer = new QVBoxLayout(dialog);
        const auto image = QImage::fromData(reports.draft.picture, "PNG");
        auto *canvas = new PictureReview(image, !reviewing);
        if (!reviewing) {
            const auto hide = tr("Drag over private details to cover them in black.");
            auto *guidance = paragraph(hide);
            outer->addWidget(guidance);
            auto *highlight = new QCheckBox(tr("Highlight instead of hiding"));
            connect(highlight, &QCheckBox::toggled, guidance, [guidance, hide](bool checked) {
                guidance->setText(checked ? tr("The red outline leaves the selected area visible.") : hide);
            });
            connect(highlight, &QCheckBox::toggled, canvas, &PictureReview::setHighlight);
            outer->addWidget(highlight);
        }
        scrollPanel(outer)->addWidget(canvas);
        auto *actions = new QHBoxLayout;
        if (!reviewing) {
            button(tr("Undo"), "undoPicture", actions, [canvas] { canvas->undo(); });
            actions->addStretch();
            auto *error = paragraph();
            error->hide();
            outer->addWidget(error);
            button(tr("Apply"), "applyPicture", actions, [this, dialog, canvas, error] {
                if (setPicture(canvas->result())) {
                    dialog->accept();
                    return;
                }
                error->setText(tr("Changes could not be applied. The original image is still attached. "
                                  "Choose a smaller image or remove it before sharing."));
                error->show();
            });
        }
        button(reviewing ? tr("Close") : tr("Cancel"), "closePicture", actions,
               [dialog] { dialog->reject(); });
        outer->addLayout(actions);
        fitDialog(*dialog, {660, 470});
        dialog->open();
    }

    bool save() {
        saveTimer.stop();
        dirty = !reports.save(path);
        if (dirty)
            message->setText(tr("Could not save your feedback on this device."));
        return !dirty;
    }

    void discard() {
        auto *confirm = new QMessageBox(
            QMessageBox::Question, tr("Discard feedback"),
            unreadable ? tr("Erase the unreadable draft and local receipts? A report may already be public.")
            : reports.draft.attempted
                ? tr("Discard the saved report? It may already be public. This will remove its retry ID.")
                : tr("Discard the current draft and any attachment?"),
            QMessageBox::Discard | QMessageBox::Cancel, this);
        confirm->setDefaultButton(QMessageBox::Cancel);
        confirm->setAttribute(Qt::WA_DeleteOnClose);
        connect(confirm, &QMessageBox::finished, this, [this](int answer) {
            if (closing || answer != QMessageBox::Discard)
                return;
            Reports replacement;
            replacement.receipts = reports.receipts;
            if (!replacement.save(path)) {
                message->setText(tr("Could not discard this draft."));
                return;
            }
            saveTimer.stop();
            reports = replacement;
            dirty = unreadable = false;
            message->clear();
            populate();
        });
        confirm->open();
    }

    void submit() {
        auto &draft = reports.draft;
        if (job || closing || unreadable || !reviewing || !consent->isChecked() || !draft.ready())
            return;
        const bool retry = draft.attempted;
        draft.attempted = true;
        if (!save()) {
            draft.attempted = retry;
            consent->setChecked(false);
            return;
        }
        job = new Request(app.store(), network, this);
        connect(job, &Request::finished, this,
                [this, retry](const Response &response) { completed(response, retry); });
        message->setText(tr("Sending report…"));
        refresh();
        job->postFeedback(QJsonDocument(draft.request()).toJson(QJsonDocument::Compact));
    }

    void completed(const Response &response, bool retry) {
        job = nullptr;
        const int code = response.httpStatus;
        if ((code == 200 || code == 201) && reports.confirm(response.json.object())) {
            const auto issue = reports.receipts.first().toObject().value("issueNumber").toInt();
            const auto success = tr("Published as issue #%1.").arg(issue);
            const bool stored = save();
            populate();
            message->setText(stored ? success
                                    : success + tr(" Could not save the receipt. Copy the link now."));
            return;
        }
        const bool rejected = response.failure == Failure::Proxy || code == 400 || code == 413 || code == 429;
        if (!retry && rejected) {
            reports.draft.attempted = false;
            if (!save()) {
                reports.draft.attempted = true;
                review(true);
                return;
            }
        }
        review(reports.draft.attempted);
        QString text;
        if (response.failure == Failure::Proxy)
            text = tr("Check your proxy settings. No request was sent.");
        else if (code == 400 || code == 413)
            text = tr("The service rejected this report. Check the fields and attachment size.");
        else if (code == 429)
            text = tr("The service is limiting requests.");
        else if (code == 502)
            text = tr("GitHub did not confirm issue creation.");
        else if (code == 503)
            text = tr("The feedback service is temporarily unavailable.");
        else if (code == 409)
            text = tr("The service already has different content under this ID. Check for an existing issue "
                      "before discarding.");
        else if (code == 202)
            text = tr("The service is still processing this report.");
        else if (response.failure == Failure::Timeout)
            text = tr("The request timed out.");
        else if (response.failure == Failure::RouteChanged)
            text = tr("Your network route changed during the request.");
        else
            text = tr("The service did not confirm a new issue.");
        if (response.retryAfter)
            text += tr(" Try again in %1 seconds.").arg(response.retryAfter);
        if (reports.draft.attempted)
            text += tr(" Retry with the same ID to avoid duplicate issues.");
        message->setText(text);
    }

    App &app;
    QMainWindow &window;
    Network network;
    QString path;
    Reports reports;
    QTimer saveTimer;
    Request *job = nullptr;
    bool unreadable = false;
    bool dirty = false;
    bool reviewing = false;
    bool closing = false;
    bool populating = false;
    QComboBox *kind, *recent;
    QLineEdit *title;
    QPlainTextEdit *description;
    QCheckBox *diagnostics, *consent;
    QLabel *count, *details, *message, *notice;
    QPushButton *capture, *attach, *remove, *picture, *back, *reset, *next, *send, *copy;
};

}

QDialog *feedbackDialog(App &app, QMainWindow &window, const Network &network) {
    return new Feedback(app, window, network);
}

}
