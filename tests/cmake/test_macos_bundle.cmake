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

function(expect_plist_value key expected)
    execute_process(
        COMMAND "${TB_TEST_PLUTIL}" -extract "${key}" raw -o - "${TEST_PLIST}"
        RESULT_VARIABLE rc
        OUTPUT_VARIABLE actual
        ERROR_VARIABLE err
        OUTPUT_STRIP_TRAILING_WHITESPACE)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "FAIL: could not read ${key} from ${TEST_PLIST}\n${err}")
    endif()
    if(NOT actual STREQUAL expected)
        message(FATAL_ERROR "FAIL: ${key} is '${actual}', expected '${expected}'")
    endif()
    message(STATUS "PASS: ${key}=${actual}")
endfunction()

expect_plist_value(CFBundleName "Torrent Builder")
expect_plist_value(CFBundleIdentifier "io.github.cantalupo555.torrent-builder")
expect_plist_value(CFBundleVersion "${TEST_EXPECTED_VERSION}")
expect_plist_value(CFBundleShortVersionString "${TEST_EXPECTED_VERSION}")
