add_library(videre_support STATIC
    client.cpp
    feedback.cpp
    releases.cpp
    reports.cpp
    support.cpp
)
target_link_libraries(videre_support PUBLIC videre_core)

if(BUILD_TESTING)
    add_executable(videre_support_test tests/support_test.cpp)
    target_link_libraries(videre_support_test PRIVATE videre_support Qt6::Test)
    add_test(NAME videre_support_test COMMAND videre_support_test)
    set_tests_properties(videre_support_test PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
endif()
