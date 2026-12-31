add_library(videre_stats STATIC
    charts.cpp charts.h
    listening.cpp listening.h
    panel.cpp panel.h
    stats.cpp stats.h
    summary.cpp
)
target_link_libraries(videre_stats PUBLIC videre_core)

if(BUILD_TESTING)
    add_executable(videre_stats_test tests/stats_test.cpp)
    target_link_libraries(videre_stats_test PRIVATE videre_stats Qt6::Test)
    add_test(NAME videre_stats_test COMMAND videre_stats_test)
    set_tests_properties(videre_stats_test PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
endif()
