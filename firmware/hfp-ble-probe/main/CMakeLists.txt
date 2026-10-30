idf_component_register(
    SRCS "app_main.c" "audio.c" "audio_core.c" "joy_mux.c" "ptt.c" "ptt_core.c" "ble.c" "hfp.c" "display.c" "display_render.c"
         "controller.c" "controller_core.c" "imu.c" "telemetry.c" "telemetry_core.c" "power_core.c" "input_tx_core.c"
         "standby.c" "standby_core.c"
    INCLUDE_DIRS "."
    REQUIRES bt nvs_flash esp_driver_gpio esp_driver_i2c esp_driver_i2s esp_driver_spi esp_lcd
             console esp_timer esp_system esp_hw_support
)

# Keep the classic ACL active during this HFP/BLE probe. The fixed SDK's HF
# power table otherwise requests sniff while SCO is running (HCI rejects it).
# This documented-in-source override leaves role switching enabled.
idf_component_get_property(probe_bt_library bt COMPONENT_LIB)
target_compile_definitions(${probe_bt_library} PRIVATE
    BTA_DM_LINK_POLICY_SETTINGS=HCI_ENABLE_MASTER_SLAVE_SWITCH)
