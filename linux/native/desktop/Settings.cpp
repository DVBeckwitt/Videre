#include "Settings.h"
#include "Browser.h"
#include "FilterSettings.h"
#include "Navigation.h"
#include "core/app.h"
#include "core/community.h"
#include "core/seek_step.h"
#include "platform/notification_target.h"
#include "recommendations/profile_signals.h"
#include "translation.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFile>
#include <QFormLayout>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QLocale>
#include <QPushButton>
#include <QScrollArea>
#include <QScrollBar>
#include <QShortcut>
#include <QSignalBlocker>
#include <QSpinBox>
#include <QSystemTrayIcon>
#include <QTabWidget>
#include <QTextBrowser>
#include <QVBoxLayout>

#include <algorithm>

namespace videre {
namespace {

void about(QWidget *parent) {
    auto *dialog = new QDialog(parent);
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    dialog->setWindowTitle(Settings::tr("About Videre"));
    auto *layout = new QVBoxLayout(dialog);
    auto *heading = new QLabel(Settings::tr("Videre for Linux · %1").arg(QStringLiteral(VIDERE_VERSION)));
    heading->setObjectName("title");
    layout->addWidget(heading);
    auto *tabs = new QTabWidget;
    auto *credits = new QTextBrowser;
    credits->setPlainText(Settings::tr(
        "Videre is an independent fork of Clipious, licensed under GNU AGPL version 3 or later.\n"
        "https://github.com/DVBeckwitt/Videre\n\n"
        "Recommendations adapt work from Flow Android Client.\n"
        "Copyright © 2025–2026 Flow | A-EDev · GNU GPL version 3\n"
        "https://github.com/Flow-Tube/Flow"));
    tabs->addTab(credits, Settings::tr("About"));
    auto addText = [tabs](const QString &name, const QString &path) {
        QFile file(path);
        if (!file.open(QIODevice::ReadOnly)) {
            qWarning("Missing bundled license %s", qPrintable(path));
            return;
        }
        auto *text = new QTextBrowser;
        text->setPlainText(QString::fromUtf8(file.readAll()));
        tabs->addTab(text, name);
    };
    addText(Settings::tr("Credits"), ":/assets/licenses/upstream-ui.txt");
    addText("AGPL v3", ":/LICENSE");
    addText("GPL v3", ":/assets/licenses/GPL-3.0.txt");
    layout->addWidget(tabs, 1);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close);
    QObject::connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    layout->addWidget(buttons);
    dialog->resize(QSize(680, 520).boundedTo(parent->size()));
    dialog->open();
}

QFormLayout *section(QVBoxLayout *layout, const QString &heading) {
    auto *panel = new QFrame;
    panel->setObjectName("settingsCard");
    panel->setStyleSheet("QFrame#settingsCard { background: palette(alternate-base); border-radius: 18px; }");
    auto *form = new QFormLayout(panel);
    form->setContentsMargins(20, 18, 20, 20);
    form->setFieldGrowthPolicy(QFormLayout::AllNonFixedFieldsGrow);
    form->setRowWrapPolicy(QFormLayout::WrapLongRows);
    form->setLabelAlignment(Qt::AlignLeading | Qt::AlignVCenter);
    form->setVerticalSpacing(12);
    form->setHorizontalSpacing(22);
    auto *title = new QLabel(heading);
    title->setWordWrap(true);
    auto font = title->font();
    font.setWeight(QFont::DemiBold);
    font.setPointSizeF(title->fontInfo().pointSizeF() + 2);
    title->setFont(font);
    form->addRow(title);
    layout->addWidget(panel);
    return form;
}

QPushButton *button(QFormLayout *form, const QString &description, const QString &label) {
    auto *button = new QPushButton(label);
    button->setCursor(Qt::PointingHandCursor);
    button->setAccessibleDescription(description);
    button->setToolTip(description);
    form->addRow(button);
    return button;
}

QCheckBox *toggle(QFormLayout *form, Store &store, const QString &key, const QString &label, bool fallback) {
    auto *control = new QCheckBox(label);
    control->setObjectName(key);
    control->setChecked(store.setting(key, fallback).toBool());
    form->addRow(control);
    QObject::connect(&store, &Store::settingChanged, control, [control, &store, key, fallback](const QString &name) {
        if (name == key)
            control->setChecked(store.setting(key, fallback).toBool());
    });
    QObject::connect(control, &QCheckBox::clicked, control,
                     [&store, key](bool enabled) { store.setSetting(key, enabled); });
    return control;
}

void discoverySearches(QVBoxLayout *layout, Store &store) {
    auto *form = section(layout, Settings::tr("Extra searches on Home and Music"));
    auto *disclosure = new QLabel(Settings::tr(
        "These searches send topics, channel or video IDs, or artist names to the current instance. "
        "They pause in incognito mode or when history or personalization is off."));
    disclosure->setWordWrap(true);
    disclosure->setObjectName("muted");
    form->addRow(disclosure);
    auto *topics = toggle(form, store, "discoveryTopics",
                          Settings::tr("Find videos using my interests and activity"), false);
    auto *subscriptions = toggle(form, store, "discoverySubscriptions",
                                 Settings::tr("Find new videos from my public subscriptions"), false);
    auto *related = toggle(form, store, "discoveryRelated",
                           Settings::tr("Find related videos from my public watch history"), false);
    auto *music = toggle(form, store, "discoveryMusic",
                         Settings::tr("Find songs using my chosen artists and interests"), false);
    const auto update = [topics, subscriptions, related, music, &store] {
        const bool watch = profile_signals::enabled(store, false);
        for (auto *control : {topics, subscriptions, related})
            control->setEnabled(watch);
        music->setEnabled(profile_signals::enabled(store, true));
    };
    QObject::connect(&store, &Store::settingChanged, form, [update](const QString &key) {
        if (key == "incognito" || key == "rememberHistory" || key == "recommendations"
            || key == preferences::enabledKey(false) || key == preferences::enabledKey(true))
            update();
    });
    update();
}

QComboBox *choice(QFormLayout *form, Store &store, const QString &key, const QString &label,
            const QList<QPair<QString, QString>> &choices, const QString &fallback) {
    auto *control = new QComboBox;
    control->setObjectName(key);
    for (const auto &[value, title] : choices)
        control->addItem(title, value);
    const auto selected = control->findData(store.setting(key, fallback).toString());
    control->setCurrentIndex(selected < 0 ? control->findData(fallback) : selected);
    form->addRow(label, control);
    QObject::connect(&store, &Store::settingChanged, control, [control, &store, key, fallback](const QString &name) {
        if (name != key)
            return;
        const QSignalBlocker blocker(control);
        const int index = control->findData(store.setting(key, fallback).toString());
        control->setCurrentIndex(index < 0 ? control->findData(fallback) : index);
    });
    QObject::connect(control, &QComboBox::currentIndexChanged, control,
                     [control, &store, key] { store.setSetting(key, control->currentData()); });
    return control;
}

void positiveInteger(QFormLayout *form, Store &store, const QString &key, const QString &label,
                     int maximum, int fallback) {
    auto *control = new QSpinBox;
    control->setObjectName(key);
    control->setRange(1, maximum);
    control->setKeyboardTracking(false);
    control->setValue(store.setting(key, fallback).toInt());
    form->addRow(label, control);
    QObject::connect(&store, &Store::settingChanged, control, [control, &store, key, fallback](const QString &name) {
        if (name != key)
            return;
        const QSignalBlocker blocker(control);
        control->setValue(store.setting(key, fallback).toInt());
    });
    QObject::connect(control, &QSpinBox::valueChanged, control,
                     [&store, key, profile = store.profileId()](int value) {
        if (profile == store.profileId())
            store.setSetting(key, value);
    });
}

void videoSkipControls(QFormLayout *form, Store &store) {
    auto *step = new QComboBox;
    step->setObjectName("skipStep");
    for (int seconds : videoSkipSteps)
        step->addItem(QLocale().toString(seconds) + " " + Settings::tr("secs"), seconds);
    form->addRow(Settings::tr("Skip forward/backward step"), step);
    const auto refresh = [step, &store] {
        const QSignalBlocker blocker(step);
        step->setCurrentIndex(step->findData(videoSkipStepSeconds(store)));
    };
    refresh();
    QObject::connect(&store, &Store::settingChanged, step, [refresh](const QString &key) {
        if (key == "skipStep")
            refresh();
    });
    QObject::connect(step, &QComboBox::currentIndexChanged, step, [step, &store] {
        store.setSetting("skipStep", step->currentData());
    });
    toggle(form, store, "skipExponentially", Settings::tr("Exponential skip forward/backward"), true);
}

void languageChoice(QFormLayout *form, App &app) {
    auto *control = new QComboBox;
    control->setObjectName("uiLanguage");
    control->addItem(Settings::tr("Follow system"), "system");
    const auto languages = availableLanguages();
    for (const auto &[code, name] : languages)
        control->addItem(name, code);
    control->setCurrentIndex(qMax(0, control->findData(uiLanguage(app.store()))));
    auto *label = new QLabel(Settings::tr("App language"));
    label->setWordWrap(true);
    label->setBuddy(control);
    form->addRow(label, control);
    auto *hint = new QLabel(Settings::tr(
        "Restart Videre to apply the app language. Untranslated text appears in English."));
    hint->setBuddy(control);
    hint->setWordWrap(true);
    hint->setObjectName("muted");
    form->addRow(hint);
    QObject::connect(control, &QComboBox::currentIndexChanged, control,
                     [control, &app, previous = control->currentIndex()](int index) mutable {
        if (setUiLanguage(app.store(), control->currentData().toString())) {
            previous = index;
            return;
        }
        const QSignalBlocker blocker(control);
        control->setCurrentIndex(previous);
        app.notice(Settings::tr("Could not save the app language."));
    });
}

void interests(QFormLayout *form, Store &store, const QString &key, const QString &label) {
    auto *editor = new QLineEdit;
    editor->setObjectName(key);
    editor->setPlaceholderText(Settings::tr("Separate topics with commas"));
    editor->setText(store.setting(key).toStringList().join(", "));
    form->addRow(label, editor);
    QObject::connect(&store, &Store::settingChanged, editor, [editor, &store, key](const QString &name) {
        if (name == key)
            editor->setText(store.setting(key).toStringList().join(", "));
    });
    const auto profile = store.profileId();
    QObject::connect(editor, &QLineEdit::editingFinished, editor, [editor, &store, key, profile] {
        if (profile != store.profileId() || !editor->isModified())
            return;
        QStringList topics;
        for (const auto &text : editor->text().split(',')) {
            const auto topic = text.trimmed();
            if (!topic.isEmpty() && !topics.contains(topic, Qt::CaseInsensitive))
                topics << topic;
        }
        store.setSetting(key, topics);
        editor->setText(topics.join(", "));
    });
}

using Choices = QList<QPair<QString, QString>>;

QStringList identifiers(const Choices &choices) {
    QStringList ids;
    for (const auto &choice : choices)
        ids << choice.first;
    return ids;
}

void editOrder(Store &store, QWidget *parent, const QString &key, const QString &title,
               const Choices &choices, const QStringList &defaults) {
    const bool sidebar = key == "sidebarOrder";
    const auto startup = store.setting("startupPage", "home").toString();
    const auto hidden = store.setting("hiddenSidebarItems").toStringList();
    auto *dialog = new QDialog(parent);
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    dialog->setWindowTitle(title);
    dialog->resize(QSize(440, 480).boundedTo(parent->size()));
    auto *layout = new QVBoxLayout(dialog);
    auto *help = new QLabel(sidebar
        ? Settings::tr("Choose visible links and their order. The startup page stays visible.")
        : Settings::tr("Choose what to show and arrange the checked items in display order."));
    help->setWordWrap(true);
    layout->addWidget(help);
    auto *list = new QListWidget;
    list->setObjectName("layoutChoices");
    list->setAccessibleName(title);
    list->setDragDropMode(QAbstractItemView::InternalMove);
    layout->addWidget(list);
    const auto populate = [list, choices, sidebar, startup](const QStringList &order, const QStringList &hidden) {
        list->clear();
        QMap<QString, QString> labels;
        for (const auto &[id, text] : choices)
            labels.insert(id, text);
        const auto append = [&](const QString &id, bool checked) {
            if (!labels.contains(id))
                return;
            auto *item = new QListWidgetItem(labels.take(id), list);
            item->setData(Qt::UserRole, id);
            item->setFlags(item->flags() & ~Qt::ItemIsDropEnabled);
            if (sidebar && id == startup) {
                item->setFlags(item->flags() & ~Qt::ItemIsUserCheckable);
                checked = true;
            }
            item->setCheckState(checked ? Qt::Checked : Qt::Unchecked);
        };
        for (const auto &id : order)
            append(id, !sidebar || !hidden.contains(id));
        for (const auto &choice : choices)
            append(choice.first, sidebar && !hidden.contains(choice.first));
        list->setCurrentRow(0);
    };
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Save | QDialogButtonBox::Cancel |
                                         QDialogButtonBox::RestoreDefaults);
    auto *moves = new QHBoxLayout;
    for (const int offset : {-1, 1}) {
        auto *move = new QPushButton(offset < 0 ? Settings::tr("Move up") : Settings::tr("Move down"));
        move->setObjectName(offset < 0 ? "moveUp" : "moveDown");
        move->setAutoDefault(false);
        moves->addWidget(move);
        const auto update = [list, move, offset] {
            const int next = list->currentRow() + offset;
            move->setEnabled(list->currentRow() >= 0 && next >= 0 && next < list->count());
        };
        QObject::connect(list, &QListWidget::currentRowChanged, move, update);
        QObject::connect(list->model(), &QAbstractItemModel::rowsMoved, move, update);
        QObject::connect(move, &QPushButton::clicked, list, [list, offset] {
            const int row = list->currentRow();
            list->insertItem(row + offset, list->takeItem(row));
            list->setCurrentRow(row + offset);
        });
    }
    layout->addLayout(moves);
    layout->addWidget(buttons);
    populate(store.setting(key, defaults).toStringList(), hidden);
    QObject::connect(buttons->button(QDialogButtonBox::RestoreDefaults), &QPushButton::clicked, dialog,
                     [populate, defaults] { populate(defaults, {}); });
    QObject::connect(buttons, &QDialogButtonBox::accepted, dialog, &QDialog::accept);
    QObject::connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    QObject::connect(&store, &Store::profileAboutToChange, dialog, &QDialog::reject);
    QObject::connect(dialog, &QDialog::accepted, dialog, [list, &store, key, sidebar, profile = store.profileId()] {
        if (profile != store.profileId())
            return;
        QStringList order, hidden;
        for (int row = 0; row < list->count(); ++row) {
            const auto *item = list->item(row);
            const auto id = item->data(Qt::UserRole).toString();
            if (sidebar || item->checkState() == Qt::Checked)
                order << id;
            if (sidebar && item->checkState() != Qt::Checked)
                hidden << id;
        }
        store.setSetting(key, order);
        if (sidebar)
            store.setSetting("hiddenSidebarItems", hidden);
    });
    dialog->open();
}

