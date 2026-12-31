add_library(videre_support STATIC
    client.cpp
    diagnostics.cpp
    feedback.cpp
    notes.cpp
    releases.cpp
    reports.cpp
    support.cpp
)
target_link_libraries(videre_support PUBLIC videre_core)

get_filename_component(release_directory "${CMAKE_CURRENT_SOURCE_DIR}/../../../../docs/releases" ABSOLUTE)
file(GLOB release_files CONFIGURE_DEPENDS "${release_directory}/v*.md")
if(release_files)
    qt_add_resources(videre_support "videre_release_notes"
        PREFIX "/videre/releases"
        BASE "${release_directory}"
        FILES ${release_files})
endif()

if(BUILD_TESTING)
    add_executable(videre_support_test tests/support_test.cpp)
    target_link_libraries(videre_support_test PRIVATE videre_support Qt6::Test)
    add_test(NAME videre_support_test COMMAND videre_support_test)
    set_tests_properties(videre_support_test PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
endif()
