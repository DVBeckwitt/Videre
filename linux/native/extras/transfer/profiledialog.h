#pragma once

class QWidget;

namespace videre {
class Store;

namespace transfer {
enum class ProfileAction { Save, Restore };
void chooseProfiles(Store &store, QWidget *parent, ProfileAction action);
}
}
