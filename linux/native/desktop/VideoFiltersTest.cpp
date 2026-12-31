#include "VideoFilters.h"
#include "FilterSettings.h"
#include "core/store.h"

#include <QApplication>
#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLabel>
#include <QLineEdit>
#include <QMessageBox>
#include <QPushButton>
#include <QTemporaryDir>
#include <QTest>
#include <QTimeEdit>

using namespace videre;
using Visibility = VideoFilters::Visibility;

namespace {

MediaItem rule(const QJsonObject &overrides = {}) {
    QJsonObject data{{"uuid", "rule"}, {"channelId", QJsonValue::Null}, {"filterAll", false},
                     {"hideFromFeed", false}, {"daysOfWeek", QJsonArray{}},
                     {"startTime", "00:00:00"}, {"endTime", "23:59:59"},
                     {"type", "title"}, {"operation", "contain"}, {"value", R"(^clip\s+\d+$)"}};
    for (auto it = overrides.constBegin(); it != overrides.constEnd(); ++it)
        data.insert(it.key(), it.value());
    MediaItem item;
    item.id = "rule";
    item.extra["text"] = QString::fromUtf8(QJsonDocument(data).toJson(QJsonDocument::Compact));
    return item;
}

MediaItem clip() {
    MediaItem item;
    item.title = "Clip 100";
    item.author = "Author";
    item.authorId = "/channel/creator";
    item.durationMs = 180000;
    return item;
}

const QDateTime monday(QDate(2026, 12, 21), QTime(8, 0));

}

