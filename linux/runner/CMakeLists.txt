cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
# Embed the existing brand asset so direct bundle launches also have a window
# icon, without relying on a preinstalled desktop theme or working directory.
find_program(GLIB_COMPILE_RESOURCES glib-compile-resources)
if(NOT GLIB_COMPILE_RESOURCES)
  message(FATAL_ERROR "glib-compile-resources is required to embed the MolStr icon")
endif()
set(MOLSTR_RESOURCE_SOURCE "${CMAKE_CURRENT_BINARY_DIR}/molstr_resources.cc")
add_custom_command(
  OUTPUT "${MOLSTR_RESOURCE_SOURCE}"
  COMMAND ${GLIB_COMPILE_RESOURCES}
    "${CMAKE_CURRENT_SOURCE_DIR}/resources/molstr.gresource.xml"
    --sourcedir=${CMAKE_CURRENT_SOURCE_DIR}/resources
    --generate-source --c-name=molstr --target=${MOLSTR_RESOURCE_SOURCE}
  DEPENDS "resources/molstr.gresource.xml"
    "${CMAKE_CURRENT_SOURCE_DIR}/../../branding/play_store_icon_512.png"
  VERBATIM
)

add_executable(${BINARY_NAME}
  "main.cc"
  "my_application.cc"
  "${MOLSTR_RESOURCE_SOURCE}"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
