find_package(OpenSSL REQUIRED COMPONENTS Crypto)
pkg_check_modules(SECRET REQUIRED IMPORTED_TARGET libsecret-1)
add_library(videre_sync STATIC document.cpp document.h remote.cpp remote.h ledger.cpp ledger.h
    controller.cpp controller.h vault.cpp vault.h dialog.cpp)
target_link_libraries(videre_sync PUBLIC videre_core PRIVATE OpenSSL::Crypto PkgConfig::SECRET)

if(BUILD_TESTING)
  add_executable(videre_sync_test sync_test.cpp)
  target_link_libraries(videre_sync_test PRIVATE videre_sync Qt6::Test)
  add_test(NAME playback_sync COMMAND videre_sync_test)
  set_tests_properties(playback_sync PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
endif()
