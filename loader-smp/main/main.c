// SPDX-License-Identifier: BSD-2-Clause
/*
 * Minimal ESP32-S31 loader for the SMP StarryOS port.
 *
 * The vendor loader keeps hart 0 in the ESP-IDF radio firmware and hands only
 * hart 1 to OpenSBI.  This loader starts no radio and hands both harts over:
 *
 *   hart 1: started first, it wins the OpenSBI cold boot lottery and boots
 *           the kernel (the same path that already worked);
 *   hart 0: waits until OpenSBI's platform final init publishes the warm boot
 *           entry in SRAM, then joins as the secondary hart.
 */

#include <stdbool.h>
#include <stdint.h>
#include <inttypes.h>
#include <string.h>

#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "bootloader_random.h"
#include "esp_attr.h"
#include "esp_cpu.h"
#include "esp_err.h"
#include "esp_log.h"
#include "esp_partition.h"
#include "esp_psram.h"
#include "esp_rom_crc.h"
#include "esp_system.h"
#include "esp32s31/rom/ets_sys.h"
#include "riscv/csr.h"
#include "hal/assist_debug_ll.h"
#include "hal/cache_ll.h"
#include "hal/cpu_utility_ll.h"
#include "hal/wdt_hal.h"
#include "heap_memory_layout.h"
#include "soc/soc.h"
#include "soc/cpu_apm_reg.h"
#include "soc/hp_apm_reg.h"
#include "soc/hp_mem_apm_reg.h"
#include "soc/reg_base.h"
#include "soc/spi_mem_c_reg.h"

#define PSRAM_BASE                  0x50000000U
#define OPENSBI_LOAD_ADDR           0x50F00000U
#define OPENSBI_LOAD_SIZE           0x00030000U
#define KERNEL_LOAD_ADDR            0x50000000U
#define KERNEL_IMAGE_SIZE_OFFSET    0x10U
#define KERNEL_MAGIC2_OFFSET        0x38U
#define KERNEL_MAGIC2               0x05435352U
#define KERNEL_SIZE_MAGIC           0x455A4953U
#define PSRAM_PMA_SIZE              0x01000000U
#define LINUX_HART                  1U

/* 256 KiB of PSRAM that the kernel must not grow into (fw-heap in dtsi). */
#define FW_PSRAM_HEAP_ADDR          0x50E80000U

/* SRAM of the kernel (dma-pool and trap-sram in esp32s31.dtsi), not heap. */
#define LINUX_SRAM_ADDR             0x2F040000U
#define LINUX_SRAM_SIZE             0x00010000U

/* The last word of the pool: hart 0 finds OpenSBI's warm entry here. */
#define SMP_HANDOFF_ADDR            (LINUX_SRAM_ADDR + LINUX_SRAM_SIZE - 0x100U)
#define SMP_HANDOFF_MAGIC           0x534D5031U     /* "SMP1" */

#define S31_LINUX_PARTITION_SUBTYPE 0x40

SOC_RESERVE_MEMORY_REGION(LINUX_SRAM_ADDR,
                          LINUX_SRAM_ADDR + LINUX_SRAM_SIZE,
                          linux_dma_pool);

/* One nibble (X bit 0, W bit 1, R bit 2) for REE modes 0 to 2 and for TEE. */
#define APM_REGION_ATTR_ALL_RWX     0x7777U

/* R/W for secure and non-secure access, no ECC; same bits on all banks. */
#define MSPI_PMS_ATTR_RW \
    (SPI_FMEM_C_PMS0_RD_ATTR | SPI_FMEM_C_PMS0_WR_ATTR | \
     SPI_FMEM_C_PMS0_NONSECURE_RD_ATTR | SPI_FMEM_C_PMS0_NONSECURE_WR_ATTR)

static const char *TAG = "s31-smp-loader";

