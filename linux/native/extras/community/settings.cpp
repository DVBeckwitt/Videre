#include "settings.h"
#include "community.h"
#include "core/app.h"

#include <QApplication>
#include <QComboBox>
#include <QDateTime>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFormLayout>
#include <QLabel>
#include <QListWidget>
#include <QLocale>
#include <QMap>
#include <QPushButton>
#include <QScreen>
#include <QScrollArea>
#include <QStyle>
#include <QTabWidget>
#include <QVBoxLayout>
#include <QWheelEvent>

namespace videre::community {
namespace {

QLabel *note(const QString &text = {}) {
    auto *label = new QLabel(text);
    label->setTextFormat(Qt::PlainText);
    label->setWordWrap(true);
    return label;
}

QPushButton *button(const QString &text, const QString &name) {
    auto *control = new QPushButton(text);
    control->setObjectName(name);
    control->setAutoDefault(false);
    return control;
}

class RuleSelector final : public QComboBox {
public:
    RuleSelector() { setFocusPolicy(Qt::StrongFocus); }

protected:
    void wheelEvent(QWheelEvent *event) override { event->ignore(); }
};

QString updateText(const Status &status, bool paused) {
    QStringList lines;
    if (paused) {
        lines << QObject::tr("List updates are paused in incognito mode.");
        if (status.available)
            lines << QObject::tr("The saved list may be out of date.");
        else
            lines << (status.refreshing
                          ? QObject::tr("Checking for a saved list…")
                          : QObject::tr("No verified list is available. Matches cannot be filtered."));
    } else if (status.refreshing)
        lines << QObject::tr("Updating list…");
    else if (status.failed)
        lines << (status.available ? QObject::tr("The update failed. Using the last verified list.")
                                   : QObject::tr("The list could not be loaded. Refresh to try again."));
    else if (!status.available)
        lines << QObject::tr("Waiting for the first list update.");
    if (status.updatedMs > 0) {
        const auto date = QDateTime::fromMSecsSinceEpoch(status.updatedMs);
        lines << QObject::tr("Last verified update %1").arg(QLocale().toString(date, QLocale::ShortFormat));
    } else if (status.available) {
        lines << QObject::tr("Verified list available.");
    }
    return lines.join('\n');
}

class ListPage final : public QScrollArea {
public:
    ListPage(Store &store, Community &service, List source) : store(store), service(service), source(source) {
        const bool music = source == List::Aimusic;
        const QString prefix = music ? "aimusic" : "aislist";
        setWidgetResizable(true);
        setFrameShape(QFrame::NoFrame);
        auto *body = new QWidget;
        auto *layout = new QVBoxLayout(body);
        layout->setSizeConstraint(QLayout::SetMinAndMaxSize);
        layout->addWidget(note(
            music
                ? tr("Videre compares uploader channel IDs with Flow’s list in Music search and discovery. "
                     "Songs from other uploaders may still appear.")
                : tr("AiSList covers YouTube and Music browsing when a channel ID or handle is available.")));
        auto *form = new QFormLayout;
        form->setFieldGrowthPolicy(QFormLayout::AllNonFixedFieldsGrow);
        form->setRowWrapPolicy(QFormLayout::WrapLongRows);
        layout->addLayout(form);
        if (music) {
            addRule(form, Rule::Music, "communityMusic", tr("Flow AI music list"));
        } else {
            addRule(form, Rule::YoutubeBlock, "communityYoutubeBlock", tr("AiSList block list"));
            addRule(form, Rule::YoutubeWarn, "communityYoutubeWarn", tr("AiSList warning list"));
            recommended = button(tr("Hide block list matches and label warnings"), "communityRecommended");
            layout->addWidget(recommended, 0, Qt::AlignLeft);
            connect(recommended, &QPushButton::clicked, this, [this] {
                if (isVisible())
                    saved(this->service.useRecommended());
            });
        }
        status = note();
        status->setObjectName(prefix + "Status");
        layout->addWidget(status);
        refresh = button(tr("Refresh list"), prefix + "Refresh");
        layout->addWidget(refresh, 0, Qt::AlignLeft);
        connect(refresh, &QPushButton::clicked, this, [this] {
            if (isVisible() && refresh->isEnabled())
                this->service.refresh(this->source);
        });
        failure = note(tr("Could not save the change. Try again."));
        failure->setObjectName(prefix + "Failure");
        failure->hide();
        layout->addWidget(failure);
        count = note();
        count->setObjectName(prefix + "Count");
        layout->addWidget(count);
        allowed = new QListWidget;
        allowed->setObjectName(prefix + "Allowed");
        allowed->setAccessibleName(tr("Allowed channels"));
        allowed->setUniformItemSizes(true);
        layout->addWidget(allowed, 1);
        remove = button(tr("Remove exception"), prefix + "Remove");
        remove->setEnabled(false);
        layout->addWidget(remove, 0, Qt::AlignLeft);
        connect(allowed, &QListWidget::itemSelectionChanged, this,
                [this] { remove->setEnabled(!allowed->selectedItems().isEmpty()); });
        connect(remove, &QPushButton::clicked, this, [this] {
            const auto selected = allowed->selectedItems();
            if (!isVisible() || selected.size() != 1)
                return;
            const auto id = selected.first()->text();
            saved(this->service.removeException(this->source, id));
        });
        layout->addWidget(
            note(music ? tr("Flow’s AI music list combines Soul Over AI (CC BY 4.0) and Spotify AI Blocker "
                            "by CennoxX (MIT) and maps artists to YouTube channel IDs.")
                       : tr("AiSList by Override92 and contributors, served by Flow. Licensed under CC BY-NC "
                            "4.0.")));
        layout->addStretch();
        setWidget(body);
        connect(&service, &Community::changed, this, &ListPage::reload);
        connect(&store, &Store::settingChanged, this, [this](const QString &key) {
            if (key == "incognito")
                reload();
        });
        reload();
    }

private:
    Store &store;
    Community &service;
    List source;
    QMap<Rule, QComboBox *> choices;
    QPushButton *recommended = nullptr;
    QLabel *status;
    QPushButton *refresh;
    QLabel *failure;
    QLabel *count;
    QListWidget *allowed;
    QPushButton *remove;
    QStringList identities;

