add_library(videre_cast STATIC
  cast.cpp
  adaptive.cpp adaptive.h
  discovery.cpp discovery.h
  localhttp.cpp localhttp.h
  tv.cpp tv.h
  fcast.cpp fcast.h
  relay.cpp relay.h
  vlc.cpp vlc.h)
target_link_libraries(videre_cast PUBLIC videre_core)

if(BUILD_TESTING)
  add_executable(videre_cast_test test_cast.cpp)
  target_link_libraries(videre_cast_test PRIVATE videre_cast Qt6::Test)
  add_test(NAME cast COMMAND videre_cast_test)
  add_executable(videre_cast_dialog_test test_dialog.cpp)
  target_link_libraries(videre_cast_dialog_test PRIVATE videre_cast Qt6::Test)
  add_test(NAME cast_dialog COMMAND videre_cast_dialog_test)
  add_executable(videre_cast_discovery_test test_discovery.cpp)
  target_link_libraries(videre_cast_discovery_test PRIVATE videre_cast Qt6::Test)
  add_test(NAME cast_discovery COMMAND videre_cast_discovery_test)
  add_executable(videre_cast_vlc_test test_vlc.cpp)
  target_link_libraries(videre_cast_vlc_test PRIVATE videre_cast Qt6::Test)
  add_test(NAME cast_vlc COMMAND videre_cast_vlc_test)
  set_tests_properties(cast cast_dialog cast_vlc PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
endif()
