#include "Navigation.h"

#include "core/app.h"

#include <QAbstractItemView>
#include <QCompleter>
#include <QInputMethodEvent>
#include <QJsonArray>
#include <QKeyEvent>
#include <QLineEdit>
#include <QMouseEvent>
#include <QPersistentModelIndex>
#include <QPointer>
#include <QStringListModel>
#include <QTimer>

#include <chrono>
#include <functional>
#include <utility>

namespace videre {
namespace {

bool isSearchTerm(const QString &text) {
    if (text.isEmpty() || text.contains('/') || text.contains('\\') || text.contains('@'))
        return false;
    if (!QUrl(text).scheme().isEmpty())
        return false;
    return text.contains(' ') || !text.contains('.');
}

class Suggestions final : public QObject {
public:
    Suggestions(App &app, QLineEdit *field, Header *header, std::function<void()> submit)
        : QObject(field), app(&app), field(field), header(header), debounce(this), completer(&choices),
          submit(std::move(submit)) {
        refreshSettings();
        debounce.setObjectName(QStringLiteral("suggestionDelay"));
        debounce.setSingleShot(true);
        debounce.setInterval(std::chrono::milliseconds(500));
        completer.setWidget(field);
        completer.setCompletionMode(QCompleter::UnfilteredPopupCompletion);
        field->installEventFilter(this);
        connect(&debounce, &QTimer::timeout, this, &Suggestions::request);
        connect(field, &QLineEdit::textEdited, this, [this](const QString &text) {
            reset();
            draft = text.trimmed();
            if (allowed() && isSearchTerm(draft))
                debounce.start();
        });
        connect(field, &QLineEdit::textChanged, this, [this](const QString &text) {
            if (text.trimmed() != draft)
                reset();
        });
        connect(header, &Header::musicChanged, this, &Suggestions::reset);
        connect(&app.store(), &Store::profileAboutToChange, this, &Suggestions::reset);
        connect(&app.store(), &Store::profileChanged, this, &Suggestions::refreshSettings);
        connect(&app.store(), &Store::instancesChanged, this, &Suggestions::reset);
        connect(&app.store(), &Store::settingChanged, this, [this](const QString &key) {
            if (key == "searchSuggestions" || changesSearchScope(key))
                refreshSettings();
        });
        connect(&app, &App::queryFinished, this, &Suggestions::receive);
        connect(&completer, qOverload<const QString &>(&QCompleter::activated), this, &Suggestions::choose);
    }

protected:
    bool eventFilter(QObject *target, QEvent *event) override {
        if (target != field) {
            if (event->type() == QEvent::MouseButtonPress || event->type() == QEvent::MouseButtonRelease) {
                auto *popup = completer.popup();
                if (target != popup->viewport())
                    return false;
                const auto *mouse = static_cast<QMouseEvent *>(event);
                if (mouse->button() != Qt::LeftButton)
                    return false;
                const auto index = popup->indexAt(mouse->position().toPoint());
                if (event->type() == QEvent::MouseButtonPress) {
                    pressed = index;
                    if (index.isValid())
                        popup->setCurrentIndex(index);
                } else if (std::exchange(pressed, QPersistentModelIndex()) == index && index.isValid()) {
                    choose(index.data().toString());
                }
                return true;
            }
            if (event->type() != QEvent::KeyPress)
                return false;
            const auto key = static_cast<QKeyEvent *>(event)->key();
            const auto index = completer.popup()->currentIndex();
            if ((key == Qt::Key_Return || key == Qt::Key_Enter) && index.isValid()) {
                choose(index.data().toString());
                return true;
            }
            return false;
        }
        if (event->type() == QEvent::InputMethod) {
            composing = !static_cast<QInputMethodEvent *>(event)->preeditString().isEmpty();
            if (composing)
                reset();
        } else if (event->type() == QEvent::Hide ||
                   (event->type() == QEvent::FocusOut &&
                    static_cast<QFocusEvent *>(event)->reason() != Qt::PopupFocusReason)) {
            composing = false;
            reset();
        }
        return false;
    }

private:
    void choose(const QString &text) {
        if (!currentDraft() || text.isEmpty() || !choices.stringList().contains(text))
            return;
        field->setText(text);
        submit();
    }

    void refreshSettings() {
        reset();
        enabled = app->store().setting("searchSuggestions", false).toBool()
            && !app->store().setting("incognito", false).toBool();
    }

    bool currentDraft() const {
        return app && enabled && !composing && field->isVisible() && field->text().trimmed() == draft;
    }

    bool allowed() const {
        return currentDraft() && field->hasFocus();
    }

    void reset() {
        debounce.stop();
        draft.clear();
        if (pending && app)
            app->cancel(std::exchange(pending, 0));
        if (choices.rowCount()) {
            completer.popup()->hide();
            choices.setStringList({});
        }
    }

    void request() {
        if (!allowed() || draft.isEmpty())
            return;
        Query query;
        query.type = QueryType::Suggestions;
        query.text = draft;
        if (header->isMusic())
            query.options["music"] = true;
        pending = app->query(query);
    }

    void receive(quint64 id, const Result &result) {
        if (!pending || pending != id)
            return;
        pending = 0;
        if (!result.error.isEmpty() || !allowed())
            return;
        QStringList suggestions;
        for (const auto &value : result.extra.value("suggestions").toArray()) {
            const auto text = value.toString().trimmed();
            if (!text.isEmpty() && !suggestions.contains(text))
                suggestions.append(text);
            if (suggestions.size() == completer.maxVisibleItems())
                break;
        }
        if (!suggestions.isEmpty()) {
            choices.setStringList(suggestions);
            completer.complete();
            auto *popup = completer.popup();
            popup->setCurrentIndex({});
            popup->installEventFilter(this);
            popup->viewport()->installEventFilter(this);
        }
    }

    QPointer<App> app;
    QLineEdit *field;
    Header *header;
    QTimer debounce;
    QStringListModel choices;
    QCompleter completer;
    std::function<void()> submit;
    QPersistentModelIndex pressed;
    QString draft;
    quint64 pending = 0;
    bool enabled = false;
    bool composing = false;
};

}

void Header::enableSuggestions(App &app) {
    new Suggestions(app, query, this, [this] { submit(); });
}

}
