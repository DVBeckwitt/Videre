find_package(OpenSSL REQUIRED COMPONENTS Crypto)
pkg_check_modules(LIBARCHIVE REQUIRED IMPORTED_TARGET libarchive)

add_library(videre_transfer STATIC
    files.cpp
    navigation.cpp
    portable.cpp
    profiledialog.cpp
    profiles.cpp
    recommendations.cpp
    records.cpp
    sealed.cpp
    sharing.cpp
    takeout.cpp
    takeoutfiles.cpp
    transfer.cpp
)
target_link_libraries(videre_transfer PUBLIC videre_core Qt6::Widgets PRIVATE PkgConfig::LIBARCHIVE OpenSSL::Crypto)

if(BUILD_TESTING)
    add_executable(videre_transfer_test tests/transfer_test.cpp)
    target_link_libraries(videre_transfer_test PRIVATE videre_transfer Qt6::Test)
    add_test(NAME videre_transfer_test COMMAND videre_transfer_test)
    set_tests_properties(videre_transfer_test PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")

    add_executable(videre_takeout_test tests/takeout_test.cpp)
    target_link_libraries(videre_takeout_test PRIVATE videre_transfer Qt6::Test PkgConfig::LIBARCHIVE)
    add_test(NAME videre_takeout_test COMMAND videre_takeout_test)

    add_executable(videre_profiles_test tests/profiles_test.cpp)
    target_link_libraries(videre_profiles_test PRIVATE videre_transfer Qt6::Test)
    add_test(NAME videre_profiles_test COMMAND videre_profiles_test)
    set_tests_properties(videre_profiles_test PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
endif()