/* Published by OpenSBI's esp32s31_final_init() on the cold boot hart. */
struct smp_handoff {
    volatile uint32_t magic;
    volatile uint32_t warm_entry;
    volatile uint32_t boot_hartid;
    volatile uint32_t reserved;
};

struct kernel_size_manifest {
    uint32_t magic;
    uint32_t image_size;
    uint32_t image_crc32;
};

struct apm_block {
    uint32_t region0_start;
    uint32_t region0_end;
    uint32_t region0_attr;
    uint32_t region_filter_en;
    uint32_t func_ctrl;
};

static const struct apm_block apm_blocks[] = {
    { CPU_APM_REGION0_ADDR_START_REG, CPU_APM_REGION0_ADDR_END_REG,
      CPU_APM_REGION0_ATTR_REG, CPU_APM_REGION_FILTER_EN_REG,
      CPU_APM_FUNC_CTRL_REG },
    { HP_APM_REGION0_ADDR_START_REG, HP_APM_REGION0_ADDR_END_REG,
      HP_APM_REGION0_ATTR_REG, HP_APM_REGION_FILTER_EN_REG,
      HP_APM_FUNC_CTRL_REG },
    { HP_MEM_APM_REGION0_ADDR_START_REG, HP_MEM_APM_REGION0_ADDR_END_REG,
      HP_MEM_APM_REGION0_ATTR_REG, HP_MEM_APM_REGION_FILTER_EN_REG,
      HP_MEM_APM_FUNC_CTRL_REG },
};

static const uint32_t apm_status_clr_regs[] = {
    HP_APM_M0_STATUS_CLR_REG, HP_APM_M1_STATUS_CLR_REG,
    HP_APM_M2_STATUS_CLR_REG, HP_APM_M3_STATUS_CLR_REG,
    HP_APM_M4_STATUS_CLR_REG, HP_APM_M5_STATUS_CLR_REG,
    HP_APM_M6_STATUS_CLR_REG,
    HP_MEM_APM_M0_STATUS_CLR_REG, HP_MEM_APM_M1_STATUS_CLR_REG,
    HP_MEM_APM_M2_STATUS_CLR_REG, HP_MEM_APM_M3_STATUS_CLR_REG,
    HP_MEM_APM_M4_STATUS_CLR_REG, HP_MEM_APM_M5_STATUS_CLR_REG,
    CPU_APM_M0_STATUS_CLR_REG, CPU_APM_M1_STATUS_CLR_REG,
    CPU_APM_M2_STATUS_CLR_REG, CPU_APM_M3_STATUS_CLR_REG,
};

static void fence_i(void)
{
    __asm__ volatile ("fence.i" ::: "memory");
}

/* The caches are on: the kernel starts from PSRAM with what we wrote. */
static void flush_l1_cache_before_handoff(void)
{
    static portMUX_TYPE lock = portMUX_INITIALIZER_UNLOCKED;

    portENTER_CRITICAL(&lock);
    cache_ll_writeback_all(CACHE_LL_LEVEL_ALL, CACHE_TYPE_DATA, CACHE_LL_ID_ALL);
    cache_ll_invalidate_all(CACHE_LL_LEVEL_ALL, CACHE_TYPE_ALL, CACHE_LL_ID_ALL);
    fence_i();
    portEXIT_CRITICAL(&lock);
}

