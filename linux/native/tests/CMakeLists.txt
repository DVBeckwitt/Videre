add_executable(videre_core_test core_test.cpp)
target_link_libraries(videre_core_test PRIVATE videre_core Qt6::Test)
add_test(NAME core COMMAND videre_core_test)
