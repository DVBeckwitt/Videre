# Linux uses the host's ffmpeg and ffprobe. Flutter discovers the mobile
# FFmpegKit dependency on Linux too, which would fetch a second, x64-only
# codec bundle at configure time. Filter build copies after every regeneration.
function(prepare_linux_plugins filename)
  set(source "${FLUTTER_MANAGED_DIR}/${filename}")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${source}")
  file(READ "${source}" generated)
  set(plugin "ffmpeg_kit_flutter_new_audio")
  if(filename STREQUAL "generated_plugins.cmake")
    string(REGEX REPLACE "\n[ \t]*${plugin}[ \t]*\n" "\n" generated "${generated}")
  else()
    string(REGEX REPLACE "#include <${plugin}/[^>]+>\n" "" generated "${generated}")
    string(REGEX REPLACE
      "  g_autoptr\\(FlPluginRegistrar\\) ${plugin}_registrar =[^;]+;[^;]+\\(${plugin}_registrar\\);\n"
      "" generated "${generated}")
  endif()
  if(generated MATCHES "${plugin}|FFmpegKitFlutterPlugin")
    message(FATAL_ERROR "Unexpected Flutter plugin registration in ${source}")
  endif()
  file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/${filename}" "${generated}")
endfunction()

prepare_linux_plugins(generated_plugins.cmake)
prepare_linux_plugins(generated_plugin_registrant.cc)
