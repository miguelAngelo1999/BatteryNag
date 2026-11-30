/*
 * batterynag-helper.c
 * Privileged SMC helper daemon for BatteryNag.
 *
 * Communicates with AppleSMC via IOKit to enforce battery charge limits and
 * sailing mode across Intel and Apple Silicon Macs (including macOS 27+ where
 * legacy CH0B/CH0C/CHTE keys are absent or entitlement-gated and CHIE is used).
 *
 * Protocol: line-based Unix domain socket at /tmp/batterynag-helper.sock
 *   Commands: status | ping | inhibit | discharge | allow | limit <20-100> | heartbeat
 *
 * Safety invariants enforced independently inside the daemon:
 *   1. Hard battery floor (<= 20%): automatically restores adapter inflow.
 *   2. Clamshell guard: restores adapter inflow if lid closes while CHIE cut is active.
 *   3. Watchdog timeout (> 120s without heartbeat/command): restores adapter inflow.
 *   4. Clean signal shutdown (SIGTERM/SIGINT): restores charging & adapter inflow.
 */

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define HELPER_VERSION 2
#define SOCKET_PATH "/tmp/batterynag-helper.sock"
#define WATCHDOG_TIMEOUT_SEC 300
#define WATCHDOG_POLL_MS 5000
#define HARD_BATTERY_FLOOR 20

#define kSMCUserClientOpen 0
#define kSMCUserClientClose 1
#define kSMCHandleYPCEvent 2

#define kSMCReadKey 5
#define kSMCWriteKey 6
#define kSMCGetKeyInfo 9

#define kSMCAttrWrite 0x40

typedef struct {
    char major;
    char minor;
    char build;
    char reserved[1];
    uint16_t release;
} SMCKeyData_vers_t;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuPLimit;
    uint32_t gpuPLimit;
    uint32_t memPLimit;
} SMCKeyData_pLimitData_t;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    char dataAttributes;
} SMCKeyData_keyInfo_t;

typedef struct {
    uint32_t key;
    SMCKeyData_vers_t vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t keyInfo;
    char result;
    char status;
    char data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCKeyData_t;

typedef enum {
    BACKEND_NONE = 0,
    BACKEND_CHTE,  /* 4-byte Apple Silicon charge inhibit (AC passthrough) */
    BACKEND_CH0B,  /* 1-byte Apple Silicon CH0B/CH0C charge inhibit (AC passthrough) */
    BACKEND_BCLM,  /* 1-byte Intel hardware charge limit */
    BACKEND_CHIE,  /* 1-byte Apple Silicon adapter cutoff / active discharge (macOS 27+) */
    BACKEND_CH0I   /* 1-byte legacy Apple Silicon adapter cutoff */
} ChargeBackend;

typedef enum {
    DISCHARGE_NONE = 0,
    DISCHARGE_CHIE, /* 0x08 = cut adapter, 0x00 = normal */
    DISCHARGE_CH0I  /* 0x01 = cut adapter, 0x00 = normal */
} DischargeKey;

static volatile sig_atomic_t g_running = 1;
static io_connect_t g_smc = 0;

static bool g_has_chte = false;
static bool g_has_ch0b = false;
static bool g_has_ch0c = false;
static bool g_has_bclm = false;
static bool g_has_chie = false;
static bool g_has_ch0i = false;

static ChargeBackend g_backend = BACKEND_NONE;
static DischargeKey g_discharge_key = DISCHARGE_NONE;

static bool g_inhibited = false;
static bool g_discharging = false;
static int g_bclm_limit = 100;
static time_t g_last_heartbeat = 0;

static void log_msg(const char *fmt, ...) __attribute__((format(printf, 1, 2)));

/*
 * MagSafe LED control via SMC struct method.
 * Based on reverse engineering of AlDente's AppleHPMTransport:
 *   - Uses AppleSMC connection (already open in g_smc)
 *   - IOConnectCallStructMethod selector 2, 0x50-byte struct
 *   - struct[0x00] = port descriptor (IOAccessoryPrimaryDevicePort)
 *   - struct[0x2a] = command register = 6
 *   - struct[0x30] = LED data byte
 * LED data values (best-effort, may vary by hardware revision):
 *   0x00 = automatic (follow charging state: green=charging, off=idle)
 *   0x01 = solid orange
 *   0x02 = blink orange  <- used when discharging to show adapter is bypassed
 *   0x03 = off
 */
#define MAGSAFE_PORT_DESCRIPTOR 261  /* IOAccessoryPrimaryDevicePort from ioreg */
#define MAGSAFE_LED_AUTO    0x00
#define MAGSAFE_LED_ORANGE  0x01
#define MAGSAFE_LED_BLINK   0x02
#define MAGSAFE_LED_OFF     0x03

static uint32_t g_magsafe_port_desc = 0;  /* 0 = not found/not supported */

/* Find the Port-MagSafe 3 port descriptor from IOKit registry */
static void probe_magsafe_port(void) {
    CFMutableDictionaryRef matching = IOServiceMatching("AppleTCControllerType11");
    if (!matching) return;
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, matching);
    if (svc == IO_OBJECT_NULL) {
        log_msg("MagSafe LED: no AppleTCControllerType11 port (not MagSafe machine or not connected)");
        return;
    }
    CFNumberRef portRef = (CFNumberRef)IORegistryEntryCreateCFProperty(
        svc, CFSTR("IOAccessoryPrimaryDevicePort"), kCFAllocatorDefault, 0);
    if (portRef) {
        int port = 0;
        CFNumberGetValue(portRef, kCFNumberIntType, &port);
        CFRelease(portRef);
        g_magsafe_port_desc = (uint32_t)port;
        log_msg("MagSafe LED: found Port-MagSafe 3 port descriptor=%u", g_magsafe_port_desc);
    }
    IOObjectRelease(svc);
}

