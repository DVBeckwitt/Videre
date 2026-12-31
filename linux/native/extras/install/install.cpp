#include "install.h"
#include "installation.h"

#include <QApplication>
#include <QDialog>
#include <QDialogButtonBox>
#include <QLabel>
#include <QMessageBox>
#include <QPushButton>
#include <QScreen>
#include <QScrollArea>
#include <QVBoxLayout>

namespace videre {
namespace {

class Installer final : public QDialog {
    Q_DECLARE_TR_FUNCTIONS(Installer)
public:
    explicit Installer(QWidget *parent) : QDialog(parent) {
        setWindowTitle(tr("Install Videre"));
        setObjectName("videreInstaller");
        auto *layout = new QVBoxLayout(this);
        auto *area = new QScrollArea;
        area->setFrameShape(QFrame::NoFrame);
        area->setWidgetResizable(true);
        auto *content = new QWidget;
        auto *body = new QVBoxLayout(content);
        body->setContentsMargins(0, 0, 0, 0);
        body->setSizeConstraint(QLayout::SetMinAndMaxSize);
        auto *brand = new QHBoxLayout;
        auto *picture = new QLabel;
        picture->setPixmap(QIcon(":/assets/icon-with-background.png").pixmap(56, 56));
        brand->addWidget(picture);
        auto *name = new QLabel(tr("Videre %1").arg(QCoreApplication::applicationVersion()));
        auto font = name->font();
        font.setPointSizeF(font.pointSizeF() * 1.4);
        font.setBold(true);
        name->setFont(font);
        name->setTextFormat(Qt::PlainText);
        brand->addWidget(name, 1);
        body->addLayout(brand);
        auto paragraph = [body](const QString &text) {
            auto *line = new QLabel(text);
            line->setTextFormat(Qt::PlainText);
            line->setWordWrap(true);
            line->setTextInteractionFlags(Qt::TextSelectableByMouse | Qt::TextSelectableByKeyboard);
            line->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
            body->addWidget(line);
            return line;
        };
        description = paragraph({});
        locations = paragraph({});
        locations->setObjectName("installLocations");
        paragraph(tr("Only your Linux account is affected. Startup and default apps stay as they are."));
        message = paragraph({});
        message->setObjectName("installResult");
        body->addStretch();
        area->setWidget(content);
        layout->addWidget(area, 1);
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close);
        install = buttons->addButton(tr("Install"), QDialogButtonBox::ActionRole);
        install->setObjectName("installVidere");
        uninstall = buttons->addButton(tr("Uninstall"), QDialogButtonBox::DestructiveRole);
        uninstall->setObjectName("uninstallVidere");
        connect(install, &QPushButton::clicked, this, [this] { confirm(false); });
        connect(uninstall, &QPushButton::clicked, this, [this] { confirm(true); });
        connect(buttons, &QDialogButtonBox::rejected, this, &QDialog::reject);
        layout->addWidget(buttons);
        refresh({});
        resize(QSize(540, 390).boundedTo(screen()->availableGeometry().size() * 0.9));
    }

private:
    QLabel *description;
    QLabel *locations;
    QLabel *message;
    QPushButton *install;
    QPushButton *uninstall;

    void refresh(const QString &result) {
        const auto state = installation::inspect();
        description->setText(state.installed ? tr("Manage Videre in your applications menu. Updating "
                                                  "replaces the program, launcher, icon and licenses.")
                                             : tr("Add Videre to your applications menu with shortcuts for "
                                                  "Music, Search, Library and Shuffle."));
        locations->setText(tr("Program\n%1\n\nMenu shortcut\n%2").arg(state.executable, state.launcher));
        locations->setVisible(!state.executable.isEmpty());
        message->setText(result.isEmpty() ? state.error : result);
        message->setVisible(!message->text().isEmpty());
        install->setText(!state.installed ? tr("Install") : state.incomplete ? tr("Repair") : tr("Update"));
        install->setEnabled(state.error.isEmpty());
        uninstall->setVisible(state.installed && state.error.isEmpty());
    }

    void confirm(bool remove) {
        const auto action = remove ? tr("Uninstall") : install->text();
        const auto details = remove
                                 ? tr("Remove the program, menu shortcut, icon and licenses? Your profiles, "
                                      "library, settings and downloads will stay on this computer.")
                                 : tr("Copy this build to your personal applications folder and add Videre "
                                      "to the applications menu?");
        auto *box = new QMessageBox(QMessageBox::Question, tr("%1 Videre").arg(action), details,
                                    QMessageBox::Cancel, this);
        box->setTextFormat(Qt::PlainText);
        box->setAttribute(Qt::WA_DeleteOnClose);
        auto *yes = box->addButton(action, remove ? QMessageBox::DestructiveRole : QMessageBox::AcceptRole);
        yes->setObjectName("confirmInstaller");
        box->setDefaultButton(QMessageBox::Cancel);
        connect(box, &QMessageBox::buttonClicked, this, [this, yes, remove](QAbstractButton *choice) {
            if (choice != yes)
                return;
            QApplication::setOverrideCursor(Qt::WaitCursor);
            const auto error = installation::apply(remove);
            QApplication::restoreOverrideCursor();
            refresh(!error.isEmpty() ? error
                    : remove         ? tr("Videre was removed. Your data was kept.")
                                     : tr("Videre is installed. Open it from your applications menu."));
        });
        box->open();
    }
};

}

int showInstaller(QWidget *parent) {
    Installer dialog(parent);
    dialog.exec();
    return 0;
}
}
