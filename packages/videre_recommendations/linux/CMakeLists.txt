cmake_minimum_required(VERSION 3.10)

find_program(JLINK jlink HINTS "$ENV{JAVA_HOME}/bin")
if(NOT JLINK)
  message(FATAL_ERROR "The Linux recommendation engine needs JDK 21 (jlink)")
endif()

set(ANDROID_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../../android")
if(EXISTS "${ANDROID_DIR}/gradlew" AND EXISTS "${ANDROID_DIR}/gradle/wrapper/gradle-wrapper.jar")
  set(GRADLE sh "${ANDROID_DIR}/gradlew")
else()
  find_program(GRADLE gradle)
  if(NOT GRADLE)
    message(FATAL_ERROR "Install Gradle 8.7 to build the Linux recommendation engine")
  endif()
endif()

set(RUNTIME "${CMAKE_CURRENT_BINARY_DIR}/runtime")
add_custom_command(
  OUTPUT runtime.stamp
  COMMAND "${CMAKE_COMMAND}" -E remove_directory "${RUNTIME}"
  COMMAND "${JLINK}" --add-modules java.base --strip-debug --no-header-files
          --no-man-pages --compress=zip-6 --output "${RUNTIME}"
  COMMAND "${CMAKE_COMMAND}" -E touch runtime.stamp
  DEPENDS "${JLINK}"
  VERBATIM
)

add_custom_target(videre_recommendations ALL
  COMMAND ${GRADLE} --no-daemon --project-dir "${CMAKE_CURRENT_SOURCE_DIR}"
          --project-cache-dir "${CMAKE_CURRENT_BINARY_DIR}/gradle"
          "-PoutputDir=${CMAKE_CURRENT_BINARY_DIR}/engine" bundle
  DEPENDS runtime.stamp
  VERBATIM
)
add_dependencies(${BINARY_NAME} videre_recommendations)

install(DIRECTORY "${RUNTIME}" "${CMAKE_CURRENT_BINARY_DIR}/engine/bundle/"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}/recommendations"
  USE_SOURCE_PERMISSIONS COMPONENT Runtime)
