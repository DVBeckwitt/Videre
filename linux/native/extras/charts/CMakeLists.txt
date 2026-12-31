find_package(LibXml2 REQUIRED)

add_library(videre_charts STATIC
  charts.cpp charts.h dialog.h
  feeds.cpp feeds.h parse.cpp similar.cpp similar.h)
target_link_libraries(videre_charts PUBLIC videre_core PRIVATE LibXml2::LibXml2)

if(BUILD_TESTING)
  add_executable(videre_charts_test test_charts.cpp)
  target_link_libraries(videre_charts_test PRIVATE videre_charts Qt6::Test)
  add_test(NAME charts COMMAND videre_charts_test)
  set_tests_properties(charts PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
endif()