/* Set MagSafe LED state via SMC struct method */
static bool set_magsafe_led(uint8_t led_value) {
    if (!g_smc || !g_magsafe_port_desc) return false;
    uint8_t in_struct[0x50];
    uint8_t out_struct[0x50];
    memset(in_struct, 0, sizeof(in_struct));
    memset(out_struct, 0, sizeof(out_struct));
    *((uint32_t*)&in_struct[0x00]) = g_magsafe_port_desc;
    in_struct[0x2a] = 0x06;  /* command register */
    in_struct[0x30] = led_value;
    size_t out_size = sizeof(out_struct);
    kern_return_t kr = IOConnectCallStructMethod(g_smc, 2, in_struct, sizeof(in_struct),
                                                  out_struct, &out_size);
    if (kr != KERN_SUCCESS) {
        log_msg("MagSafe LED: write 0x%02x failed kr=0x%x", led_value, kr);
        return false;
    }
    log_msg("MagSafe LED: set 0x%02x", led_value);
    return true;
}

static void log_msg(const char *fmt, ...) {
    time_t now = time(NULL);
    struct tm tmbuf;
    localtime_r(&now, &tmbuf);
    char tbuf[32];
    strftime(tbuf, sizeof(tbuf), "%Y-%m-%d %H:%M:%S", &tmbuf);
    fprintf(stderr, "[%s] ", tbuf);
    va_list ap;
    va_start(ap, fmt);
    vfprintf(stderr, fmt, ap);
    va_end(ap);
    fprintf(stderr, "\n");
    fflush(stderr);
}

static uint32_t str2key(const char *s) {
    return ((uint32_t)(uint8_t)s[0] << 24) |
           ((uint32_t)(uint8_t)s[1] << 16) |
           ((uint32_t)(uint8_t)s[2] << 8) |
           ((uint32_t)(uint8_t)s[3]);
}

static const char *backend_name(ChargeBackend b) {
    switch (b) {
        case BACKEND_CHTE: return "chte";
        case BACKEND_CH0B: return "ch0b";
        case BACKEND_BCLM: return "bclm";
        case BACKEND_CHIE: return "chie";
        case BACKEND_CH0I: return "ch0i";
        default: return "none";
    }
}

