#pragma once

#include <QString>

namespace videre::installation {

struct Status {
    QString executable;
    QString launcher;
    QString error;
    bool installed = false;
    bool incomplete = false;
};

Status inspect();
QString apply(bool remove);

}
