#pragma once

#include <QObject>

class QAbstractButton;
class QLineEdit;

namespace videre {

class App;
class Header;

class SpeechService : public QObject {
    Q_OBJECT
public:
    using QObject::QObject;
    virtual void probe() = 0;
    virtual void start() = 0;
    virtual void cancel() = 0;

signals:
    void available(bool ready);
    void decoded(const QString &text);
    void failed();
};

void installVoiceInput(App &app, QLineEdit *field, QAbstractButton *mic, Header *header,
                       SpeechService *service = nullptr);

}