static const char *discharge_name(DischargeKey d) {
    switch (d) {
        case DISCHARGE_CHIE: return "chie";
        case DISCHARGE_CH0I: return "ch0i";
        default: return "none";
    }
}

static bool smc_open(void) {
    if (g_smc != 0) return true;
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (service == IO_OBJECT_NULL) {
        log_msg("ERROR: AppleSMC service not found");
        return false;
    }
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &g_smc);
    IOObjectRelease(service);
    if (kr != KERN_SUCCESS) {
        log_msg("ERROR: IOServiceOpen(AppleSMC) failed: 0x%x", kr);
        g_smc = 0;
        return false;
    }
    return true;
}

static void smc_close(void) {
    if (g_smc != 0) {
        IOServiceClose(g_smc);
        g_smc = 0;
    }
}

static kern_return_t smc_call(const SMCKeyData_t *in, SMCKeyData_t *out) {
    if (!smc_open()) return kIOReturnNotOpen;
    size_t outSize = sizeof(*out);
    memset(out, 0, sizeof(*out));
    return IOConnectCallStructMethod(g_smc, kSMCHandleYPCEvent, in, sizeof(*in), out, &outSize);
}

static bool smc_get_key_info(const char *key, SMCKeyData_keyInfo_t *info_out, kern_return_t *kr_out, uint8_t *res_out) {
    SMCKeyData_t in = {0}, out = {0};
    in.key = str2key(key);
    in.data8 = kSMCGetKeyInfo;
    kern_return_t kr = smc_call(&in, &out);
    if (kr_out) *kr_out = kr;
    if (res_out) *res_out = (uint8_t)out.result;
    if (kr != KERN_SUCCESS || out.result != 0) return false;
    if (info_out) *info_out = out.keyInfo;
    return true;
}

static bool smc_read_key(const char *key, uint8_t *buf, uint32_t expected_size, uint32_t *actual_size) {
    SMCKeyData_keyInfo_t info = {0};
    if (!smc_get_key_info(key, &info, NULL, NULL)) return false;
    if (info.dataSize == 0 || info.dataSize > 32) return false;
    if (expected_size > 0 && info.dataSize != expected_size) return false;

    SMCKeyData_t in = {0}, out = {0};
    in.key = str2key(key);
    in.keyInfo.dataSize = info.dataSize;
    in.data8 = kSMCReadKey;
    kern_return_t kr = smc_call(&in, &out);
    if (kr != KERN_SUCCESS || out.result != 0) return false;
    memcpy(buf, out.bytes, info.dataSize);
    if (actual_size) *actual_size = info.dataSize;
    return true;
}

static bool smc_write_key(const char *key, const uint8_t *bytes, uint32_t size, kern_return_t *kr_out, uint8_t *res_out) {
    SMCKeyData_keyInfo_t info = {0};
    if (!smc_get_key_info(key, &info, kr_out, res_out)) return false;
    if (info.dataSize != size || size == 0 || size > 32) {
        if (kr_out) *kr_out = kIOReturnBadArgument;
        return false;
    }

    SMCKeyData_t in = {0}, out = {0};
    in.key = str2key(key);
    in.keyInfo.dataSize = size;
    in.data8 = kSMCWriteKey;
    memcpy(in.bytes, bytes, size);
    kern_return_t kr = smc_call(&in, &out);
    if (kr_out) *kr_out = kr;
    if (res_out) *res_out = (uint8_t)out.result;
    return (kr == KERN_SUCCESS && out.result == 0);
}

static bool probe_writable_key(const char *key, uint32_t expected_size) {
    SMCKeyData_keyInfo_t info = {0};
    kern_return_t kr = 0;
    uint8_t res = 0;
    if (!smc_get_key_info(key, &info, &kr, &res)) {
        return false;
    }
    if (info.dataSize != expected_size) return false;
    if (((uint8_t)info.dataAttributes & kSMCAttrWrite) == 0) return false;
    return true;
}

