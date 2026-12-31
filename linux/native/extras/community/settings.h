#pragma once

class QDialog;

namespace videre {
class App;

namespace community {
class Community;

QDialog *openSettings(App &app, Community &service);

}
}
