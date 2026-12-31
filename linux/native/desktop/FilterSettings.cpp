#include "FilterSettings.h"

#include "core/store.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFormLayout>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QMessageBox>
#include <QPushButton>
#include <QRegularExpression>
#include <QScrollArea>
#include <QTimeEdit>
#include <QUuid>
#include <QVBoxLayout>

#include <utility>

namespace videre {
namespace {

QJsonObject record(const MediaItem &item) {
    return QJsonDocument::fromJson(item.extra.value("text").toString().toUtf8()).object();
}

class Editor final : public QDialog {
public:
    Editor(Store &store, MediaItem item, QWidget *parent)
        : QDialog(parent), store_(store), profile_(store.profileId()), item_(std::move(item)) {
        setAttribute(Qt::WA_DeleteOnClose);
        connect(&store_, &Store::profileAboutToChange, this, &QDialog::reject);
        setObjectName("filterEditor");
        setWindowTitle(item_.id.isEmpty() ? tr("Add video filter") : tr("Edit video filter"));
        auto *layout = new QVBoxLayout(this);
        auto *scroll = new QScrollArea;
        scroll->setWidgetResizable(true);
        scroll->setFrameShape(QFrame::NoFrame);
        auto *formWidget = new QWidget;
        auto *form = new QFormLayout(formWidget);
        form->setRowWrapPolicy(QFormLayout::WrapLongRows);
        scroll->setWidget(formWidget);
        layout->addWidget(scroll, 1);
        const auto rule = record(item_);
        channel_->setObjectName("filterChannel");
        channel_->setText(rule.value("channelId").toString());
        channel_->setPlaceholderText(tr("All channels"));
        form->addRow(tr("Channel ID"), channel_);
        type_->setObjectName("filterType");
        type_->addItem(tr("Video title"), "title");
        type_->addItem(tr("Channel name"), "channelName");
        type_->addItem(tr("Length in seconds"), "length");
        type_->addItem(tr("Entire channel"), "all");
        form->addRow(tr("Match"), type_);
        operation_->setObjectName("filterOperation");
        form->addRow(tr("Condition"), operation_);
        value_->setObjectName("filterValue");
        value_->setMaxLength(1000);
        value_->setText(rule.value("value").toString());
        form->addRow(tr("Value"), value_);
        connect(type_, &QComboBox::currentIndexChanged, this, &Editor::updateType);
        const auto type = rule.value("filterAll").toBool() ? QStringLiteral("all") : rule.value("type").toString(rule.value("dbType").toString());
        type_->setCurrentIndex(qMax(0, type_->findData(type)));
        updateType();
        operation_->setCurrentIndex(qMax(0, operation_->findData(rule.value("operation").toString(rule.value("dbOperation").toString()))));
        hide_->setObjectName("filterHide");
        hide_->setText(tr("Hide matches instead of masking them"));
        hide_->setChecked(rule.value("hideFromFeed").toBool());
        form->addRow(hide_);
        const auto enabled = rule.value("daysOfWeek").toArray();
        auto *days = new QHBoxLayout;
        for (int day = 1; day <= 7; ++day) {
            auto *check = new QCheckBox(locale().dayName(day, QLocale::ShortFormat));
            check->setAccessibleName(locale().dayName(day));
            check->setChecked(enabled.isEmpty() || enabled.contains(day));
            days->addWidget(check);
            weekdays_.append(check);
        }
        form->addRow(tr("Active days"), days);
        auto addClock = [&](QTimeEdit *clock, const QString &label, const QString &key, const QString &fallback) {
            clock->setObjectName(key);
            clock->setDisplayFormat("HH:mm:ss");
            clock->setTime(QTime::fromString(rule.value(key).toString(fallback), "HH:mm:ss"));
            form->addRow(label, clock);
        };
        addClock(start_, tr("From"), "startTime", "00:00:00");
        addClock(end_, tr("Until"), "endTime", "23:59:59");
        error_->setObjectName("filterError");
        error_->setTextFormat(Qt::PlainText);
        error_->setWordWrap(true);
        error_->hide();
        layout->addWidget(error_);
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Save | QDialogButtonBox::Cancel);
        connect(buttons, &QDialogButtonBox::accepted, this, &Editor::save);
        connect(buttons, &QDialogButtonBox::rejected, this, &QDialog::reject);
        layout->addWidget(buttons);
        resize(560, 440);
    }

private:
    void updateType() {
        const auto type = type_->currentData().toString();
        const bool seconds = type == "length";
        operation_->clear();
        operation_->addItem(seconds ? tr("Shorter than") : tr("Contains"), seconds ? "lowerThan" : "contain");
        operation_->addItem(seconds ? tr("Longer than") : tr("Does not contain"), seconds ? "higherThan" : "notContain");
        operation_->setEnabled(type != "all");
        value_->setEnabled(type != "all");
        value_->setPlaceholderText(seconds ? tr("Seconds") : tr("Case-insensitive regular expression"));
    }

    void report(const QString &message) {
        error_->setText(message);
        error_->show();
    }