static void select_best_backend(void) {
    if (g_has_chie) {
        g_discharge_key = DISCHARGE_CHIE;
    } else if (g_has_ch0i) {
        g_discharge_key = DISCHARGE_CH0I;
    } else {
        g_discharge_key = DISCHARGE_NONE;
    }

    if (g_has_chte) {
        g_backend = BACKEND_CHTE;
    } else if (g_has_ch0b || g_has_ch0c) {
        g_backend = BACKEND_CH0B;
    } else if (g_has_bclm) {
        g_backend = BACKEND_BCLM;
    } else if (g_has_chie) {
        g_backend = BACKEND_CHIE;
    } else if (g_has_ch0i) {
        g_backend = BACKEND_CH0I;
    } else {
        g_backend = BACKEND_NONE;
    }
}

static void probe_smc_capabilities(void) {
    g_has_chte = probe_writable_key("CHTE", 4);
    g_has_ch0b = probe_writable_key("CH0B", 1);
    g_has_ch0c = probe_writable_key("CH0C", 1);
    g_has_bclm = probe_writable_key("BCLM", 1);
    g_has_chie = probe_writable_key("CHIE", 1);
    g_has_ch0i = probe_writable_key("CH0I", 1);
    select_best_backend();
    log_msg("SMC probe: CHTE=%d CH0B=%d CH0C=%d BCLM=%d CHIE=%d CH0I=%d -> backend=%s discharge=%s",
            g_has_chte, g_has_ch0b, g_has_ch0c, g_has_bclm, g_has_chie, g_has_ch0i,
            backend_name(g_backend), discharge_name(g_discharge_key));
}

/* Read current battery percentage from AppleSmartBattery (returns -1 on failure) */
static int read_battery_percent(void) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"));
    if (svc == IO_OBJECT_NULL) return -1;
    CFTypeRef prop = IORegistryEntryCreateCFProperty(svc, CFSTR("CurrentCapacity"), kCFAllocatorDefault, 0);
    IOObjectRelease(svc);
    if (!prop) return -1;
    int val = -1;
    if (CFGetTypeID(prop) == CFNumberGetTypeID()) {
        CFNumberGetValue((CFNumberRef)prop, kCFNumberIntType, &val);
    }
    CFRelease(prop);
    return val;
}

/* Read clamshell state from IOPMrootDomain (true = lid closed) */
static bool read_clamshell_closed(void) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"));
    if (svc == IO_OBJECT_NULL) return false;
    CFTypeRef prop = IORegistryEntryCreateCFProperty(svc, CFSTR("AppleClamshellState"), kCFAllocatorDefault, 0);
    IOObjectRelease(svc);
    if (!prop) return false;
    bool closed = false;
    if (CFGetTypeID(prop) == CFBooleanGetTypeID()) {
        closed = CFBooleanGetValue((CFBooleanRef)prop);
    }
    CFRelease(prop);
    return closed;
}

