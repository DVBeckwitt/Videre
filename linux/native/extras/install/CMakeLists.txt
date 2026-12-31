add_library(videre_install STATIC install.cpp install.h installation.cpp installation.h)
target_link_libraries(videre_install PUBLIC Qt6::Widgets)
target_include_directories(videre_install PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/../..")

get_filename_component(project_root "${CMAKE_CURRENT_SOURCE_DIR}/../../../.." ABSOLUTE)
set(recommendations "${project_root}/packages/videre_recommendations")
qt_add_resources(videre_install "videre_installer"
    PREFIX "/" BASE "${project_root}"
    FILES
        "${project_root}/linux/native/com.github.dvbeckwitt.videre.desktop"
        "${project_root}/assets/icon-with-background.png"
        "${project_root}/LICENSE"
        "${project_root}/assets/licenses/upstream-ui.txt"
        "${project_root}/assets/licenses/GPL-3.0.txt"
        "${recommendations}/LICENSE"
        "${recommendations}/linux/licenses/LICENSE-APACHE-2.0.txt"
        "${recommendations}/THIRD_PARTY_NOTICES.txt")

if(BUILD_TESTING)
    add_executable(videre_install_test install_test.cpp)
    target_link_libraries(videre_install_test PRIVATE videre_install Qt6::Test)
    add_test(NAME videre_install_test COMMAND videre_install_test)
    set_tests_properties(videre_install_test PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
endif()
