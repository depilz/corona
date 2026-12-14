cmake_minimum_required(VERSION 3.13)
project(mpg123 C ASM)

include(mpg123.cmake)

add_library( mpg123 SHARED ${MPG123_SOURCES} )
target_include_directories( mpg123 PRIVATE ${MPG123_INCLUDE_DIRS} )

if(ANDROID AND (ANDROID_ABI STREQUAL "arm64-v8a" OR ANDROID_ABI STREQUAL "x86_64"))
	# NDK version < 28
	target_link_options(mpg123 PRIVATE "-Wl,-z,max-page-size=16384")
	# NDK version <= 22
	target_link_options(mpg123 PRIVATE "-Wl,-z,common-page-size=16384")
endif()
target_link_libraries( mpg123 log )