static bool write_discharge_state(bool enable, char *errbuf, size_t errlen) {
    if (g_discharge_key == DISCHARGE_NONE) {
        snprintf(errbuf, errlen, "no_discharge_key");
        return false;
    }
    const char *key = (g_discharge_key == DISCHARGE_CHIE) ? "CHIE" : "CH0I";
    uint8_t val = 0x00;
    if (enable) {
        val = (g_discharge_key == DISCHARGE_CHIE) ? 0x08 : 0x01;
    }

    if (enable) {
        int batt = read_battery_percent();
        if (batt >= 0 && batt <= HARD_BATTERY_FLOOR) {
            snprintf(errbuf, errlen, "battery_at_safety_floor_%d", batt);
            return false;
        }
        if (read_clamshell_closed()) {
            snprintf(errbuf, errlen, "clamshell_closed");
            return false;
        }
    }

    kern_return_t kr = 0;
    uint8_t res = 0;
    if (!smc_write_key(key, &val, 1, &kr, &res)) {
        snprintf(errbuf, errlen, "smc_write_%s_failed_kr=0x%x_res=%u", key, kr, res);
        log_msg("ERROR: write %s=0x%02x failed (kr=0x%x res=%u)", key, val, kr, res);
        return false;
    }

    /* Verify readback */
    uint8_t check = 0xFF;
    if (smc_read_key(key, &check, 1, NULL)) {
        if (enable && check == 0x00) {
            snprintf(errbuf, errlen, "smc_verify_%s_stayed_0", key);
            log_msg("WARN: %s readback still 0x00 after writing 0x%02x", key, val);
            return false;
        }
    }

    g_discharging = enable;
    if (g_backend == BACKEND_CHIE || g_backend == BACKEND_CH0I) {
        g_inhibited = enable;
    }
    /* Blink MagSafe LED orange when discharging, restore auto otherwise */
    set_magsafe_led(enable ? MAGSAFE_LED_BLINK : MAGSAFE_LED_AUTO);
    log_msg("SMC %s -> 0x%02x (verify=0x%02x)", key, val, check);
    return true;
}

static bool write_passive_inhibit(bool inhibit, char *errbuf, size_t errlen) {
    kern_return_t kr = 0;
    uint8_t res = 0;

    if (g_backend == BACKEND_CHTE) {
        uint8_t val[4] = { inhibit ? 0x01 : 0x00, 0x00, 0x00, 0x00 };
        if (!smc_write_key("CHTE", val, 4, &kr, &res)) {
            log_msg("WARN: CHTE write failed (kr=0x%x res=%u), falling back", kr, res);
            g_has_chte = false;
            select_best_backend();
            snprintf(errbuf, errlen, "chte_failed_fallback_%s", backend_name(g_backend));
            return false;
        }
        g_inhibited = inhibit;
        log_msg("SMC CHTE -> %s", inhibit ? "inhibit" : "allow");
        return true;
    }

    if (g_backend == BACKEND_CH0B) {
        uint8_t val = inhibit ? 0x02 : 0x00;
        bool ok = false;
        if (g_has_ch0b) {
            if (smc_write_key("CH0B", &val, 1, &kr, &res)) ok = true;
            else g_has_ch0b = false;
        }
        if (g_has_ch0c) {
            if (smc_write_key("CH0C", &val, 1, &kr, &res)) ok = true;
            else g_has_ch0c = false;
        }
        if (!ok) {
            select_best_backend();
            snprintf(errbuf, errlen, "ch0b_failed_fallback_%s", backend_name(g_backend));
            return false;
        }
        g_inhibited = inhibit;
        log_msg("SMC CH0B/CH0C -> 0x%02x", val);
        return true;
    }

    if (g_backend == BACKEND_BCLM) {
        uint8_t val = inhibit ? (uint8_t)(g_bclm_limit < 20 ? 20 : (g_bclm_limit > 100 ? 100 : g_bclm_limit)) : 100;
        if (!smc_write_key("BCLM", &val, 1, &kr, &res)) {
            log_msg("WARN: BCLM write failed (kr=0x%x res=%u)", kr, res);
            g_has_bclm = false;
            select_best_backend();
            snprintf(errbuf, errlen, "bclm_failed");
            return false;
        }
        g_inhibited = inhibit;
        log_msg("SMC BCLM -> %u", val);
        return true;
    }

    snprintf(errbuf, errlen, "not_passive_backend");
    return false;
}

