find_package(Qt6 6.4 REQUIRED COMPONENTS OpenGL)
pkg_check_modules(VIDERE_MPV REQUIRED IMPORTED_TARGET mpv)
pkg_check_modules(VIDERE_WAVEFORM REQUIRED IMPORTED_TARGET libavformat libavcodec libavutil)

add_library(videre_playback STATIC
  captions.h crossfade.h
  engine.cpp engine.h
  paired_video.cpp paired_video.h
  local_revision.h output_recovery.h performance.cpp performance.h prefetch.cpp prefetch.h
  playback.cpp
  queue.cpp queue.h
  render_backend.h
  segments.h sponsor_dialog.h sponsor_notice.h
  sleep_timer.cpp sleep_timer.h sleep_dialog.h
  sound_panel.cpp sound_panel.h
  transport.cpp transport.h
  transport_button.cpp transport_button.h
  upcoming_track.h
  video_surface.cpp video_surface.h
  waveform_slider.cpp waveform_slider.h)
target_link_libraries(videre_playback PUBLIC videre_core PRIVATE
  Qt6::OpenGL PkgConfig::VIDERE_MPV PkgConfig::VIDERE_WAVEFORM)

if(BUILD_TESTING)
  foreach(check crossfade engine waveform video_surface playback queue paired_video sleep_timer segments performance gesture captions)
    add_executable(videre_${check}_test tests/${check}_test.cpp)
    target_link_libraries(videre_${check}_test PRIVATE videre_playback
      Qt6::Test PkgConfig::VIDERE_MPV PkgConfig::VIDERE_WAVEFORM)
    add_test(NAME playback_${check} COMMAND videre_${check}_test)
    set_tests_properties(playback_${check} PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
  endforeach()
endif()