Choices homeChoices() {
    return {{"continueWatching", Settings::tr("Continue watching")}, {"topics", Settings::tr("Topics")},
            {"subscriptions", Settings::tr("Subscriptions")}, {"feed", Settings::tr("Account feed")},
            {"local-feed", Settings::tr("On-device feed")}, {"offline", Settings::tr("Offline videos")}};
}

void navigationSettings(QFormLayout *form, App &app) {
    auto &store = app.store();
    const auto destinations = Sidebar::routeChoices();
    auto *startup = new QComboBox;
    startup->setObjectName("startupPage");
    form->addRow(Settings::tr("Startup page"), startup);
    const auto refresh = [&store, startup, destinations] {
        const QSignalBlocker blocker(startup);
        const auto hidden = store.setting("hiddenSidebarItems").toStringList();
        startup->clear();
        for (const auto &[id, label] : destinations)
            if (!hidden.contains(id))
                startup->addItem(label, id);
        startup->setCurrentIndex(qMax(0, startup->findData(store.setting("startupPage", "home"))));
    };
    refresh();
    QObject::connect(&store, &Store::settingChanged, startup, [refresh, startup, &store](const QString &key) {
        if (key == "hiddenSidebarItems") {
            refresh();
        } else if (key == "startupPage") {
            const QSignalBlocker blocker(startup);
            startup->setCurrentIndex(qMax(0, startup->findData(store.setting(key, "home"))));
        }
    });
    QObject::connect(startup, &QComboBox::currentIndexChanged, startup, [&store, startup] {
        store.setSetting("startupPage", startup->currentData());
    });
    const auto editor = [form](const QString &key, const QString &title, const Choices &choices) {
        auto *edit = button(form, Settings::tr("Customize…"), title);
        edit->setObjectName(key);
        QStringList names;
        for (const auto &choice : choices)
            names << choice.second;
        edit->setAccessibleDescription(edit->toolTip() + " " + names.join(", "));
        return edit;
    };
    auto *sidebar = editor("sidebarOrder", Settings::tr("Sidebar links"), destinations);
    QObject::connect(sidebar, &QPushButton::clicked, sidebar, [sidebar, &store, destinations] {
        editOrder(store, sidebar->window(), "sidebarOrder", Settings::tr("Sidebar links"), destinations, {});
    });
    auto *home = editor("homeSections", Settings::tr("Home sections"), homeChoices());
    QObject::connect(home, &QPushButton::clicked, home, [home, &app] {
        Settings::customizeHome(app, home->window());
    });
    const Choices music{{"onRepeat", Settings::tr("On repeat")}, {"rediscover", Settings::tr("Rediscover")},
                        {"timeOfDay", Settings::tr("For this time of day")}, {"dailyMixes", Settings::tr("Daily mixes")},
                        {"playlists", Settings::tr("Playlist shortcuts")}};
    const auto defaultMusic = identifiers(music);
    auto *sections = editor("musicSections", Settings::tr("Music sections"), music);
    QObject::connect(sections, &QPushButton::clicked, sections, [sections, &store, music, defaultMusic] {
        editOrder(store, sections->window(), "musicSections", Settings::tr("Music sections"), music, defaultMusic);
    });
    auto *playlists = button(form, Settings::tr("Playlist shortcuts"), Settings::tr("Choose playlists…"));
    playlists->setObjectName("musicPlaylistShortcuts");
    const auto updatePlaylists = [playlists, &store, defaultMusic] {
        const bool enabled = store.setting("musicSections", defaultMusic).toStringList().contains("playlists");
        playlists->setEnabled(enabled);
        playlists->setToolTip(enabled ? QString() : Settings::tr("Enable playlist shortcuts in Music sections first."));
    };
    updatePlaylists();
    QObject::connect(&store, &Store::settingChanged, playlists, [updatePlaylists](const QString &key) {
        if (key == "musicSections")
            updatePlaylists();
    });
    QObject::connect(playlists, &QPushButton::clicked, playlists, [playlists, &app, &store] {
        Choices choices;
        const auto names = Browser::playlists(store);
        for (const auto &name : names)
            choices.append({"playlist:" + name, name});
        if (choices.isEmpty())
            app.notice(Settings::tr("Create a local playlist first."));
        else
            editOrder(store, playlists->window(), "musicPlaylistShortcuts", Settings::tr("Playlist shortcuts"),
                      choices, {});
    });
}