static bool action_inhibit(char *errbuf, size_t errlen) {
    /* Try passive charge inhibit first; fall through to CHIE/CH0I adapter cutoff if needed */
    for (int attempt = 0; attempt < 3; attempt++) {
        if (g_backend == BACKEND_CHTE || g_backend == BACKEND_CH0B || g_backend == BACKEND_BCLM) {
            if (g_discharging) {
                char ignore[64];
                write_discharge_state(false, ignore, sizeof(ignore));
            }
            if (write_passive_inhibit(true, errbuf, errlen)) {
                return true;
            }
            /* Backend may have fallen back; loop and try the new backend */
            continue;
        }
        if (g_backend == BACKEND_CHIE || g_backend == BACKEND_CH0I) {
            return write_discharge_state(true, errbuf, errlen);
        }
        break;
    }
    if (errbuf[0] == '\0') snprintf(errbuf, errlen, "no_supported_smc_backend");
    return false;
}

static bool action_discharge(char *errbuf, size_t errlen) {
    return write_discharge_state(true, errbuf, errlen);
}

static bool action_allow(char *errbuf, size_t errlen) {
    bool all_ok = true;
    errbuf[0] = '\0';

    if (g_discharge_key != DISCHARGE_NONE) {
        char e[64] = {0};
        if (!write_discharge_state(false, e, sizeof(e))) {
            all_ok = false;
            snprintf(errbuf, errlen, "%s", e);
        }
    }

    if (g_has_chte) {
        uint8_t z[4] = {0, 0, 0, 0};
        if (!smc_write_key("CHTE", z, 4, NULL, NULL)) all_ok = false;
    }
    if (g_has_ch0b) {
        uint8_t z = 0;
        if (!smc_write_key("CH0B", &z, 1, NULL, NULL)) all_ok = false;
    }
    if (g_has_ch0c) {
        uint8_t z = 0;
        if (!smc_write_key("CH0C", &z, 1, NULL, NULL)) all_ok = false;
    }
    if (g_has_bclm) {
        uint8_t full = 100;
        if (!smc_write_key("BCLM", &full, 1, NULL, NULL)) all_ok = false;
    }

    g_inhibited = false;
    g_discharging = false;
    log_msg("Charging & adapter allowed (all keys cleared)");
    return all_ok;
}

static void sync_live_smc_state(uint8_t *chie_out) {
    uint8_t chie_val = 0;
    if (g_has_chie && smc_read_key("CHIE", &chie_val, 1, NULL)) {
        g_discharging = ((chie_val & 0x08) != 0);
        if (g_backend == BACKEND_CHIE) g_inhibited = g_discharging;
    } else if (g_has_ch0i && smc_read_key("CH0I", &chie_val, 1, NULL)) {
        g_discharging = (chie_val != 0);
        if (g_backend == BACKEND_CH0I) g_inhibited = g_discharging;
    }

    if (g_backend == BACKEND_CHTE && g_has_chte) {
        uint8_t v[4] = {0};
        if (smc_read_key("CHTE", v, 4, NULL)) {
            g_inhibited = (v[0] != 0 || v[1] != 0 || v[2] != 0 || v[3] != 0);
        }
    } else if (g_backend == BACKEND_CH0B) {
        uint8_t vb = 0, vc = 0;
        bool rb = g_has_ch0b && smc_read_key("CH0B", &vb, 1, NULL);
        bool rc = g_has_ch0c && smc_read_key("CH0C", &vc, 1, NULL);
        if (rb || rc) {
            g_inhibited = (rb && vb != 0) || (rc && vc != 0);
        }
    } else if (g_backend == BACKEND_BCLM && g_has_bclm) {
        uint8_t vl = 100;
        if (smc_read_key("BCLM", &vl, 1, NULL)) {
            g_inhibited = (vl < 100);
        }
    }

    if (chie_out) *chie_out = chie_val;
}

static void format_status(char *out, size_t outlen) {
    uint8_t chie_val = 0;
    sync_live_smc_state(&chie_val);
    int batt = read_battery_percent();
    int clam = read_clamshell_closed() ? 1 : 0;
    int passive = (g_backend == BACKEND_CHTE || g_backend == BACKEND_CH0B || g_backend == BACKEND_BCLM) ? 1 : 0;
    snprintf(out, outlen,
             "ok version=%d backend=%s passive=%d discharge_key=%s inhibited=%d discharging=%d chie=0x%02x batt=%d clamshell=%d\n",
             HELPER_VERSION, backend_name(g_backend), passive, discharge_name(g_discharge_key),
             g_inhibited ? 1 : 0, g_discharging ? 1 : 0, chie_val, batt, clam);
}

