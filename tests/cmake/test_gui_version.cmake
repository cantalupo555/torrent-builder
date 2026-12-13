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
# Strip trailing newlines, then exactly one trailing CR, mirroring
# assert_reports_version in packaging/common.sh: a trailing space must
# fail instead of being normalized away. Manual suffix chopping only —
# CMake regex classes treat CR and LF interchangeably here. Note CMake's
# output capture itself collapses a trailing CRLF pair, so a doubled CR
# cannot be distinguished at this layer; the one-CR strip keeps the
# comparison identical to the packager's for every captured form.
set(out_stripped "${out}")
string(LENGTH "${out_stripped}" out_len)
while(out_len GREATER 0)
    math(EXPR last_idx "${out_len} - 1")
    string(SUBSTRING "${out_stripped}" ${last_idx} 1 last_char)
    if(last_char STREQUAL "\n")
        string(SUBSTRING "${out_stripped}" 0 ${last_idx} out_stripped)
        string(LENGTH "${out_stripped}" out_len)
    else()
        break()
    endif()
endwhile()
if(out_len GREATER 0)
    math(EXPR last_idx "${out_len} - 1")
    string(SUBSTRING "${out_stripped}" ${last_idx} 1 last_char)
    if(last_char STREQUAL "\r")
        string(SUBSTRING "${out_stripped}" 0 ${last_idx} out_stripped)
    endif()
endif()
if(NOT out_stripped STREQUAL "torrent-builder-gui ${TEST_GUI_EXPECTED_VERSION}")
    message(FATAL_ERROR
        "FAIL: gui --version output '${out}' does not equal 'torrent-builder-gui ${TEST_GUI_EXPECTED_VERSION}'")
endif()
message(STATUS "PASS: gui --version exits 0 with the expected version output")