/* Open each APM: one region, all addresses, RWX for all modes and masters. */
static void open_apm(void)
{
    for (size_t i = 0; i < sizeof(apm_blocks) / sizeof(apm_blocks[0]); i++) {
        const struct apm_block *b = &apm_blocks[i];

        REG_WRITE(b->region0_start, 0);
        REG_WRITE(b->region0_end, 0xFFFFFFFF);
        REG_WRITE(b->region0_attr, APM_REGION_ATTR_ALL_RWX);
        REG_WRITE(b->region_filter_en, 1);
        REG_WRITE(b->func_ctrl, 0xFFFFFFFF);
    }

    /* The four PMS sections of the flash and of the PSRAM controller. */
    for (int i = 0; i < 4; i++) {
        const uint32_t psram_off = DR_REG_PSRAM_MSPI0_BASE - DR_REG_FLASH_SPI0_BASE;

        REG_WRITE(SPI_FMEM_C_PMS0_ATTR_REG + i * 4, MSPI_PMS_ATTR_RW);
        REG_WRITE(SPI_SMEM_C_PMS0_ATTR_REG + i * 4, MSPI_PMS_ATTR_RW);
        REG_WRITE(SPI_FMEM_C_PMS0_ATTR_REG + psram_off + i * 4, MSPI_PMS_ATTR_RW);
        REG_WRITE(SPI_SMEM_C_PMS0_ATTR_REG + psram_off + i * 4, MSPI_PMS_ATTR_RW);
    }

    /* Clear the permission faults that the filters latched while they opened. */
    for (size_t i = 0;
         i < sizeof(apm_status_clr_regs) / sizeof(apm_status_clr_regs[0]); i++) {
        REG_WRITE(apm_status_clr_regs[i], 1);
    }
}

static void disable_watchdog(wdt_inst_t inst)
{
    wdt_hal_context_t ctx;

    wdt_hal_init(&ctx, inst, 0, false);
    wdt_hal_write_protect_disable(&ctx);
    wdt_hal_disable(&ctx);
}

static void disable_watchdogs(void)
{
    disable_watchdog(WDT_MWDT0);
    disable_watchdog(WDT_MWDT1);
    disable_watchdog(WDT_RWDT);
}

/* The stack-spill monitor would trigger on the OpenSBI and kernel stacks. */
static void disable_stack_protector(uint32_t hart)
{
    assist_debug_ll_sp_spill_monitor_disable(hart);
    assist_debug_ll_sp_spill_interrupt_disable(hart);
    assist_debug_ll_sp_spill_set_min(hart, 0);
    assist_debug_ll_sp_spill_set_max(hart, 0xffffffff);
}

/* Reset entry of hart 1: PSRAM for the fetch, then OpenSBI's cold boot. */
static void IRAM_ATTR linux_hart_entry(void)
{
    /* The ROM PMA entry gives hart 1 no write to PSRAM; a lower index wins. */
    PMA_ENTRY_SET_NAPOT(2, PSRAM_BASE, PSRAM_PMA_SIZE,
                        PMA_NAPOT | PMA_EN | PMA_R | PMA_W | PMA_X);

    /* Hart ID in a0, no DTB in a1. */
    __asm__ volatile (
        "li   a0, %0\n\t"
        "li   a1, 0\n\t"
        "li   t0, %1\n\t"
        "jr   t0"
        :: "i"(LINUX_HART), "i"(OPENSBI_LOAD_ADDR)
        : "a0", "a1", "t0");
}

static void start_linux_hart(void)
{
    esp_cpu_unstall(LINUX_HART);
    cpu_utility_ll_enable_clock_and_reset_app_cpu();
    ets_set_appcpu_boot_addr((uint32_t)linux_hart_entry);
}

/* Poll the hand-off word until OpenSBI's cold boot hart publishes it. */
static bool wait_for_opensbi(uint32_t *warm_entry)
{
    const struct smp_handoff *handoff = (const struct smp_handoff *)SMP_HANDOFF_ADDR;

    for (int i = 0; i < 2000; i++) {
        /* A store from the other hart is only visible after we drop the line. */
        cache_ll_invalidate_addr(CACHE_LL_LEVEL_ALL, CACHE_TYPE_DATA,
                                 CACHE_LL_ID_ALL, SMP_HANDOFF_ADDR,
                                 sizeof(struct smp_handoff));
        if (handoff->magic == SMP_HANDOFF_MAGIC) {
            *warm_entry = handoff->warm_entry;
            return true;
        }
        vTaskDelay(pdMS_TO_TICKS(1));
    }
    return false;
}

