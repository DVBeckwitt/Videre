add_library(videre_lyrics STATIC
  dialog.cpp dialog.h
  lrclib.cpp lrclib.h
  reader.cpp reader.h
  transcript.cpp transcript.h)
target_link_libraries(videre_lyrics PUBLIC videre_core PRIVATE videre_library)

if(BUILD_TESTING)
  add_executable(videre_lyrics_test test_lyrics.cpp)
  target_link_libraries(videre_lyrics_test PRIVATE videre_lyrics Qt6::Test)
  add_test(NAME lyrics COMMAND videre_lyrics_test)
  set_tests_properties(lyrics PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
endif()
