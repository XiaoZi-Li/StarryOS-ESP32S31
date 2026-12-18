# No radios: the ESP-Hosted firmware and its components are gone, so both
# harts are free for OpenSBI and the kernel.
idf_component_register(SRCS main.c
                       REQUIRES freertos esp_partition esp_psram esp_rom
                                bootloader_support esp_hw_support hal soc log heap
                                esp_hal_wdt spi_flash
                       INCLUDE_DIRS ".")