/*
 * Hart 0's own PMA: the IDF firmware leaves PSRAM read/write but not
 * executable, and OpenSBI's esp32s31_pma_init() only runs on the cold boot
 * hart.  Without an execute-capable PSRAM entry this hart faults on its first
 * fetch from the firmware image and never reaches the warm boot path.  Entry
 * 3 is unused here.
 */
static void prepare_hart0_pma(void)
{
    uint32_t cfg;

    __asm__ volatile ("csrr %0, 0xbc0" : "=r"(cfg));
    ESP_LOGI(TAG, "hart 0 pma before: cfg0=%08" PRIx32, cfg);

    PMA_ENTRY_SET_NAPOT(3, PSRAM_BASE, PSRAM_PMA_SIZE,
                        PMA_NAPOT | PMA_EN | PMA_R | PMA_W | PMA_X);
}

/*
 * Hart 0's last step.  Hart 1 starts from reset with both caches off; this
 * hart runs with them on and its PMP already allows a PSRAM fetch (the loader
 * turns CONFIG_ESP_SYSTEM_MEMPROT off: a locked PMP entry applies to M-mode
 * on this CPU and the default one denies execute on PSRAM).
 */
static void IRAM_ATTR join_opensbi(uint32_t warm_entry)
{
    __asm__ volatile (
        "li   a0, 0\n\t"
        "li   a1, 0\n\t"
        "jr   %0"
        :: "r"(warm_entry)
        : "a0", "a1", "memory");
}

static const esp_partition_t *find_partition(const char *name)
{
    const esp_partition_t *part = esp_partition_find_first(
        ESP_PARTITION_TYPE_DATA, S31_LINUX_PARTITION_SUBTYPE, name);
    if (!part) {
        ESP_LOGE(TAG, "%s partition not found", name);
    }
    return part;
}

/* Copy the start of a partition to PSRAM. */
static bool read_partition(const esp_partition_t *part, uint32_t addr,
                           size_t size)
{
    esp_err_t err = esp_partition_read(part, 0, (void *)addr, size);

    if (err != ESP_OK) {
        ESP_LOGE(TAG, "reading %s partition failed: %s", part->label,
                 esp_err_to_name(err));
    }
    return err == ESP_OK;
}

static bool load_kernel_partition(void)
{
    const esp_partition_t *part = find_partition("linux");
    struct kernel_size_manifest manifest;
    uint64_t memory_size;
    uint32_t image_size;
    size_t psram_size;
    esp_err_t err;
    uint32_t magic2;

    if (!part) {
        return false;
    }

    err = esp_partition_read(part, part->size - sizeof(manifest),
                             &manifest, sizeof(manifest));
    if (err != ESP_OK || manifest.magic != KERNEL_SIZE_MAGIC ||
        manifest.image_size < KERNEL_MAGIC2_OFFSET + sizeof(uint32_t) ||
        manifest.image_size > part->size - sizeof(manifest)) {
        ESP_LOGE(TAG, "invalid kernel size manifest");
        return false;
    }
    image_size = manifest.image_size;

    psram_size = esp_psram_get_size();
    if (KERNEL_LOAD_ADDR + image_size > PSRAM_BASE + psram_size) {
        ESP_LOGE(TAG, "kernel range exceeds PSRAM size 0x%08x",
                 (unsigned)psram_size);
        return false;
    }

    if (!read_partition(part, KERNEL_LOAD_ADDR, image_size)) {
        return false;
    }

    if (esp_rom_crc32_le(0, (const uint8_t *)KERNEL_LOAD_ADDR, image_size) !=
        manifest.image_crc32) {
        ESP_LOGE(TAG, "kernel image CRC mismatch");
        return false;
    }

    magic2 = *(const volatile uint32_t *)(KERNEL_LOAD_ADDR + KERNEL_MAGIC2_OFFSET);
    if (magic2 != KERNEL_MAGIC2) {
        ESP_LOGE(TAG, "kernel image magic 0x%08" PRIx32
                      " != RISC-V image magic 0x%08" PRIx32,
                 magic2, (uint32_t)KERNEL_MAGIC2);
        return false;
    }

    memcpy(&memory_size,
           (const void *)(KERNEL_LOAD_ADDR + KERNEL_IMAGE_SIZE_OFFSET),
           sizeof(memory_size));
    if (memory_size < image_size ||
        KERNEL_LOAD_ADDR + memory_size > FW_PSRAM_HEAP_ADDR) {
        ESP_LOGE(TAG, "invalid kernel memory size 0x%08" PRIx32,
                 (uint32_t)memory_size);
        return false;
    }

    ESP_LOGI(TAG, "kernel copied: flash=0x%08" PRIx32 " file=0x%08" PRIx32
                  " memory=0x%08" PRIx32 " psram=0x%08" PRIx32,
             part->address, image_size, (uint32_t)memory_size,
             (uint32_t)KERNEL_LOAD_ADDR);
    return true;
}

