# packaging_timeouts: packaging_args keeps TIMEOUT 900 and
# packaging_verify TIMEOUT 1800 (it needs the headroom on the slowest
# windows-11-arm runner, where a 900s cap killed it at 900.03s).
# packaging_windows (registered where bash/unzip/zip exist, not on WIN32)
# and packaging_macos (additionally requiring python3) are asserted TIMEOUT 120
# whenever they are registered.
#
# A dropped shift in a while-loop argument parser would hang the suite
# forever; the timeout turns that into a failure. This script reads the
# registered test properties back through ctest's JSON report so a
# dropped set_tests_properties, a dropped test name, or a changed value
# fails here instead of silently restoring the unbounded hang.
if(NOT DEFINED TEST_BINARY_DIR OR NOT DEFINED TEST_CTEST_COMMAND OR NOT DEFINED EXPECT_PACKAGING_WINDOWS OR NOT DEFINED EXPECT_PACKAGING_MACOS)
    message(FATAL_ERROR "TEST_BINARY_DIR, TEST_CTEST_COMMAND, EXPECT_PACKAGING_WINDOWS and EXPECT_PACKAGING_MACOS are required")
endif()

execute_process(
    COMMAND "${TEST_CTEST_COMMAND}" --test-dir "${TEST_BINARY_DIR}" --show-only=json-v1
    OUTPUT_VARIABLE _json
    RESULT_VARIABLE _rc)
if(NOT _rc EQUAL 0)
    message(FATAL_ERROR "ctest --show-only failed with exit ${_rc}")
endif()

string(JSON _count LENGTH "${_json}" tests)
set(_checked_args OFF)
set(_checked_verify OFF)
set(_checked_windows OFF)
set(_checked_macos OFF)
if(_count GREATER 0)
    math(EXPR _last "${_count} - 1")
    foreach(_i RANGE ${_last})
        string(JSON _name GET "${_json}" tests ${_i} name)
        if(_name STREQUAL "packaging_args" OR _name STREQUAL "packaging_verify" OR _name STREQUAL "packaging_windows" OR _name STREQUAL "packaging_macos")
            string(JSON _props GET "${_json}" tests ${_i} properties)
            string(JSON _pcount LENGTH "${_props}")
            set(_timeout "")
            if(_pcount GREATER 0)
                math(EXPR _plast "${_pcount} - 1")
                foreach(_j RANGE ${_plast})
                    string(JSON _pname GET "${_props}" ${_j} name)
                    if(_pname STREQUAL "TIMEOUT")
                        string(JSON _timeout GET "${_props}" ${_j} value)
                    endif()
                endforeach()
            endif()
            if(_name STREQUAL "packaging_args")
                set(_expected "900")
                set(_checked_args ON)
            elseif(_name STREQUAL "packaging_verify")
                set(_expected "1800")
                set(_checked_verify ON)
            elseif(_name STREQUAL "packaging_macos")
                set(_expected "120")
                set(_checked_macos ON)
            else()
                set(_expected "120")
                set(_checked_windows ON)
            endif()
            if(NOT _timeout MATCHES "^${_expected}(\\.0)?$")
                message(FATAL_ERROR "${_name} TIMEOUT is '${_timeout}', expected ${_expected}")
            endif()
        endif()
    endforeach()
endif()

if(NOT _checked_args OR NOT _checked_verify)
    message(FATAL_ERROR "packaging_args and packaging_verify must both be registered (args=${_checked_args} verify=${_checked_verify})")
endif()
if(EXPECT_PACKAGING_WINDOWS AND NOT _checked_windows)
    message(FATAL_ERROR "packaging_windows must be registered with TIMEOUT 120 on this runner (bash/unzip/zip present, not WIN32)")
endif()
if(NOT EXPECT_PACKAGING_WINDOWS AND _checked_windows)
    message(FATAL_ERROR "packaging_windows is registered but registration was not expected on this runner (CMakeLists condition mismatch)")
endif()
if(EXPECT_PACKAGING_MACOS AND NOT _checked_macos)
    message(FATAL_ERROR "packaging_macos must be registered with TIMEOUT 120 on this runner (bash/unzip/zip/python3 present, not WIN32)")
endif()
if(NOT EXPECT_PACKAGING_MACOS AND _checked_macos)
    message(FATAL_ERROR "packaging_macos is registered but registration was not expected on this runner (CMakeLists condition mismatch)")
endif()
message(STATUS "packaging_timeouts: packaging_args reports TIMEOUT 900 and packaging_verify TIMEOUT 1800 (packaging_windows checked=${_checked_windows}, packaging_macos checked=${_checked_macos})")
