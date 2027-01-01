pkg_check_modules(LIBARCHIVE REQUIRED IMPORTED_TARGET libarchive)

add_library(videre_support STATIC
    client.cpp
    diagnostics.cpp
    feedback.cpp
    notes.cpp
    package.cpp
    releases.cpp
    reports.cpp
    support.cpp
    update_job.cpp
)
target_link_libraries(videre_support PUBLIC videre_core PRIVATE PkgConfig::LIBARCHIVE)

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
    add_executable(videre_package_test tests/package_test.cpp)
    target_link_libraries(videre_package_test PRIVATE videre_support Qt6::Test PkgConfig::LIBARCHIVE)
    add_test(NAME videre_package_test COMMAND videre_package_test)
endif()
