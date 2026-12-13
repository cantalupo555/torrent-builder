# Executing the GUI with --version must exit 0 and print exactly
# "torrent-builder-gui <expected-version>". PASS_REGULAR_EXPRESSION alone
# ignores the exit code, which would let a probe that prints correctly but
# returns 1 pass here while failing the packagers' set -e version assert;
# a shape-only pattern would likewise let a wrong hard-coded version pass.
# Compare the stripped output with STREQUAL so regex-significant expected
# values (the untagged "dev (<short-sha>)" display version) stay literal.

if(NOT DEFINED TEST_GUI_BIN)
    message(FATAL_ERROR "TEST_GUI_BIN is required")
endif()

if(NOT DEFINED TEST_GUI_EXPECTED_VERSION)
    message(FATAL_ERROR "TEST_GUI_EXPECTED_VERSION is required")
endif()

if(NOT DEFINED TEST_GUI_ARGS)
    set(TEST_GUI_ARGS "--version")
endif()

execute_process(
    COMMAND "${TEST_GUI_BIN}" ${TEST_GUI_ARGS}
    OUTPUT_VARIABLE out
    ERROR_VARIABLE err
    RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR
        "FAIL: gui ${TEST_GUI_ARGS} exited ${rc}\n${out}\n${err}")
endif()
string(REPLACE "\r" "" out_stripped "${out}")
string(STRIP "${out_stripped}" out_stripped)
if(NOT out_stripped STREQUAL "torrent-builder-gui ${TEST_GUI_EXPECTED_VERSION}")
    message(FATAL_ERROR
        "FAIL: gui --version output '${out}' does not equal 'torrent-builder-gui ${TEST_GUI_EXPECTED_VERSION}'")
endif()
message(STATUS "PASS: gui --version exits 0 with the expected version output")
