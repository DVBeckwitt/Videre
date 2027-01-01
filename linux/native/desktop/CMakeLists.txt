add_library(videre_desktop STATIC
    MainWindow.cpp translation.cpp translation.h
    Browser.cpp Browser.h
    AccountHistory.cpp AccountHistory.h
    AccountPlaylists.cpp AccountPlaylists.h
    Settings.cpp Settings.h
    FilterSettings.cpp FilterSettings.h
    VideoFilters.cpp VideoFilters.h
    VoiceInput.cpp VoiceInput.h
    DiscoveryBar.cpp DiscoveryBar.h
    Catalog.cpp Catalog.h
    CollectionPages.cpp CollectionPages.h
    PlaylistResume.cpp PlaylistResume.h
    Details.cpp Details.h
    Subscriptions.cpp Subscriptions.h
    Navigation.cpp Navigation.h Suggestions.cpp
    Theme.cpp Theme.h
)
target_link_libraries(videre_desktop PUBLIC videre_core Qt6::Widgets)

add_executable(videre_translation_generator translation_generator.cpp translation_keys.h translation_format.h)
set_target_properties(videre_translation_generator PROPERTIES AUTOMOC OFF)
target_link_libraries(videre_translation_generator PRIVATE Qt6::Core)

get_filename_component(arb_dir "${CMAKE_CURRENT_SOURCE_DIR}/../../../lib/l10n" ABSOLUTE)
set(catalog_dir "${CMAKE_CURRENT_BINARY_DIR}/translations")
file(GLOB arb_files CONFIGURE_DEPENDS "${arb_dir}/app_*.arb")
set(catalogs "${catalog_dir}/languages.json")
foreach(arb IN LISTS arb_files)
    get_filename_component(code "${arb}" NAME_WE)
    string(REGEX REPLACE "^app_" "" code "${code}")
    list(APPEND catalogs "${catalog_dir}/${code}.json")
endforeach()
file(GLOB native_text_sources CONFIGURE_DEPENDS
    "${PROJECT_SOURCE_DIR}/*.cpp" "${PROJECT_SOURCE_DIR}/*/*.cpp"
    "${PROJECT_SOURCE_DIR}/extras/*/*.cpp" "${PROJECT_SOURCE_DIR}/*/*.h"
    "${PROJECT_SOURCE_DIR}/extras/*/*.h")
list(FILTER native_text_sources EXCLUDE REGEX "(Test|_test|/test_[^/]+|/translation_generator)\\.cpp$")
add_custom_command(OUTPUT ${catalogs}
    COMMAND videre_translation_generator "${arb_dir}" "${catalog_dir}"
        "${CMAKE_CURRENT_SOURCE_DIR}/ui_labels.json" ${native_text_sources}
    DEPENDS videre_translation_generator ${arb_files} ui_labels.json ${native_text_sources}
    VERBATIM)
qt_add_resources(videre_desktop videre_icons
    PREFIX "/videre/icons" FILES chevron-dark.xpm chevron-light.xpm)
qt_add_resources(videre_desktop videre_languages
    PREFIX "/videre/languages" BASE "${catalog_dir}" FILES ${catalogs})

if(BUILD_TESTING)
    foreach(suite IN ITEMS Navigation Catalog Details MainWindow VideoFilters VoiceInput DiscoveryBar Translation AccountHistory AccountPlaylists Collections Settings Subscriptions PlaylistResume Theme Popup)
        set(target "videre_desktop_${suite}Test")
        add_executable(${target} ${suite}Test.cpp)
        target_link_libraries(${target} PRIVATE videre_desktop Qt6::Test)
        add_test(NAME ${target} COMMAND ${target} -platform offscreen)
    endforeach()
endif()
