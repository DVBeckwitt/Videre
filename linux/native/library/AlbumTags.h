#pragma once

#include "LibraryDialogs.h"

namespace videre::library {

struct AlbumChange {
    Track original;
    TrackEdit edit;
};

using AlbumChanges = QList<AlbumChange>;

std::optional<AlbumChanges> editAlbumDialog(QWidget *parent, const Tracks &tracks);

}