void manageAlerts(Store &store, QWidget *parent) {
    auto *dialog = new QDialog(parent);
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    dialog->setWindowTitle(Settings::tr("Video alerts"));
    dialog->resize(QSize(480, 380).boundedTo(parent->size()));
    auto *layout = new QVBoxLayout(dialog);
    auto *help = new QLabel(Settings::tr("Turn on alerts from a channel or playlist. Alerts pause in incognito mode and on other servers."));
    help->setWordWrap(true);
    layout->addWidget(help);
    auto *list = new QListWidget;
    list->setAccessibleName(dialog->windowTitle());
    layout->addWidget(list);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close);
    auto *remove = buttons->addButton(Settings::tr("Remove alert"), QDialogButtonBox::DestructiveRole);
    remove->setObjectName("removeAlert");
    remove->setAutoDefault(false);
    layout->addWidget(buttons);
    const auto refresh = [list, remove, &store] {
        const auto row = list->currentRow();
        list->clear();
        const auto instances = store.instances();
        const bool enabled = !instances.isEmpty() && !store.setting("incognito", false).toBool();
        const auto targets = store.items("notificationTargets");
        for (const auto &target : targets) {
            const auto kind = target.kind == Kind::Channel ? Settings::tr("Channel") : Settings::tr("Playlist");
            auto label = kind + " · " + target.title;
            if (!enabled || !notificationTarget(instances.first(), target))
                label += " · " + Settings::tr("Paused");
            auto *entry = new QListWidgetItem(label, list);
            entry->setData(Qt::UserRole, QVariant::fromValue(target));
        }
        remove->setEnabled(list->count() > 0);
        if (list->count())
            list->setCurrentRow(qBound(0, row, list->count() - 1));
    };
    refresh();
    QObject::connect(remove, &QPushButton::clicked, list, [list, &store, profile = store.profileId()] {
        if (auto *item = list->currentItem(); item && profile == store.profileId())
            store.remove("notificationTargets", item->data(Qt::UserRole).value<MediaItem>());
    });
    QObject::connect(&store, &Store::instancesChanged, list, refresh);
    QObject::connect(&store, &Store::settingChanged, list, [refresh](const QString &key) {
        if (key == "incognito")
            refresh();
    });
    QObject::connect(&store, &Store::collectionChanged, list, [refresh](const QString &name) {
        if (name == "notificationTargets")
            refresh();
    });
    QObject::connect(&store, &Store::profileAboutToChange, dialog, &QDialog::reject);
    QObject::connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    dialog->open();
}

