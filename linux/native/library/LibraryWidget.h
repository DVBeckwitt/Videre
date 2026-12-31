#pragma once

#include "LibraryIndex.h"

#include <QWidget>

class QComboBox;
class QLabel;
class QLineEdit;
class QListView;
class QMenu;
class QStackedWidget;
class QTableView;
class QToolButton;

namespace videre::library {

class TrackTable;
class Covers;

class LibraryWidget final : public QWidget {
    Q_OBJECT
public:
    explicit LibraryWidget(QWidget *parent = nullptr);

    Q_INVOKABLE void refreshLibrary();
    void resetProfileView();
    void setTracks(const Tracks &tracks);
    void setFolders(const QStringList &folders);
    void setPlaylists(const QList<Playlist> &playlists);
    void setProgress(int scanned);
    void setRepairCount(int count);
    void setHiddenCount(int count);
    void setHideExplicit(bool hide);
    void setTagSeparators(const QString &separators);
    void setScanReport(const ScanReport &report);
    QPair<int, Qt::SortOrder> sorting() const;
    void setSorting(int column, Qt::SortOrder direction);
    void setScanning(bool scanning);
    void setAutomaticScan(bool enabled);
    void setArtworkEnabled(bool enabled);
    void showError(const QString &message);

signals:
    void playRequested(const Tracks &tracks, int index);
    void playNextRequested(const Tracks &tracks);
    void queueRequested(const Tracks &tracks);
    void addFolderRequested(const QString &path);
    void removeFolderRequested(const QString &path);
    void refreshRequested(bool force);
    void cancelRequested();
    void repairRequested();
    void repairSavedRequested(const Track &track);
    void hideRequested(const Tracks &rows);
    void restoreRequested();
    void excludeRequested(const QString &folder);
    void hideExplicitRequested(bool hide);
    void sortingChanged(int column, Qt::SortOrder direction);
    void importRequested();
    void exportRequested(const Tracks &tracks);
    void savePlaylistRequested(const Tracks &tracks);
    void infoRequested(const Track &track);
    void renameRequested(const Track &track);
    void editRequested(const Track &track);
    void editAlbumRequested(const Tracks &tracks);
    void lyricsRequested(const Track &track);
    void automaticScanRequested(bool enabled);
    void setArtworkEnabledRequested(bool enabled);
    void tagSeparatorsChanged(const QString &separators);
    void pairVideoRequested(const Track &track);

protected:
    void resizeEvent(QResizeEvent *event) override;

private:
    void chooseFolder();
    void folderMenu();
    void rebuildScopes();
    void applyScope();
    void rebuildGroups();
    void applySortScope();
    void updateSummary();
    void updateLayout();
    void showActions(int row, const QPoint &point);
    void copyFiles();
    void play(int row, bool shuffle = false);
    Tracks selectedOrAll() const;

    TrackTable *model;
    Covers *covers;
    QTableView *table;
    QListView *grid;
    QStackedWidget *pages;
    QWidget *empty;
    QWidget *controls;
    QLineEdit *search;
    QComboBox *scope;
    QComboBox *sort;
    QComboBox *browse;
    QComboBox *group;
    QToolButton *reverseSort;
    QToolButton *reportButton;
    QLabel *summary;
    QLabel *emptyTitle;
    QLabel *emptyDescription;
    QLabel *notice;
    QToolButton *foldersButton;
    QToolButton *refresh;
    QToolButton *playButton;
    QToolButton *shuffleButton;
    QToolButton *queueButton;
    QToolButton *switchView;
    QMenu *foldersMenu;
    QMenu *removeFoldersMenu;
    QAction *watch;
    QAction *artwork;
    QAction *hideExplicit;
    ScanReport report;
    enum class SortScope { Library, Album, Playlist };
    SortScope sortScope = SortScope::Library;
    int hidden = 0;
    int sortColumn = 0;
    Qt::SortOrder sortDirection = Qt::AscendingOrder;
    bool changingSort = false;
    quint64 copyEpoch = 0;
    QStringList folders;
    QList<Playlist> playlists;
    int scanned = 0;
    int repairs = 0;
    bool scanning = false;
};

}