static bool load_opensbi_partition(void)
{
    const esp_partition_t *part = find_partition("opensbi");

    if (!part) {
        return false;
    }

    if (part->size < OPENSBI_LOAD_SIZE) {
        ESP_LOGE(TAG, "opensbi partition size 0x%08" PRIx32
                      " is smaller than the loaded window 0x%08" PRIx32,
                 part->size, (uint32_t)OPENSBI_LOAD_SIZE);
        return false;
    }

    /* fw_jump has no size manifest: a fixed window, OpenSBI clears its BSS. */
    if (!read_partition(part, OPENSBI_LOAD_ADDR, OPENSBI_LOAD_SIZE)) {
        return false;
    }

    ESP_LOGI(TAG, "opensbi copied: flash=0x%08" PRIx32 " size=0x%08" PRIx32
                  " psram=0x%08" PRIx32,
             part->address, (uint32_t)OPENSBI_LOAD_SIZE,
             (uint32_t)OPENSBI_LOAD_ADDR);
    return true;
}

/* A restart at full speed loops and scrolls the error away: wait first. */
static void restart_after_error(void)
{
    ESP_LOGE(TAG, "restart in 5 s");
    vTaskDelay(pdMS_TO_TICKS(5000));
    esp_restart();
}

void app_main(void)
{
    uint32_t warm_entry;

    open_apm();
    disable_watchdogs();
    /* ESP-IDF stops the TRNG after the 2nd stage; the Linux hwrng needs it. */
    bootloader_random_enable();

    if (!esp_psram_is_initialized()) {
        ESP_LOGE(TAG, "PSRAM not initialized");
        restart_after_error();
    }

    if (!load_opensbi_partition() || !load_kernel_partition()) {
        restart_after_error();
    }

    ESP_LOGI(TAG, "handoff: OpenSBI=0x%08" PRIx32 " kernel=0x%08" PRIx32,
             (uint32_t)OPENSBI_LOAD_ADDR, (uint32_t)KERNEL_LOAD_ADDR);

    disable_stack_protector(LINUX_HART);
    flush_l1_cache_before_handoff();

    start_linux_hart();

    if (!wait_for_opensbi(&warm_entry)) {
        ESP_LOGE(TAG, "OpenSBI did not publish the warm entry");
        restart_after_error();
    }

    ESP_LOGI(TAG, "opensbi ready: hart 0 joins at 0x%08" PRIx32,
             warm_entry);

    /* OpenSBI's PMA setup is cold-boot only; this hart needs its own. */
    prepare_hart0_pma();

    /* Linux has the UART now: no more logging from this hart. */
    esp_log_level_set("*", ESP_LOG_ERROR);

    disable_stack_protector(0);
    join_opensbi(warm_entry);

    for (;;) {
    }
}
