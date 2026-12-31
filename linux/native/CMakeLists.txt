cmake_minimum_required(VERSION 3.22)
set(manifest "${CMAKE_CURRENT_SOURCE_DIR}/../../pubspec.yaml")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${manifest}")
file(STRINGS "${manifest}" version_line REGEX "^version:" LIMIT_COUNT 1)
if(NOT version_line MATCHES "^version:[ \t]+([0-9]+[.][0-9]+[.][0-9]+)([+][0-9]+)?[ \t]*$")
  message(FATAL_ERROR "Expected a Videre release version in pubspec.yaml")
endif()
project(Videre VERSION "${CMAKE_MATCH_1}" LANGUAGES CXX)

include(CTest)
include(GNUInstallDirs)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_AUTOMOC ON)
option(VIDERE_BUILD_APP "Build the full desktop application" ON)
if(VIDERE_BUILD_APP OR NOT DEFINED VIDERE_MODULES)
  set(VIDERE_MODULES network playback library platform extras/transfer extras/cast
      extras/support extras/sync extras/lyrics extras/stats extras/watch extras/mixes
      extras/community extras/charts desktop)
endif()

find_package(Qt6 6.4 REQUIRED COMPONENTS Core Gui Widgets Sql Network DBus Concurrent Xml)
find_package(PkgConfig REQUIRED)
if(BUILD_TESTING)
  find_package(Qt6 6.4 REQUIRED COMPONENTS Test)
endif()
add_compile_options(-Wall -Wextra -Wpedantic)
add_subdirectory(recommendations)
add_library(videre_core STATIC
  core/models.h core/models.cpp core/app.h core/app.cpp core/store.h core/store.cpp
  core/discovery.h core/home.h core/home.cpp
  core/portable.h core/portable.cpp core/music_rule.h core/music_rule.cpp
  core/cover.h core/durable.h core/sources.h core/watch.h core/community.h core/community_rules.h)
target_include_directories(videre_core PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")
target_link_libraries(videre_core PUBLIC Qt6::Core Qt6::Gui Qt6::Widgets
  Qt6::Sql Qt6::Network Qt6::DBus Qt6::Concurrent Qt6::Xml videre_ranking)
target_compile_definitions(videre_core PUBLIC VIDERE_VERSION="${PROJECT_VERSION}")
foreach(module IN LISTS VIDERE_MODULES)
  add_subdirectory("${module}")
endforeach()
if(VIDERE_BUILD_APP)
  add_executable(videre main.cpp)
  target_link_libraries(videre PRIVATE videre_desktop videre_playback videre_network
    videre_library videre_platform videre_transfer videre_cast videre_support videre_sync videre_lyrics
    videre_stats videre_watch videre_mixes videre_community videre_charts videre_recommendation_controls videre_core)
  qt_add_resources(videre "assets" PREFIX "/" BASE "../.." FILES
    ../../assets/icon.png ../../assets/icon-with-background.png ../../LICENSE
    ../../assets/licenses/upstream-ui.txt ../../assets/licenses/GPL-3.0.txt)
  install(TARGETS videre RUNTIME DESTINATION "${CMAKE_INSTALL_BINDIR}")
  install(FILES ../../LICENSE ../../assets/licenses/upstream-ui.txt ../../assets/licenses/GPL-3.0.txt
    DESTINATION "${CMAKE_INSTALL_DATADIR}/licenses/videre")
  install(FILES com.github.dvbeckwitt.videre.desktop
    DESTINATION "${CMAKE_INSTALL_DATADIR}/applications")
  install(FILES ../../assets/icon-with-background.png
    DESTINATION "${CMAKE_INSTALL_DATADIR}/icons/hicolor/512x512/apps"
    RENAME com.github.dvbeckwitt.videre.png)
endif()
if(BUILD_TESTING AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/CMakeLists.txt")
  add_subdirectory(tests)
endif()
