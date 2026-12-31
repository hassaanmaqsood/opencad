if(ESP_PLATFORM)
  idf_component_register(
    SRCS
      "src/oc_config.c"
      "src/oc_sdf.c"
      "src/oc_tape.c"
      "src/oc_stream.c"
      "src/oc_mesh.c"
      "src/oc_surfacenets.c"
      "src/oc_scene.c"
    INCLUDE_DIRS "include"
  )
  return()
endif()

cmake_minimum_required(VERSION 3.16)
project(opencad-edge VERSION 1.0.0 LANGUAGES C CXX)

set(OC_PROFILE "0" CACHE STRING "Memory profile: 0=auto, 1=TINY, 2=COMPACT, 3=FULL")
option(OC_ENABLE_CDML_EXPORT "Enable optional CDML v1.0 XML serialization in oc_scene" OFF)

add_library(opencad_edge STATIC
  src/oc_config.c
  src/oc_sdf.c
  src/oc_tape.c
  src/oc_stream.c
  src/oc_mesh.c
  src/oc_surfacenets.c
  src/oc_scene.c
)
add_library(opencad::edge ALIAS opencad_edge)

set_target_properties(opencad_edge PROPERTIES
  C_STANDARD 99
  C_STANDARD_REQUIRED ON
  C_EXTENSIONS OFF
)

target_include_directories(opencad_edge PUBLIC
  $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/include>
  $<INSTALL_INTERFACE:include>
)

if(NOT OC_PROFILE STREQUAL "0")
  target_compile_definitions(opencad_edge PUBLIC OC_PROFILE=${OC_PROFILE})
endif()

if(OC_ENABLE_CDML_EXPORT)
  target_compile_definitions(opencad_edge PUBLIC OC_ENABLE_CDML_EXPORT=1)
endif()

if(UNIX AND NOT MSVC)
  target_compile_options(opencad_edge PRIVATE -Wall -Wextra -Werror -Wpedantic)
  target_link_libraries(opencad_edge PUBLIC m)
endif()

if(CMAKE_PROJECT_NAME STREQUAL PROJECT_NAME)
  include(CTest)
  if(BUILD_TESTING)
    add_executable(test_edge_sdk_c tests/test_edge_sdk.c)
    target_link_libraries(test_edge_sdk_c PRIVATE opencad_edge)
    if(MSVC)
      target_compile_options(test_edge_sdk_c PRIVATE /W4)
    else()
      target_compile_options(test_edge_sdk_c PRIVATE -Wall -Wextra -Werror -Wpedantic)
    endif()
    add_test(NAME edge_sdk_c COMMAND test_edge_sdk_c)

    add_executable(test_edge_sdk_cpp tests/test_edge_sdk_cpp.cpp)
    set_target_properties(test_edge_sdk_cpp PROPERTIES CXX_STANDARD 17 CXX_STANDARD_REQUIRED ON)
    target_link_libraries(test_edge_sdk_cpp PRIVATE opencad_edge)
    if(MSVC)
      target_compile_options(test_edge_sdk_cpp PRIVATE /W4)
    else()
      target_compile_options(test_edge_sdk_cpp PRIVATE -Wall -Wextra -Werror)
    endif()
    add_test(NAME edge_sdk_cpp COMMAND test_edge_sdk_cpp)
  endif()
endif()
