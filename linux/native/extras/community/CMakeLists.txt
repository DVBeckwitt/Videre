find_package(OpenSSL REQUIRED COMPONENTS Crypto)
find_package(ZLIB REQUIRED)

add_library(videre_community STATIC
  community.cpp community.h feeds.cpp feeds.h rules.cpp rules.h
  settings.cpp settings.h verify.cpp verify.h)
target_link_libraries(videre_community PUBLIC videre_core PRIVATE OpenSSL::Crypto ZLIB::ZLIB)

if(BUILD_TESTING)
  foreach(source rules verify feeds settings service)
    set(target community_${source}_test)
    add_executable(${target} ${source}_test.cpp)
    target_link_libraries(${target} PRIVATE videre_community Qt6::Test OpenSSL::Crypto ZLIB::ZLIB)
    add_test(NAME ${target} COMMAND ${target})
    set_tests_properties(${target} PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
  endforeach()
endif()