    void save() {
        const auto type = type_->currentData().toString();
        const auto operation = operation_->currentData().toString();
        const auto channel = channel_->text().trimmed();
        const bool all = type == "all";
        const auto value = all ? QString{} : value_->text();
        if (all && channel.isEmpty())
            return report(tr("Enter a channel ID."));
        if (!all && value.trimmed().isEmpty())
            return report(tr("Enter a value."));
        if (type == "length") {
            bool ok;
            const auto seconds = value.toLongLong(&ok);
            if (!ok || seconds < 0)
                return report(tr("Enter a whole number of seconds."));
        } else if (!all && !QRegularExpression(value).isValid()) {
            return report(tr("Enter a valid regular expression."));
        }
        QJsonArray days;
        for (int i = 0; i < weekdays_.size(); ++i) {
            if (weekdays_.at(i)->isChecked())
                days.append(i + 1);
        }
        if (days.isEmpty())
            return report(tr("Select at least one day."));
        if (start_->time() > end_->time())
            return report(tr("Use separate filters for times before and after midnight."));
        if (store_.profileId() != profile_)
            return reject();
        if (!item_.id.isEmpty() && !store_.contains("filters", item_))
            return report(tr("This filter no longer exists."));
        if (item_.id.isEmpty())
            item_.id = QUuid::createUuid().toString(QUuid::WithoutBraces);
        item_.authorId = channel;
        item_.title = value;
        QJsonObject rule{
            {"uuid", item_.id}, {"channelId", channel.isEmpty() ? QJsonValue::Null : QJsonValue(channel)},
            {"filterAll", all}, {"hideFromFeed", hide_->isChecked()}, {"daysOfWeek", days},
            {"startTime", start_->time().toString("HH:mm:ss")}, {"endTime", end_->time().toString("HH:mm:ss")},
            {"type", all ? QJsonValue::Null : QJsonValue(type)}, {"dbType", all ? QString{} : type},
            {"operation", all ? QJsonValue::Null : QJsonValue(operation)}, {"dbOperation", all ? QString{} : operation},
            {"value", all ? QJsonValue::Null : QJsonValue(value)}
        };
        item_.extra["text"] = QString::fromUtf8(QJsonDocument(rule).toJson(QJsonDocument::Compact));
        store_.save("filters", item_);
        accept();
    }

    Store &store_;
    const QString profile_;
    MediaItem item_;
    QLineEdit *channel_ = new QLineEdit;
    QComboBox *type_ = new QComboBox;
    QComboBox *operation_ = new QComboBox;
    QLineEdit *value_ = new QLineEdit;
    QCheckBox *hide_ = new QCheckBox;
    QList<QCheckBox *> weekdays_;
    QTimeEdit *start_ = new QTimeEdit;
    QTimeEdit *end_ = new QTimeEdit;
    QLabel *error_ = new QLabel;
};

}

void showFilterSettings(Store &store, QWidget *parent) {
    auto *dialog = new QDialog(parent);
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    dialog->setObjectName("videoFilters");
    dialog->setWindowTitle(QObject::tr("Video filters"));
    auto *layout = new QVBoxLayout(dialog);
    auto *list = new QListWidget;
    list->setAccessibleName(dialog->windowTitle());
    layout->addWidget(list);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close);
    auto *add = buttons->addButton(QObject::tr("Add"), QDialogButtonBox::ActionRole);
    auto *edit = buttons->addButton(QObject::tr("Edit"), QDialogButtonBox::ActionRole);
    auto *remove = buttons->addButton(QObject::tr("Remove"), QDialogButtonBox::ActionRole);
    add->setObjectName("addFilter");
    edit->setObjectName("editFilter");
    remove->setObjectName("removeFilter");
    layout->addWidget(buttons);
    auto refresh = [&store, list, edit, remove] {
        list->clear();
        for (const auto &item : store.items("filters")) {
            const auto rule = record(item);
            auto *row = new QListWidgetItem(list);
            const auto title = rule.value("filterAll").toBool() ? item.authorId : item.title;
            row->setText((rule.value("hideFromFeed").toBool() ? QObject::tr("Hide · ") : QObject::tr("Mask · ")) + title);
            row->setData(Qt::UserRole, QVariant::fromValue(item));
        }
        edit->setEnabled(list->count() > 0);
        remove->setEnabled(list->count() > 0);
        if (list->count())
            list->setCurrentRow(0);
    };
    QObject::connect(&store, &Store::collectionChanged, dialog, [refresh](const QString &name) {
        if (name == "filters")
            refresh();
    });
    QObject::connect(&store, &Store::profileAboutToChange, dialog, &QDialog::reject);
    QObject::connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    QObject::connect(add, &QPushButton::clicked, dialog, [&store, dialog] { (new Editor(store, {}, dialog))->open(); });
    QObject::connect(edit, &QPushButton::clicked, dialog, [&store, list, dialog] {
        if (auto *row = list->currentItem())
            (new Editor(store, row->data(Qt::UserRole).value<MediaItem>(), dialog))->open();
    });
    QObject::connect(list, &QListWidget::itemActivated, edit, &QPushButton::click);
    QObject::connect(remove, &QPushButton::clicked, dialog, [&store, list, dialog] {
        if (!list->currentItem())
            return;
        const auto item = list->currentItem()->data(Qt::UserRole).value<MediaItem>();
        auto *confirm = new QMessageBox(QMessageBox::Question, QObject::tr("Remove filter"),
                                        QObject::tr("Remove the selected video filter?"),
                                        QMessageBox::Yes | QMessageBox::Cancel, dialog);
        confirm->setAttribute(Qt::WA_DeleteOnClose);
        confirm->setDefaultButton(QMessageBox::Cancel);
        const auto profile = store.profileId();
        QObject::connect(confirm, &QDialog::finished, dialog, [&store, item, profile](int result) {
            if (result == QMessageBox::Yes && profile == store.profileId())
                store.remove("filters", item);
        });
        confirm->open();
    });
    refresh();
    dialog->resize(500, 350);
    dialog->open();
}

}
