add_library(videre_watch STATIC
  service.cpp service.h
  settings.cpp settings.h)
target_link_libraries(videre_watch PUBLIC videre_core)

if(BUILD_TESTING)
  add_executable(videre_watch_test test_watch.cpp)
  target_link_libraries(videre_watch_test PRIVATE videre_watch Qt6::Test)
  add_test(NAME watch_services COMMAND videre_watch_test)
  set_tests_properties(watch_services PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
endif()
