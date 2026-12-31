pkg_check_modules(PLATFORM_AV REQUIRED IMPORTED_TARGET libavformat libavcodec libavutil)

add_library(videre_platform STATIC
  platform.cpp
  background_window.cpp
  launch_request.cpp
  desktop_services.cpp
  feed_notifications.cpp
  mpris.cpp
  download_transfer.cpp
  download_mux.cpp
  download_page.cpp
  download_policy.cpp
  download_segments.cpp
  queue_download.cpp
  playlist_offline.cpp
  download_storage.cpp
  downloads.cpp
  podcast_feed.cpp
  podcast_request.cpp
  podcasts.cpp
  podcast_store.cpp)
target_link_libraries(videre_platform PUBLIC videre_core PRIVATE PkgConfig::PLATFORM_AV)

if(BUILD_TESTING)
  foreach(name IN ITEMS launch_request desktop_services downloads download_storage download_policy
                        download_segments queue_download playlist_offline adaptive_downloads podcast platform)
    add_executable(videre_${name}_test ${name}_test.cpp)
    target_link_libraries(videre_${name}_test PRIVATE videre_platform Qt6::Test)
    add_test(NAME videre_${name} COMMAND videre_${name}_test)
    set_tests_properties(videre_${name} PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
  endforeach()
endif()