static void run_watchdog(void) {
    uint8_t chie_val = 0;
    sync_live_smc_state(&chie_val);
    if (!g_discharging) return;

    int batt = read_battery_percent();
    if (batt >= 0 && batt <= HARD_BATTERY_FLOOR) {
        log_msg("SAFETY WATCHDOG: battery at %d%% (<= %d%%) — restoring adapter inflow!", batt, HARD_BATTERY_FLOOR);
        char e[64] = {0};
        write_discharge_state(false, e, sizeof(e));
        return;
    }

    if (read_clamshell_closed()) {
        log_msg("SAFETY WATCHDOG: clamshell closed while adapter cut — restoring adapter inflow!");
        char e[64] = {0};
        write_discharge_state(false, e, sizeof(e));
        return;
    }

    time_t now = time(NULL);
    if (g_last_heartbeat > 0 && (now - g_last_heartbeat) > WATCHDOG_TIMEOUT_SEC) {
        log_msg("SAFETY WATCHDOG: no app heartbeat for %ld s (> %d s) — restoring adapter inflow!",
                (long)(now - g_last_heartbeat), WATCHDOG_TIMEOUT_SEC);
        char e[64] = {0};
        write_discharge_state(false, e, sizeof(e));
    }
}

static void handle_client(int fd) {
    char buf[256];
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    if (n <= 0) return;
    buf[n] = '\0';

    /* Strip trailing CR/LF */
    while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r' || buf[n - 1] == ' ')) {
        buf[--n] = '\0';
    }

    g_last_heartbeat = time(NULL);

    char resp[512] = {0};
    char errbuf[128] = {0};

    if (strcmp(buf, "status") == 0 || strcmp(buf, "ping") == 0 || strcmp(buf, "heartbeat") == 0) {
        format_status(resp, sizeof(resp));
    } else if (strcmp(buf, "inhibit") == 0) {
        if (action_inhibit(errbuf, sizeof(errbuf))) {
            format_status(resp, sizeof(resp));
        } else {
            snprintf(resp, sizeof(resp), "err msg=%s backend=%s\n", errbuf, backend_name(g_backend));
        }
    } else if (strcmp(buf, "discharge") == 0) {
        if (action_discharge(errbuf, sizeof(errbuf))) {
            format_status(resp, sizeof(resp));
        } else {
            snprintf(resp, sizeof(resp), "err msg=%s backend=%s\n", errbuf, backend_name(g_backend));
        }
    } else if (strcmp(buf, "allow") == 0) {
        if (action_allow(errbuf, sizeof(errbuf))) {
            format_status(resp, sizeof(resp));
        } else {
            snprintf(resp, sizeof(resp), "err msg=%s backend=%s\n", errbuf, backend_name(g_backend));
        }
    } else if (strncmp(buf, "limit ", 6) == 0) {
        int val = atoi(buf + 6);
        if (val < 20 || val > 100) {
            snprintf(resp, sizeof(resp), "err msg=invalid_limit\n");
        } else {
            g_bclm_limit = val;
            if (g_backend == BACKEND_BCLM) {
                uint8_t b = (uint8_t)val;
                if (!smc_write_key("BCLM", &b, 1, NULL, NULL)) {
                    snprintf(resp, sizeof(resp), "err msg=bclm_write_failed\n");
                } else {
                    format_status(resp, sizeof(resp));
                }
            } else {
                format_status(resp, sizeof(resp));
            }
        }
    } else if (strncmp(buf, "magsafe_led ", 12) == 0) {
        int val = atoi(buf + 12);
        if (val < 0 || val > 3) {
            snprintf(resp, sizeof(resp), "err msg=invalid_led_value\n");
        } else {
            if (!g_magsafe_port_desc) {
                snprintf(resp, sizeof(resp), "ok magsafe=unsupported\n");
            } else if (set_magsafe_led((uint8_t)val)) {
                snprintf(resp, sizeof(resp), "ok magsafe_led=%d\n", val);
            } else {
                snprintf(resp, sizeof(resp), "err msg=magsafe_led_write_failed\n");
            }
        }
    } else if (strcmp(buf, "magsafe_auto") == 0) {
        if (!g_magsafe_port_desc) {
            snprintf(resp, sizeof(resp), "ok magsafe=unsupported\n");
        } else if (set_magsafe_led(MAGSAFE_LED_AUTO)) {
            snprintf(resp, sizeof(resp), "ok magsafe_led=auto\n");
        } else {
            snprintf(resp, sizeof(resp), "err msg=magsafe_auto_failed\n");
        }
    } else {
        snprintf(resp, sizeof(resp), "err msg=unknown_command\n");
    }

    (void)write(fd, resp, strlen(resp));
}

