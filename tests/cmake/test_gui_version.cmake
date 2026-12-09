# Executing the GUI with --version must exit 0 and print the version line.
# PASS_REGULAR_EXPRESSION alone ignores the exit code, which would let a
# probe that prints correctly but returns 1 pass here while failing the
# packagers' set -e version assert.

if(NOT DEFINED TEST_GUI_BIN)
    message(FATAL_ERROR "TEST_GUI_BIN is required")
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
if(NOT out MATCHES "torrent-builder-gui (dev|[0-9]+\\.[0-9]+\\.[0-9]+.*)")
    message(FATAL_ERROR
        "FAIL: gui --version output '${out}' does not match the expected shape")
endif()
message(STATUS "PASS: gui --version exits 0 with version output")
