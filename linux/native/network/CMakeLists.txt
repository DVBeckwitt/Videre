pkg_check_modules(ACCOUNT_SECRET REQUIRED IMPORTED_TARGET libsecret-1)
add_library(videre_network STATIC
  discovery_cache.cpp discovery_cache.h discovery_policy.cpp discovery_policy.h
  actions.cpp actions.h provider.cpp provider.h
  browser_sign_in.cpp browser_sign_in.h
  account_client.cpp account_client.h remembered_sessions.cpp remembered_sessions.h
  session_vault.cpp session_vault.h accounts.cpp accounts.h catalog.cpp catalog.h companions.cpp companions.h
  backup_checks.cpp backup_checks.h download_policy.h network.cpp network.h proxy.h
  streams.cpp streams.h stream_hls.cpp stream_hls.h transport.cpp transport.h)
target_link_libraries(videre_network PUBLIC videre_core PRIVATE PkgConfig::ACCOUNT_SECRET)

if(BUILD_TESTING)
  foreach(target discovery_cache_test discovery_policy_test
                 provider_test actions_test account_client_test browser_sign_in_test remembered_sessions_test
                 accounts_test instance_presets_test backup_checks_test catalog_test companions_test streams_test network_test)
    add_executable(${target} ${target}.cpp)
    target_link_libraries(${target} PRIVATE videre_network Qt6::Test)
    add_test(NAME ${target} COMMAND ${target})
    set_tests_properties(${target} PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
  endforeach()
endif()
