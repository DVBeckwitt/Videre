#include "internal.h"
#include "models.h"

#include <QApplication>
#include <QClipboard>
#include <QComboBox>
#include <QDesktopServices>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFile>
#include <QLabel>
#include <QMainWindow>
#include <QPushButton>
#include <QTextBrowser>
#include <QVBoxLayout>

namespace videre::support {
namespace {

class Notes final : public QTextBrowser {
    Q_DECLARE_TR_FUNCTIONS(Notes)
public:
    Notes() {
        setOpenLinks(false);
        setOpenExternalLinks(false);
        setAccessibleName(tr("Release notes"));
        setObjectName("notesBody");
    }

    bool read(const QString &version) {
        clear();
        QFile file(":/videre/releases/v" + version + ".md");
        if (!file.open(QIODevice::ReadOnly))
            return false;
        const auto markdown = file.readAll();
        if (markdown.isEmpty() || file.error() != QFile::NoError)
            return false;
        document()->setMarkdown(QString::fromUtf8(markdown),
                                QTextDocument::MarkdownFeatures(QTextDocument::MarkdownDialectGitHub) |
                                    QTextDocument::MarkdownNoHTML);
        moveCursor(QTextCursor::Start);
        return true;
    }

protected:
    QVariant loadResource(int, const QUrl &) override { return {}; }
};

QUrl releaseUrl(const QString &version) {
    return QUrl("https://github.com/DVBeckwitt/Videre/releases/tag/v" + version);
}

}

QDialog *notesDialog(QMainWindow &window) {
    auto *dialog = new QDialog(&window);
    dialog->setWindowTitle(Notes::tr("Release notes"));
    dialog->setObjectName("releaseNotesDialog");
    fitDialog(*dialog, {740, 580});
    auto *box = new QVBoxLayout(dialog);
    auto *versions = new QComboBox;
    versions->setObjectName("notesVersion");
    versions->setAccessibleName(Notes::tr("Release version"));
    versions->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Fixed);
    const QString installed = QStringLiteral(VIDERE_VERSION);
    auto available = noteVersions();
    if (!available.contains(installed))
        available.prepend(installed);
    for (const auto &version : std::as_const(available))
        versions->addItem(version == installed ? Notes::tr("%1  ·  Installed").arg(version) : version,
                          version);
    versions->setCurrentIndex(versions->findData(installed));
    box->addWidget(versions);
    auto *label = paragraph(Notes::tr("These notes include changes specific to Android."));
    box->addWidget(label);
    auto *body = new Notes;
    box->addWidget(body, 1);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close);
    auto *copy = buttons->addButton(Notes::tr("Copy release link"), QDialogButtonBox::ActionRole);
    copy->setObjectName("copyNotesLink");
    copy->setAutoDefault(false);
    box->addWidget(buttons);
    auto select = [versions, body, copy, label] {
        label->setText(Notes::tr("These notes include changes specific to Android."));
        const bool available = body->read(versions->currentData().toString());
        copy->setEnabled(available);
        if (!available)
            body->setPlainText(Notes::tr("Release notes are unavailable for this version."));
    };
    QObject::connect(versions, &QComboBox::currentIndexChanged, dialog, select);
    QObject::connect(copy, &QPushButton::clicked, dialog, [versions] {
        QApplication::clipboard()->setText(releaseUrl(versions->currentData().toString()).toString());
    });
    QObject::connect(body, &QTextBrowser::anchorClicked, dialog, [versions, label](const QUrl &link) {
        const auto version = versions->currentData().toString();
        const QUrl source("https://github.com/DVBeckwitt/Videre/blob/v" + version + "/docs/releases/v" +
                          version + ".md");
        const auto url = source.resolved(link);
        if (!url.isValid() || url.scheme() != "https" || url.host().isEmpty() || !url.userInfo().isEmpty() ||
            !QDesktopServices::openUrl(url))
            label->setText(Notes::tr("Could not open this link in your browser."));
    });
    QObject::connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    select();
    return dialog;
}
}
