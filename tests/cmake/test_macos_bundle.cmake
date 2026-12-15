# Verifies the Info.plist values set by the macOS bundle properties in
# CMakeLists.txt. The regular macOS build job runs ctest, so a typo or a
# dropped property fails CI instead of shipping a generic bundle.

if(NOT DEFINED TEST_PLIST OR NOT DEFINED TEST_EXPECTED_VERSION)
    message(FATAL_ERROR "TEST_PLIST and TEST_EXPECTED_VERSION are required")
endif()

if(NOT EXISTS "${TEST_PLIST}")
    message(FATAL_ERROR "Info.plist not found: ${TEST_PLIST}")
endif()

find_program(TB_TEST_PLUTIL plutil)
if(NOT TB_TEST_PLUTIL)
    message(FATAL_ERROR "plutil is required to inspect ${TEST_PLIST}")
endif()

# Strip exactly one trailing LF (plutil's own), then one CR, mirroring
# test_gui_version.cmake's CR handling: OUTPUT_STRIP_TRAILING_WHITESPACE
# would also hide a trailing space in the plist value itself, and
# stripping every trailing LF would hide a value that itself ends in LF.
function(strip_plist_output value out_var)
    set(_stripped "${value}")
    string(LENGTH "${_stripped}" _len)
    if(_len GREATER 0)
        math(EXPR _last "${_len} - 1")
        string(SUBSTRING "${_stripped}" ${_last} 1 _char)
        if(_char STREQUAL "\n")
            string(SUBSTRING "${_stripped}" 0 ${_last} _stripped)
            string(LENGTH "${_stripped}" _len)
        endif()
    endif()
    if(_len GREATER 0)
        math(EXPR _last "${_len} - 1")
        string(SUBSTRING "${_stripped}" ${_last} 1 _char)
        if(_char STREQUAL "\r")
            string(SUBSTRING "${_stripped}" 0 ${_last} _stripped)
        endif()
    endif()
    set(${out_var} "${_stripped}" PARENT_SCOPE)
endfunction()

function(expect_plist_value key expected)
    execute_process(
        COMMAND "${TB_TEST_PLUTIL}" -extract "${key}" raw -o - "${TEST_PLIST}"
        RESULT_VARIABLE rc
        OUTPUT_VARIABLE actual
        ERROR_VARIABLE err)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "FAIL: could not read ${key} from ${TEST_PLIST}\n${err}")
    endif()
    strip_plist_output("${actual}" actual)
    if(NOT actual STREQUAL expected)
        message(FATAL_ERROR "FAIL: ${key} is '${actual}', expected '${expected}'")
    endif()
    message(STATUS "PASS: ${key}=${actual}")
endfunction()

expect_plist_value(CFBundleName "Torrent Builder")
expect_plist_value(CFBundleIdentifier "io.github.cantalupo555.torrent-builder")
expect_plist_value(CFBundleVersion "${TEST_EXPECTED_VERSION}")
expect_plist_value(CFBundleShortVersionString "${TEST_EXPECTED_VERSION}")

# Synthetic guard for the strip itself: a trailing space in the value must
# survive (so the comparisons above would fail on it), while plutil's own
# trailing newline is removed, and a CRLF/CR ending loses its CR once the LF
# is gone. Without a fixture the real plist only ever exercises the clean path.
strip_plist_output("Torrent Builder \n" _probe)
if(NOT _probe STREQUAL "Torrent Builder ")
    message(FATAL_ERROR "FAIL: plist strip hid a trailing space, got '${_probe}'")
endif()
strip_plist_output("Torrent Builder\n" _probe)
if(NOT _probe STREQUAL "Torrent Builder")
    message(FATAL_ERROR "FAIL: plist strip did not remove the trailing newline, got '${_probe}'")
endif()
strip_plist_output("Torrent Builder\n\n" _probe)
if(NOT _probe STREQUAL "Torrent Builder\n")
    message(FATAL_ERROR "FAIL: plist strip removed more than one trailing LF, got '${_probe}'")
endif()
strip_plist_output("Torrent Builder\r\n" _probe)
if(NOT _probe STREQUAL "Torrent Builder")
    message(FATAL_ERROR "FAIL: plist strip did not remove the CRLF line ending, got '${_probe}'")
endif()
strip_plist_output("Torrent Builder\r" _probe)
if(NOT _probe STREQUAL "Torrent Builder")
    message(FATAL_ERROR "FAIL: plist strip did not remove the trailing CR, got '${_probe}'")
endif()
message(STATUS "PASS: plist strip removes only the trailing CR/LF")
