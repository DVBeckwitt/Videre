#pragma once

#include "Collections.h"

#include <QDialog>

namespace videre::library {

class PlaylistReview final : public QDialog {
  public:
    PlaylistReview(QWidget *parent, const QList<PlaylistEntry> &entries, const Tracks &library);
    QStringList selectedPaths() const;

  private:
    class Model;
    Model *model;
};

}
