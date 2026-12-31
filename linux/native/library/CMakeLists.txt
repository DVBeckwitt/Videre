find_package(SQLite3 REQUIRED)
if(NOT TARGET SQLite3::SQLite3)
    add_library(SQLite3::SQLite3 ALIAS SQLite::SQLite3)
endif()
pkg_check_modules(LIBRARY_AV REQUIRED IMPORTED_TARGET libavformat libavcodec libavutil)

add_library(videre_library STATIC
    LibraryMedia.cpp LibraryMedia.h
    LocalCatalog.cpp LocalCatalog.h
    LibraryDialogs.cpp LibraryDialogs.h
    AlbumTags.cpp AlbumTags.h
    RecoveryDialog.cpp RecoveryDialog.h recovery.h
    LyricsDialog.cpp LyricsDialog.h
    CompactLyrics.cpp CompactLyrics.h
    Library.cpp
    LibraryIndex.cpp LibraryIndex.h FileRevision.h
    LibraryWidget.cpp LibraryWidget.h
    MusicMetadata.cpp MusicMetadata.h MusicEdits.cpp Track.h
    Collections.cpp Collections.h
    PlaylistReview.cpp PlaylistReview.h
    LocalDocuments.cpp LocalDocuments.h
    LocalLyrics.cpp LocalLyrics.h
    VideoPairings.cpp VideoPairings.h
    VideoFile.cpp VideoFile.h
    VideoDialog.cpp VideoDialog.h
)
target_link_libraries(videre_library PUBLIC videre_core PRIVATE SQLite3::SQLite3 PkgConfig::LIBRARY_AV)

if(BUILD_TESTING)
    foreach(test IN ITEMS Index Metadata Widget Collections Lyrics Library VideoPairings VideoFile
                          VideoDialog AlbumBatch AlbumTags Recovery RecoveryDialog)
        add_executable(videre_library_${test}_test ${test}Test.cpp)
        target_link_libraries(videre_library_${test}_test PRIVATE videre_library Qt6::Test)
        add_test(NAME library_${test} COMMAND videre_library_${test}_test)
        set_tests_properties(library_${test} PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
    endforeach()
endif()
