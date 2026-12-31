#pragma once

#include "FileRevision.h"

#include <QObject>
#include <memory>

namespace videre::library {

struct ScanReport {
    int inspected = 0;
    int reused = 0;
    int skipped = 0;
    int invalid = 0;
    qint64 elapsedMs = 0;
    QStringList unavailableFolders;
    QStringList failures;
};

struct MoveCandidate {
    QString previousPath;
    QString currentPath;
};

class LibraryIndex final : public QObject {
    Q_OBJECT
public:
    explicit LibraryIndex(const QString &dataDirectory, QObject *parent = nullptr);
    ~LibraryIndex() override;

    const Tracks &tracks() const;
    QStringList folders() const;
    QStringList collectionFiles() const;
    bool scanning() const;
    bool automaticScan() const;
    ScanReport report() const;
    QList<MoveCandidate> moves() const;

    void setPrivateDirectory(const QString &directory);
    bool isPrivatePath(const QString &path) const;
    void addFolder(const QString &path);
    void removeFolder(const QString &path);
    void setAutomaticScan(bool enabled);
    void refresh(bool force = false);
    void cancel();

signals:
    void changed();
    void foldersChanged();
    void scanningChanged(bool active);
    void progress(int scanned);
    void error(const QString &message);

private:
    class State;
    std::unique_ptr<State> state;
};

}