QString searchText(QWidget *widget) {
    if (auto *label = qobject_cast<QLabel *>(widget))
        return label->text();
    if (auto *button = qobject_cast<QAbstractButton *>(widget))
        return button->text() + " " + button->accessibleDescription();
    if (auto *combo = qobject_cast<QComboBox *>(widget)) {
        QStringList choices;
        for (int i = 0; i < combo->count(); ++i)
            choices << combo->itemText(i);
        return choices.join(' ');
    }
    return {};
}

struct SearchRow {
    int first;
    int last;
    QWidget *field;
    QString text;
};

struct SearchCard {
    QFormLayout *form;
    QList<SearchRow> rows;
};

void bindSearch(QLineEdit *search, QComboBox *category, QScrollArea *results, QLabel *empty) {
    QList<SearchCard> cards;
    for (auto *panel : results->widget()->findChildren<QFrame *>("settingsCard")) {
        auto *form = qobject_cast<QFormLayout *>(panel->layout());
        auto widget = [form](int row, QFormLayout::ItemRole role) {
            auto *item = form->itemAt(row, role);
            return item ? item->widget() : nullptr;
        };
        auto heading = searchText(widget(0, QFormLayout::SpanningRole));
        category->addItem(heading);
        SearchCard card{form, {}};
        for (int row = 1; row < form->rowCount(); ++row) {
            auto *label = widget(row, QFormLayout::LabelRole);
            auto *field = widget(row, label ? QFormLayout::FieldRole : QFormLayout::SpanningRole);
            auto *hint = qobject_cast<QLabel *>(field);
            if (hint && !label && !hint->buddy() && card.rows.isEmpty()) {
                heading += " " + hint->text();
            } else if (hint && hint->buddy() && !card.rows.isEmpty()) {
                card.rows.last().last = row;
                card.rows.last().text += " " + hint->text();
            } else {
                card.rows.append({row, row, field, heading + " " + searchText(label) + " " + searchText(field)});
            }
        }
        cards.append(card);
    }
    auto *escape = new QShortcut(Qt::Key_Escape, search, [search] { search->clear(); }, Qt::WidgetShortcut);
    escape->setEnabled(false);
    const auto filter = [cards, empty, results, escape](int section, const QString &text) {
        results->horizontalScrollBar()->setValue(0);
        results->verticalScrollBar()->setValue(0);
        escape->setEnabled(!text.isEmpty());
        const auto terms = text.simplified().split(' ', Qt::SkipEmptyParts);
        auto matches = [&terms](const QString &entry) {
            return std::all_of(terms.cbegin(), terms.cend(), [&entry](const QString &term) {
                return entry.contains(term, Qt::CaseInsensitive);
            });
        };
        bool any = false;
        for (int index = 0; index < cards.size(); ++index) {
            const auto &card = cards.at(index);
            if (section && section != index + 1) {
                card.form->parentWidget()->hide();
                continue;
            }
            bool visible = false;
            for (const auto &row : card.rows) {
                const bool match = matches(row.text);
                for (int i = row.first; i <= row.last; ++i)
                    card.form->setRowVisible(i, match);
                visible |= match;
            }
            card.form->parentWidget()->setVisible(visible);
            any |= visible;
        }
        empty->setVisible(!any);
    };
    QObject::connect(search, &QLineEdit::textChanged, search, [category, filter](const QString &text) {
        const QSignalBlocker blocker(category);
        category->setCurrentIndex(0);
        filter(0, text);
    });
    QObject::connect(category, &QComboBox::currentIndexChanged, search, [search, filter](int index) {
        const QSignalBlocker blocker(search);
        search->clear();
        filter(index, {});
    });
    QObject::connect(search, &QLineEdit::returnPressed, results, [cards, results] {
        for (const auto &card : cards) {
            for (const auto &row : card.rows) {
                auto *field = row.field;
                if (field && field->isVisible() && field->isEnabled() && (field->focusPolicy() & Qt::TabFocus)) {
                    field->setFocus(Qt::TabFocusReason);
                    results->ensureWidgetVisible(field);
                    return;
                }
            }
        }
    });
}

