cmake_minimum_required(VERSION 3.16)
set(PROJECT_VER "0.10.1-dev1")
include($ENV{IDF_PATH}/tools/cmake/project.cmake)
project(stickc_hfp_ble_probe)

# Source restored with old timestamps must not silently link an old idle-dimmer
# object. Check the linked policy on EVERY build, including no-op builds/flash.
idf_build_get_property(probe_elf EXECUTABLE)
add_custom_target(verify_fixed_backlight ALL
    COMMAND "${PYTHON}" "${CMAKE_CURRENT_LIST_DIR}/../../tools/verify-firmware-backlight.py"
            --objdump "${CMAKE_OBJDUMP}" "$<TARGET_FILE:${probe_elf}>"
    DEPENDS ${probe_elf}
    VERBATIM)
add_dependencies(gen_project_binary verify_fixed_backlight)