    void addRule(QFormLayout *form, Rule rule, const QString &name, const QString &label) {
        auto *box = new RuleSelector;
        box->setObjectName(name);
        box->setAccessibleName(label);
        box->addItem(tr("Off"), int(Action::Off));
        box->addItem(tr("Label matches"), int(Action::Label));
        box->addItem(tr("Hide matches"), int(Action::Hide));
        choices.insert(rule, box);
        form->addRow(label, box);
        connect(box, &QComboBox::activated, this, [this, box, rule](int index) {
            if (!isVisible() || index < 0)
                return;
            const auto action = Action(box->itemData(index).toInt());
            if (action != service.action(rule))
                saved(service.setAction(rule, action));
        });
    }

    void saved(bool success) {
        failure->setVisible(!success);
        if (!success)
            reload();
    }

    void reload() {
        for (auto it = choices.cbegin(); it != choices.cend(); ++it)
            it.value()->setCurrentIndex(it.value()->findData(int(service.action(it.key()))));
        if (recommended)
            recommended->setEnabled(service.action(Rule::YoutubeBlock) != Action::Hide ||
                                    service.action(Rule::YoutubeWarn) != Action::Label);
        const bool enabled = service.enabled(source);
        const auto current = service.status(source);
        const bool paused = store.setting("incognito", false).toBool();
        status->setVisible(enabled);
        status->setText(updateText(current, paused));
        refresh->setVisible(enabled);
        refresh->setEnabled(enabled && !paused && !current.refreshing);
        refresh->setAccessibleDescription(status->text());
        auto ids = service.exceptions(source);
        count->setText(ids.isEmpty()
                           ? tr("Allow a channel from its match label to keep it visible in this list.")
                       : ids.size() == 1 ? tr("1 allowed channel")
                                         : tr("%1 allowed channels").arg(ids.size()));
        allowed->setVisible(!ids.isEmpty());
        remove->setVisible(!ids.isEmpty());
        if (identities == ids)
            return;
        const auto selected = identities.value(allowed->currentRow());
        identities = ids;
        allowed->clear();
        allowed->addItems(identities);
        allowed->setCurrentRow(identities.indexOf(selected));
    }
};

}

QDialog *openSettings(App &app, Community &service) {
    auto *dialog = new QDialog(QApplication::activeWindow());
    dialog->setObjectName("communitySettings");
    dialog->setWindowTitle(QObject::tr("AI content filters"));
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    auto *layout = new QVBoxLayout(dialog);
    layout->addWidget(note(QObject::tr(
        "Community lists flag channels that may publish AI-generated content. "
        "When you choose to label or hide matches, Videre downloads the list from ailist.flow-tube.org "
        "about once a day using this profile’s proxy settings. Matching stays on this device. "
        "Incognito mode pauses list updates.")));
    auto *tabs = new QTabWidget;
    tabs->setObjectName("communityLists");
    tabs->addTab(new ListPage(app.store(), service, List::Aislist), QObject::tr("YouTube channels"));
    tabs->addTab(new ListPage(app.store(), service, List::Aimusic), QObject::tr("Music"));
    layout->addWidget(tabs, 1);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close);
    QObject::connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    layout->addWidget(buttons);
    QObject::connect(&app.store(), &Store::profileAboutToChange, dialog, &QDialog::reject);
    QObject::connect(&service, &QObject::destroyed, dialog, &QDialog::reject);
    auto available = dialog->screen()->availableGeometry().size();
    available.rheight() -= dialog->style()->pixelMetric(QStyle::PM_TitleBarHeight);
    dialog->resize(QSize(570, 570).boundedTo(available));
    dialog->show();
    return dialog;
}

}