QList<QPair<QString, QString>> countries() {
    QMap<QString, QString> regions;
    for (const auto &locale : QLocale::matchingLocales(QLocale::AnyLanguage, QLocale::AnyScript, QLocale::AnyTerritory)) {
        const auto code = QLocale::territoryToCode(locale.territory());
        if (code.size() == 2)
            regions.insert(QLocale::territoryToString(locale.territory()), code);
    }
    QList<QPair<QString, QString>> choices;
    for (auto it = regions.cbegin(); it != regions.cend(); ++it)
        choices.append({it.value(), it.key()});
    return choices;
}

}

Settings::Settings(App &app, QWidget *parent) : QWidget(parent) {
    auto &store = app.store();
    setObjectName("settingsPage");
    auto *row = new QHBoxLayout(this);
    row->setContentsMargins(0, 0, 0, 0);
    row->setSpacing(0);
    auto *page = new QVBoxLayout;
    row->addStretch();
    row->addLayout(page, 1);
    row->addStretch();
    page->setSpacing(0);
    auto *header = new QWidget;
    header->setMaximumWidth(896);
    constexpr int gutter = 20;
    auto *toolbar = new QHBoxLayout(header);
    toolbar->setContentsMargins(gutter, 16, gutter, 18);
    toolbar->setSpacing(12);
    auto *title = new QLabel(tr("Settings"));
    title->setObjectName("title");
    toolbar->addWidget(title);
    auto *category = new QComboBox;
    category->setObjectName("settingsCategory");
    category->setAccessibleName(tr("Settings category"));
    category->addItem(tr("All sections"));
    category->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
    category->setMinimumContentsLength(10);
    toolbar->addWidget(category, 1);
    search_ = new QLineEdit;
    search_->setObjectName("settingsSearch");
    search_->setAccessibleName(tr("Search settings"));
    search_->setPlaceholderText(tr("Search settings"));
    search_->setClearButtonEnabled(true);
    toolbar->addWidget(search_, 1);
    page->addWidget(header);
    auto *results = new QScrollArea;
    results->setObjectName("settingsResults");
    results->setMaximumWidth(header->maximumWidth());
    results->setFrameShape(QFrame::NoFrame);
    results->setWidgetResizable(true);
    results->setBackgroundRole(QPalette::Window);
    page->addWidget(results, 1);
    auto *content = new QWidget;
    auto *layout = new QVBoxLayout(content);
    layout->setContentsMargins(gutter, 0, gutter, 28);
    layout->setSpacing(18);
    auto *empty = new QLabel(tr("No matching settings"));
    empty->setObjectName("noMatchingSettings");
    empty->setWordWrap(true);
    empty->hide();
    layout->addWidget(empty);
    auto *account = section(layout, tr("Profile & connections"));
    connect(button(account, tr("Current profile"), tr("Manage profiles")), &QPushButton::clicked,
            this, &Settings::profilesRequested);
    auto *instances = button(account, tr("Servers and sign-in"), tr("Manage instances"));
    instances->setAccessibleDescription(tr("Sign in with a browser or token, or manage your NerdVPN API key."));
    connect(instances, &QPushButton::clicked, &app, &App::accountsRequested);
    connect(button(account, tr("Import or export"), tr("Backup and restore")), &QPushButton::clicked,
            &app, &App::transferRequested);
    connect(button(account, tr("TV and devices"), tr("Cast or pair")), &QPushButton::clicked,
            &app, &App::castRequested);

    auto service = [this, &app](QFormLayout *form, const QString &description, const QString &text, const QString &id) {
        auto *action = button(form, description, text);
        action->setObjectName(id);
        connect(action, &QPushButton::clicked, this, [&app, id] { emit app.windowRequested(id); });
        return action;
    };
    service(account, tr("Configure WebDAV"), tr("Playback sync"), "playback-sync");

    auto *appearance = section(layout, tr("Appearance"));
    languageChoice(appearance, app);
    auto *theme = choice(appearance, store, "theme", tr("Theme"),
                         {{"dark", tr("Dark")}, {"light", tr("Light")}, {"system", tr("System")}}, "dark");
    auto *black = toggle(appearance, store, "blackBackground", tr("Black background"), false);
    black->setToolTip(tr("Use a black background in the dark theme."));
    const auto updateBlack = [theme, black] { black->setEnabled(theme->currentData().toString() != "light"); };
    connect(&store, &Store::settingChanged, black, [updateBlack](const QString &name) {
        if (name == "theme")
            updateBlack();
    });
    updateBlack();
    choice(appearance, store, "palette", tr("Colors"),
           {{"purple", tr("Classic purple")}, {"neutral", tr("Neutral")}, {"gruvbox", tr("Gruvbox")}}, "purple");
    toggle(appearance, store, "reduceMotion", tr("Reduce motion"), false);
    auto *thumbnails = toggle(appearance, store, "showThumbnails", tr("Show thumbnails and artwork"), true);
    auto *catalog = choice(appearance, store, "catalogLayout", tr("Catalog layout"),
                           {{"auto", tr("Automatic")}, {"grid", tr("Grid")}, {"list", tr("List")}}, "auto");
    catalog->setEnabled(thumbnails->isChecked());
    connect(thumbnails, &QCheckBox::toggled, catalog, &QComboBox::setEnabled);
    choice(appearance, store, "catalogDensity", tr("Catalog item size"),
           {{"compact", tr("Compact")}, {"standard", tr("Standard")}, {"large", tr("Large")}}, "standard");
    auto *comments = toggle(appearance, store, "showComments", tr("Show comments"), true);
    auto *cover = toggle(appearance, store, "hideCommentsByDefault", tr("Hide comments by default"), false);
    cover->setToolTip(tr("Prevent spoilers by covering comments until you reveal them."));
    cover->setAccessibleDescription(cover->toolTip());
    cover->setEnabled(comments->isChecked());
    connect(comments, &QCheckBox::toggled, cover, &QWidget::setEnabled);
    toggle(appearance, store, "showRelated", tr("Show related videos"), true);
    connect(button(appearance, tr("Keyboard"), tr("Show shortcuts")), &QPushButton::clicked,
            this, &Settings::shortcutsRequested);

    auto *navigation = section(layout, tr("Navigation"));
    navigationSettings(navigation, app);
    if (QSystemTrayIcon::isSystemTrayAvailable()) {
        auto *tray = toggle(navigation, store, "closeToTray", tr("Close to system tray"), false);
        tray->setToolTip(tr("Closing the window keeps Videre running. Choose Quit in the tray to stop downloads and notifications. Videre will not start automatically."));
    }

    auto *privacy = section(layout, tr("History & privacy"));
    auto *incognito = toggle(privacy, store, "incognito", tr("Incognito browsing"), false);
    toggle(privacy, store, "rememberHistory", tr("Remember playback history and progress"), true);
    toggle(privacy, store, "rememberQueue", tr("Restore the playback queue"), true);
    toggle(privacy, store, "rememberSearch", tr("Remember searches"), true);
    positiveInteger(privacy, store, "searchHistoryLimit", tr("Recent searches to keep"), 30, 12);
    auto *suggestions = toggle(privacy, store, "searchSuggestions", tr("Online search suggestions"), false);
    auto *suggestionHint = new QLabel(tr("When enabled, Videre sends search text to the instance as you type. Incognito mode disables suggestions."));
    suggestionHint->setBuddy(suggestions);
    suggestionHint->setWordWrap(true);
    suggestionHint->setObjectName("muted");
    privacy->addRow(suggestionHint);
    auto *voiceHint = new QLabel(tr("Voice search uses a local Speech Note service and a speech recognition model. When available, press Ctrl+Shift+M to dictate a search."));
    voiceHint->setWordWrap(true);
    voiceHint->setObjectName("muted");
    privacy->addRow(voiceHint);
    connect(button(privacy, tr("View or clear"), tr("Recent searches")), &QPushButton::clicked,
            this, [this] { emit collectionRequested("search-history"); });

    service(privacy, tr("Music history"), tr("Listening statistics…"), "music-stats");

    auto *notifications = section(layout, tr("Desktop notifications"));
    toggle(notifications, store, "feedNotifications", tr("New subscription videos"), false);
    auto *alerts = button(notifications, tr("Channels and playlists"), tr("Manage alerts…"));
    alerts->setObjectName("notificationTargets");
    connect(alerts, &QPushButton::clicked, this, [this, &store] { manageAlerts(store, window()); });
    positiveInteger(notifications, store, "feedNotificationHours", tr("Check for new videos every (hours)"), 24, 1);
    toggle(notifications, store, "podcastNotifications", tr("New podcast episodes"), false);
    toggle(notifications, store, "downloadNotifications", tr("Completed downloads"), true);

    auto *playback = section(layout, tr("Playback"));
    auto *lyrics = service(playback, tr("Music"), tr("Compact lyrics…"), "compact-lyrics");
    lyrics->setToolTip(tr("Open a floating lyrics window. Unavailable in incognito mode."));
    lyrics->setAccessibleDescription(lyrics->accessibleDescription() + " · " + lyrics->toolTip());
    lyrics->setDisabled(incognito->isChecked());
    connect(incognito, &QCheckBox::toggled, lyrics, &QPushButton::setDisabled);
    toggle(playback, store, "resumePlayback", tr("Resume where I left off"), true);
    videoSkipControls(playback, store);
    toggle(playback, store, "autoplayVideoOnLoad", tr("Play videos when opened"), true);
    toggle(playback, store, "autoplayNext", tr("Play the next item in the queue"), true);
    toggle(playback, store, "autoplayRecommendations", tr("Autoplay recommendations after the queue"), false);
    auto *sponsorBlock = toggle(playback, store, "sponsorBlock", tr("Use SponsorBlock"), false);
    auto *sponsorHint = new QLabel(tr("When enabled, Videre sends the video ID and selected categories to SponsorBlock. Incognito mode pauses these lookups."));
    sponsorHint->setWordWrap(true);
    sponsorHint->setBuddy(sponsorBlock);
    sponsorHint->setObjectName("muted");
    playback->addRow(sponsorHint);
    service(playback, tr("Segment skipping"), tr("SponsorBlock categories…"), "sponsor-settings");

    service(playback, tr("Buffering and decoding"), tr("Playback performance…"), "playback-performance");
    service(playback, tr("Optional video services"), tr("DeArrow and dislikes…"), "watch-services");

    auto *discovery = section(layout, tr("Recommendations"));
    auto *filters = button(discovery, tr("Manage filters"), tr("Video filters"));
    filters->setObjectName("manageFilters");
    connect(filters, &QPushButton::clicked, this, [this, &store] { showFilterSettings(store, window()); });
    auto *community = button(discovery, tr("Community lists…"), tr("AI content filters"));
    community->setObjectName("communityFilters");
    connect(community, &QPushButton::clicked, &CommunityServices::forApp(app), &CommunityServices::settingsRequested);
    auto *communityHint = new QLabel(tr("Label or hide channels listed by AiSList or Flow’s AI music list."));
    communityHint->setWordWrap(true);
    communityHint->setBuddy(community);
    communityHint->setObjectName("muted");
    discovery->addRow(communityHint);
    toggle(discovery, store, "recommendations", tr("Personalize recommendations from my activity"), true);
    service(discovery, tr("Manage preferences…"), tr("Local recommendations"), "recommendation-settings");
    toggle(discovery, store, "hideShorts", tr("Hide short videos"), false);
    toggle(discovery, store, "hideLive", tr("Hide live streams"), false);
    static const auto regions = countries();
    choice(discovery, store, "country", tr("Region"), regions, "US");
    choice(discovery, store, "musicVariety", tr("Music variety"),
           {{"balanced", tr("Balanced")}, {"familiar", tr("Familiar artists")}, {"newArtists", tr("New artists")}},
           "balanced");
    choice(discovery, store, "musicSurface", tr("Music recommendations"),
           {{"balanced", tr("Balanced")}, {"quickPicks", tr("Quick picks")}, {"radio", tr("Radio")},
            {"discover", tr("Discover")}, {"heavyRotation", tr("Heavy rotation")},
            {"similar", tr("Similar music")}, {"dailyDiscover", tr("Daily discovery")}}, "balanced");
    interests(discovery, store, "interests", tr("Video interests"));
    interests(discovery, store, "musicInterests", tr("Music interests"));

    interests(discovery, store, "blockedTopics", tr("Blocked topics"));
    connect(button(discovery, tr("Manage items"), tr("Hidden items")), &QPushButton::clicked,
            this, [this] { emit collectionRequested("hidden"); });
    connect(button(discovery, tr("Manage channels"), tr("Blocked channels")), &QPushButton::clicked,
            this, [this] { emit collectionRequested("blockedChannels"); });

    discoverySearches(layout, store);

    auto *support = section(layout, tr("Help & support"));
    service(support, tr("Installation"), tr("Install or remove Videre…"), "install-videre");
    auto *updates = service(support, tr("Updates"), tr("Check for updates"), "updates");
    updates->setAccessibleDescription(tr("Manage daily update alerts and download a new version of Videre."));
    service(support, tr("What’s new"), tr("Release notes"), "release-notes");
    service(support, tr("Troubleshooting"), tr("App diagnostics"), "diagnostics");
    service(support, tr("Feedback"), tr("Send feedback"), "feedback");

    auto *version = new QPushButton(tr("About Videre · %1 · Licenses").arg(QStringLiteral(VIDERE_VERSION)));
    version->setFlat(true);
    connect(version, &QPushButton::clicked, this, [this] { about(window()); });
    support->addRow(version);
    layout->addStretch();
    results->setWidget(content);
    bindSearch(search_, category, results, empty);
}

void Settings::customizeHome(App &app, QWidget *parent) {
    editOrder(app.store(), parent, "homeSections", tr("Home sections"), homeChoices(), defaultHomeSections());
}

void Settings::focusSearch() {
    search_->setFocus(Qt::ShortcutFocusReason);
    search_->selectAll();
}

}
