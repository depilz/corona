# libmpg123 sources and settings, shared by the Android library (CMakeLists.txt beside this file)
# and the Linux executables (platform/linux/CMakeList.txt). It sets variables and source-file
# properties only, so that CMake 3.4 can include it:
#   MPG123_SOURCES       the files to compile; they carry the library's own definitions
#   MPG123_INCLUDE_DIRS  the directories those files need, config.h's first
#   MPG123_INCLUDE_DIR   the public header mpg123.h, for code that calls the library

get_filename_component(MPG123_ROOT "${CMAKE_CURRENT_LIST_DIR}/.." ABSOLUTE)
set(MPG123_INCLUDE_DIR "${MPG123_ROOT}/src/include")
set(MPG123_INCLUDE_DIRS "${CMAKE_CURRENT_LIST_DIR}" "${MPG123_ROOT}/src/compat" "${MPG123_INCLUDE_DIR}")

file(STRINGS "${CMAKE_CURRENT_LIST_DIR}/sources.txt" _mpg123_files REGEX "^[^#]")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${CMAKE_CURRENT_LIST_DIR}/sources.txt")
set(MPG123_SOURCES "")
foreach(_mpg123_file ${_mpg123_files})
	list(APPEND MPG123_SOURCES "${MPG123_ROOT}/${_mpg123_file}")
endforeach()

# arm64 takes the NEON64 synth at build time: choosing at run time (OPT_MULTI) would install a
# process-wide SIGILL handler to probe the CPU.
set(MPG123_DEFINITIONS REAL_IS_FLOAT NO_REAL)
if(ANDROID AND ANDROID_ABI STREQUAL "arm64-v8a")
	list(APPEND MPG123_DEFINITIONS OPT_NEON64)
	foreach(_mpg123_asm dct36_neon64 dct64_neon64_float synth_neon64_s32 synth_stereo_neon64_s32
			synth_neon64_accurate synth_stereo_neon64_accurate)
		list(APPEND MPG123_SOURCES "${MPG123_ROOT}/src/libmpg123/${_mpg123_asm}.S")
	endforeach()
else()
	list(APPEND MPG123_DEFINITIONS OPT_GENERIC)
endif()

set_source_files_properties(${MPG123_SOURCES} PROPERTIES COMPILE_DEFINITIONS "${MPG123_DEFINITIONS}")
