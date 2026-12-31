add_library(videre_mixes STATIC mixes.h queues.cpp share.h share.cpp
  list.h list.cpp windows.h windows.cpp smart.cpp editor.cpp)
target_link_libraries(videre_mixes PUBLIC videre_core)
qt_add_resources(videre_mixes queue_web
  PREFIX "/queue" BASE "web"
  FILES web/queue.html web/queue.css web/queue.js)
if(BUILD_TESTING)
  add_executable(videre_mixes_test mixes_test.cpp)
  target_link_libraries(videre_mixes_test PRIVATE videre_mixes Qt6::Test)
  add_test(NAME mixes COMMAND videre_mixes_test -platform offscreen)
endif()