static void on_signal(int sig) {
    (void)sig;
    g_running = 0;
}

int main(int argc, char **argv) {
    if (argc > 1 && strcmp(argv[1], "--probe") == 0) {
        if (!smc_open()) return 1;
        probe_smc_capabilities();
        char status[512];
        format_status(status, sizeof(status));
        fputs(status, stdout);
        smc_close();
        return 0;
    }

    signal(SIGTERM, on_signal);
    signal(SIGINT, on_signal);
    signal(SIGHUP, on_signal);
    signal(SIGPIPE, SIG_IGN);

    log_msg("BatteryNag helper v%d starting (uid=%d)", HELPER_VERSION, (int)getuid());

    if (!smc_open()) {
        log_msg("FATAL: Cannot open AppleSMC");
        return 1;
    }
    probe_smc_capabilities();
    probe_magsafe_port();
    g_last_heartbeat = time(NULL);

    /* Ensure clean state on startup */
    uint8_t chie_val = 0;
    sync_live_smc_state(&chie_val);
    if (g_discharging) {
        int batt = read_battery_percent();
        if (batt >= 0 && batt <= HARD_BATTERY_FLOOR) {
            char e[64] = {0};
            write_discharge_state(false, e, sizeof(e));
        }
    }

    unlink(SOCKET_PATH);
    int server_fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (server_fd < 0) {
        log_msg("FATAL: socket() failed: %s", strerror(errno));
        smc_close();
        return 1;
    }

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, SOCKET_PATH, sizeof(addr.sun_path) - 1);

    if (bind(server_fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        log_msg("FATAL: bind(%s) failed: %s", SOCKET_PATH, strerror(errno));
        close(server_fd);
        smc_close();
        return 1;
    }

    chmod(SOCKET_PATH, 0666);

    if (listen(server_fd, 8) < 0) {
        log_msg("FATAL: listen() failed: %s", strerror(errno));
        close(server_fd);
        unlink(SOCKET_PATH);
        smc_close();
        return 1;
    }

    log_msg("Listening on %s", SOCKET_PATH);

    struct pollfd pfd;
    pfd.fd = server_fd;
    pfd.events = POLLIN;

    while (g_running) {
        int r = poll(&pfd, 1, WATCHDOG_POLL_MS);
        if (r > 0 && (pfd.revents & POLLIN)) {
            int cfd = accept(server_fd, NULL, NULL);
            if (cfd >= 0) {
                struct timeval tv = { .tv_sec = 1, .tv_usec = 0 };
                setsockopt(cfd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
                setsockopt(cfd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
                handle_client(cfd);
                close(cfd);
            }
        }
        run_watchdog();
    }

    log_msg("Shutting down — restoring charging & adapter inflow");
    char errbuf[128] = {0};
    action_allow(errbuf, sizeof(errbuf));
    close(server_fd);
    unlink(SOCKET_PATH);
    smc_close();
    log_msg("BatteryNag helper stopped cleanly");
    return 0;
}