class VideoFiltersTest : public QObject {
    Q_OBJECT
private slots:
    void editorValidatesAndPersistsScheduledRules() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Store store(root.path());
        QWidget parent;
        parent.show();
        showFilterSettings(store, &parent);
        auto *settings = parent.findChild<QDialog *>("videoFilters");
        QVERIFY(settings);
        auto *add = settings->findChild<QPushButton *>("addFilter");
        auto *edit = settings->findChild<QPushButton *>("editFilter");
        QVERIFY(add && edit);
        QVERIFY(!edit->isEnabled());
        add->click();
        auto *editor = settings->findChild<QDialog *>("filterEditor");
        QVERIFY(editor);
        auto *type = editor->findChild<QComboBox *>("filterType");
        auto *value = editor->findChild<QLineEdit *>("filterValue");
        auto *channel = editor->findChild<QLineEdit *>("filterChannel");
        auto *error = editor->findChild<QLabel *>("filterError");
        auto *from = editor->findChild<QTimeEdit *>("startTime");
        auto *until = editor->findChild<QTimeEdit *>("endTime");
        auto *buttons = editor->findChild<QDialogButtonBox *>();
        QVERIFY(type && value && channel && error && from && until && buttons);
        auto *save = buttons->button(QDialogButtonBox::Save);
        QVERIFY(save);
        value->setText("[");
        save->click();
        QVERIFY(error->isVisible());
        QCOMPARE(store.count("filters"), 0);
        type->setCurrentIndex(type->findData("all"));
        QVERIFY(!value->isEnabled());
        save->click();
        QCOMPARE(store.count("filters"), 0);
        type->setCurrentIndex(type->findData("length"));
        channel->setText("creator");
        value->setText("181");
        from->setTime(QTime(8, 0));
        until->setTime(QTime(7, 59));
        save->click();
        QCOMPARE(store.count("filters"), 0);
        until->setTime(QTime(8, 1));
        save->click();
        QCOMPARE(store.count("filters"), 1);
        QVERIFY(edit->isEnabled());
        const auto saved = store.items("filters").first();
        const auto json = QJsonDocument::fromJson(saved.extra.value("text").toString().toUtf8()).object();
        QCOMPARE(json.value("uuid").toString(), saved.id);
        QCOMPARE(json.value("dbType").toString(), "length");
        QCOMPARE(json.value("dbOperation").toString(), "lowerThan");
        QCOMPARE(json.value("startTime").toString(), "08:00:00");
        const VideoFilters first(store.items("filters"));
        QCOMPARE(first.visibility(clip(), monday), Visibility::Mask);
        QCOMPARE(first.visibility(clip(), monday.addSecs(-1)), Visibility::Show);
        edit->click();
        auto *reopened = QApplication::activeModalWidget();
        QVERIFY(reopened && reopened->objectName() == "filterEditor");
        auto *updated = reopened->findChild<QLineEdit *>("filterValue");
        auto *updateButtons = reopened->findChild<QDialogButtonBox *>();
        auto *hide = reopened->findChild<QCheckBox *>("filterHide");
        auto *operation = reopened->findChild<QComboBox *>("filterOperation");
        QVERIFY(updated && updateButtons && hide && operation);
        QCOMPARE(operation->currentData().toString(), "lowerThan");
        QCOMPARE(updated->text(), "181");
        updated->setText("180");
        hide->click();
        updateButtons->button(QDialogButtonBox::Save)->click();
        QCOMPARE(store.count("filters"), 1);
        QCOMPARE(store.items("filters").first().id, saved.id);
        const VideoFilters second(store.items("filters"));
        QCOMPARE(second.visibility(clip(), monday), Visibility::Show);
        auto shorter = clip();
        shorter.durationMs = 179000;
        QCOMPARE(second.visibility(shorter, monday), Visibility::Hide);
    }

    void importedRulesSurviveProfileTransferAndRequireConfirmationToRemove() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Store store(root.path());
        store.save("filters", rule({{"hideFromFeed", true}, {"daysOfWeek", QJsonArray{1}}}));
        const auto backup = store.exportProfile();
        QVERIFY(store.switchProfile(store.addProfile("Fresh")));
        QVERIFY(store.items("filters").isEmpty());
        QString error;
        QVERIFY2(store.importProfile(backup, true, &error), qPrintable(error));
        const VideoFilters imported(store.items("filters"));
        QCOMPARE(imported.visibility(clip(), monday), Visibility::Hide);
        QCOMPARE(imported.visibility(clip(), monday.addDays(1)), Visibility::Show);
        QWidget parent;
        parent.show();
        showFilterSettings(store, &parent);
        auto *remove = parent.findChild<QPushButton *>("removeFilter");
        QVERIFY(remove && remove->isEnabled());
        remove->click();
        auto *confirm = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
        QVERIFY(confirm);
        confirm->button(QMessageBox::Cancel)->click();
        QCOMPARE(store.count("filters"), 1);
        remove->click();
        confirm = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
        QVERIFY(confirm);
        confirm->button(QMessageBox::Yes)->click();
        QCOMPARE(store.count("filters"), 0);
        QVERIFY(!remove->isEnabled());
    }

    void maskingAndFeedHidingAreDistinct() {
        const VideoFilters mask({rule()});
        QCOMPARE(mask.visibility(clip(), monday), Visibility::Mask);
        const VideoFilters combined({rule(), rule({{"hideFromFeed", true}, {"type", "channelName"},
                                                   {"operation", "notContain"}, {"value", "other"}})});
        QCOMPARE(combined.visibility(clip(), monday), Visibility::Hide);
        auto other = clip();
        other.author = "OTHER";
        QCOMPARE(combined.visibility(other, monday), Visibility::Mask);
        other.title = "Other clip";
        QCOMPARE(combined.visibility(other, monday), Visibility::Show);
    }

    void invalidPatternsAndMissingFields() {
        const auto bad = rule({{"type", "channelName"}, {"value", "["}, {"operation", "notContain"}});
        QCOMPARE(VideoFilters({bad}).visibility(clip(), monday), Visibility::Show);
        QCOMPARE(VideoFilters({bad}).visibility({}, monday), Visibility::Show);
        QCOMPARE(VideoFilters({bad, rule()}).visibility(clip(), monday), Visibility::Mask);
        QCOMPARE(VideoFilters({rule({{"type", "channelName"}})}).visibility({}, monday), Visibility::Mask);
        QCOMPARE(VideoFilters({rule()}).visibility({}, monday), Visibility::Show);
        auto subject = clip();
        subject.title = QString(300, 'a') + "!";
        const VideoFilters bounded({rule({{"operation", "notContain"}, {"value", "^(a+)+$"}})});
        QCOMPARE(bounded.visibility(subject, monday), Visibility::Show);
    }

    void wholeChannelNeedsAnExactScopedMatch() {
        auto item = clip();
        const auto byId = rule({{"channelId", "creator"}, {"filterAll", true}, {"value", "impossible"}});
        const auto byPath = rule({{"channelId", "/channel/creator"}, {"filterAll", true}});
        QCOMPARE(VideoFilters({byId}).visibility(item, monday), Visibility::Mask);
        item.authorId = "creator";
        QCOMPARE(VideoFilters({byPath}).visibility(item, monday), Visibility::Mask);
        item.authorId = "creator2";
        QCOMPARE(VideoFilters({byId, byPath}).visibility(item, monday), Visibility::Show);
        QCOMPARE(VideoFilters({rule({{"channelId", "/channel/creator"}})}).visibility(item, monday), Visibility::Show);
        QCOMPARE(VideoFilters({rule({{"filterAll", true}, {"value", "unmatched"}})}).visibility(item, monday), Visibility::Show);
    }

    void durationUsesStrictIntegerSeconds() {
        auto length = [](const QString &operation, const QString &value) {
            return VideoFilters({rule({{"type", "length"}, {"operation", operation}, {"value", value}})});
        };
        QCOMPARE(length("higherThan", "1m").visibility(clip(), monday), Visibility::Show);
        QCOMPARE(length("higherThan", "180").visibility(clip(), monday), Visibility::Show);
        QCOMPARE(length("higherThan", "179").visibility(clip(), monday), Visibility::Mask);
        QCOMPARE(length("lowerThan", "180").visibility(clip(), monday), Visibility::Show);
        QCOMPARE(length("lowerThan", "181").visibility(clip(), monday), Visibility::Mask);
        QCOMPARE(length("lowerThan", "181").visibility({}, monday), Visibility::Show);
    }

    void localWeekdaysAndInclusiveSeconds() {
        const VideoFilters timed({rule({{"startTime", "08:00:00"}, {"endTime", "08:01:00"},
                                         {"daysOfWeek", QJsonArray{1}}})});
        QCOMPARE(timed.visibility(clip(), monday.addMSecs(-1)), Visibility::Show);
        QCOMPARE(timed.visibility(clip(), monday), Visibility::Mask);
        QCOMPARE(timed.visibility(clip(), monday.addMSecs(60999)), Visibility::Mask);
        QCOMPARE(timed.visibility(clip(), monday.addSecs(61)), Visibility::Show);
        QCOMPARE(timed.visibility(clip(), monday.addDays(1)), Visibility::Show);
        QCOMPARE(VideoFilters({rule()}).visibility(clip(), monday.addDays(1)), Visibility::Mask);
        const VideoFilters overnight({rule({{"startTime", "22:00:00"}, {"endTime", "04:00:00"}})});
        QCOMPARE(overnight.visibility(clip(), monday.addSecs(15 * 3600)), Visibility::Show);
        QCOMPARE(overnight.visibility(clip(), monday.addSecs(-6 * 3600)), Visibility::Show);
        QCOMPARE(VideoFilters({rule({{"endTime", "25:00:00"}})}).visibility(clip(), monday), Visibility::Show);
        QCOMPARE(VideoFilters({rule({{"startTime", "invalid"}})}).visibility(clip(), monday), Visibility::Show);
        QCOMPARE(VideoFilters({rule({{"daysOfWeek", QJsonArray{0}}})}).visibility(clip(), monday), Visibility::Show);
    }
};

QTEST_MAIN(VideoFiltersTest)
#include "VideoFiltersTest.moc"
