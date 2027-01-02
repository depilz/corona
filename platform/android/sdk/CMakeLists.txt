cmake_minimum_required(VERSION 3.4.1)

project("CoronaAAR")

add_definitions( -DNDEBUG -DANDROID_NDK -DRtt_ANDROID_ENV )
# No fused multiply-add contraction in any native target, so floating-point results match the NDK r18 builds.
add_compile_options(-ffp-contract=off)
# No _FORTIFY_SOURCE from the NDK toolchain, so native targets compile without fortified libc calls, as with NDK r18.
add_compile_options(-U_FORTIFY_SOURCE)

get_filename_component(CORONA_ROOT "${CMAKE_SOURCE_DIR}/../../.." ABSOLUTE)

set(Lua2CppOutputDir "${CMAKE_CURRENT_BINARY_DIR}/generated_src")
set(LuaIncludePath "${CORONA_ROOT}/external/lua-5.1.3/src")

include(AndroidNdkModules)
android_ndk_import_module_cpufeatures()
include(CMakeGenLua.cmake)

add_subdirectory("../ndk" ${CMAKE_CURRENT_BINARY_DIR}/libcorona_build/)

SET(ALSOFT_UTILS OFF CACHE BOOL "")
SET(ALSOFT_EXAMPLES OFF CACHE BOOL "")
SET(ALSOFT_TESTS OFF CACHE BOOL "")
SET(ALSOFT_INSTALL OFF CACHE BOOL "")
SET(ALSOFT_UPDATE_BUILD_VERSION OFF CACHE BOOL "")
SET(ALSOFT_ENABLE_MODULES OFF CACHE BOOL "")
SET(OBOE_SOURCE "${CORONA_ROOT}/external/oboe-1.11.2" CACHE STRING "")
SET(ALSOFT_BACKEND_OBOE ON CACHE BOOL "")
SET(ALSOFT_REQUIRE_OBOE ON CACHE BOOL "")
SET(ALSOFT_BACKEND_OPENSL ON CACHE BOOL "")
SET(ALSOFT_REQUIRE_OPENSL ON CACHE BOOL "")
# OpenAL Soft's -Werror=function-effects fails 32-bit ABIs under the NDK's clang; the flag is a diagnostic only.
SET(HAVE_WFUNCTION_EFFECTS OFF CACHE BOOL "")
add_subdirectory("${CORONA_ROOT}/external/openal-soft-1.25.2" "${CMAKE_CURRENT_BINARY_DIR}/libopenal_build/")

add_subdirectory("${CORONA_ROOT}/external/lua-5.1.3" "${CMAKE_CURRENT_BINARY_DIR}/liblua_build/")
add_subdirectory("${CORONA_ROOT}/external/JNLua/src/main/c" "${CMAKE_CURRENT_BINARY_DIR}/libjnlua5.1_build/")
add_subdirectory("${CORONA_ROOT}/external/mpg123-1.33.7/corona" "${CMAKE_CURRENT_BINARY_DIR}/libmpg123_build/")
add_subdirectory("${CORONA_ROOT}/external/ALmixer" "${CMAKE_CURRENT_BINARY_DIR}/libalmixer_build/")
add_subdirectory("${CORONA_ROOT}/plugins/ads" "${CMAKE_CURRENT_BINARY_DIR}/libads_build/")
add_subdirectory("${CORONA_ROOT}/plugins/analytics" "${CMAKE_CURRENT_BINARY_DIR}/libanalytics_build/")
add_subdirectory("${CORONA_ROOT}/plugins/licensing/android" "${CMAKE_CURRENT_BINARY_DIR}/liblicensing_build/")
add_subdirectory("${CORONA_ROOT}/plugins/gameNetwork/android" "${CMAKE_CURRENT_BINARY_DIR}/libgameNetwork_build/")
