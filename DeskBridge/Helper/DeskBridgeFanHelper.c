#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <errno.h>
#include <launch.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define HELPER_VERSION "1"
#define MAX_FANS 16
#define HEARTBEAT_TIMEOUT_SEC 20.0
#define IDLE_EXIT_SEC 30.0
#define FTST_RETRY_COUNT 25
#define FTST_RETRY_SLEEP_US 150000

#define KERNEL_INDEX_SMC 2
#define SMC_CMD_READ_BYTES 5
#define SMC_CMD_WRITE_BYTES 6
#define SMC_CMD_READ_KEYINFO 9

typedef struct {
    uint8_t major;
    uint8_t minor;
    uint8_t build;
    uint8_t reserved;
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
    uint8_t dataAttributes;
    uint8_t pad[3];
} SMCKeyData_keyInfo_t;

typedef struct {
    uint32_t key;
    SMCKeyData_vers_t vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t keyInfo;
    uint8_t result;
    uint8_t status;
    uint8_t data8;
    uint8_t pad;
    uint32_t data32;
    uint8_t bytes[32];
} SMCKeyData_t;

_Static_assert(sizeof(SMCKeyData_t) == 80, "SMCKeyData_t must be 80 bytes");

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t bytes[32];
} SMCValue_t;

static volatile sig_atomic_t g_should_exit = 0;
static io_connect_t g_smc_conn = IO_OBJECT_NULL;
static uint32_t g_manual_mask = 0;
static pid_t g_client_pid = 0;
static double g_last_heartbeat = 0.0;
static double g_last_activity = 0.0;

static void handle_signal(int sig) {
    (void)sig;
    g_should_exit = 1;
}

static double monotonic_seconds(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

static uint32_t fourcc(const char *str) {
    return ((uint32_t)(uint8_t)str[0] << 24)
         | ((uint32_t)(uint8_t)str[1] << 16)
         | ((uint32_t)(uint8_t)str[2] << 8)
         | (uint32_t)(uint8_t)str[3];
}

static uint32_t fourcc_fan(int fan_index, char c2, char c3) {
    char buf[5];
    if (fan_index < 0 || fan_index >= 16) {
        return 0;
    }
    char idx_char = (fan_index < 10) ? (char)('0' + fan_index) : (char)('A' + (fan_index - 10));
    buf[0] = 'F';
    buf[1] = idx_char;
    buf[2] = c2;
    buf[3] = c3;
    buf[4] = '\0';
    return fourcc(buf);
}

static void smc_close(void) {
    if (g_smc_conn != IO_OBJECT_NULL) {
        IOServiceClose(g_smc_conn);
        g_smc_conn = IO_OBJECT_NULL;
    }
}

static bool smc_open(void) {
    if (g_smc_conn != IO_OBJECT_NULL) {
        return true;
    }
    CFMutableDictionaryRef match = IOServiceMatching("AppleSMC");
    if (!match) {
        return false;
    }
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, match);
    if (service == IO_OBJECT_NULL) {
        return false;
    }
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &g_smc_conn);
    IOObjectRelease(service);
    if (kr != KERN_SUCCESS) {
        g_smc_conn = IO_OBJECT_NULL;
        return false;
    }
    return true;
}

static kern_return_t smc_call(SMCKeyData_t *input, SMCKeyData_t *output) {
    if (!smc_open()) {
        return kIOReturnNotOpen;
    }
    size_t out_size = sizeof(SMCKeyData_t);
    memset(output, 0, sizeof(SMCKeyData_t));
    kern_return_t kr = IOConnectCallStructMethod(
        g_smc_conn,
        KERNEL_INDEX_SMC,
        input,
        sizeof(SMCKeyData_t),
        output,
        &out_size
    );
    if (kr != KERN_SUCCESS) {
        smc_close();
    }
    return kr;
}

static bool smc_read_keyinfo(uint32_t key, SMCKeyData_keyInfo_t *info_out) {
    SMCKeyData_t input;
    SMCKeyData_t output;
    memset(&input, 0, sizeof(input));
    input.key = key;
    input.data8 = SMC_CMD_READ_KEYINFO;
    if (smc_call(&input, &output) != KERN_SUCCESS || output.result != 0) {
        return false;
    }
    *info_out = output.keyInfo;
    return true;
}

static bool smc_read_value(uint32_t key, SMCValue_t *val_out) {
    SMCKeyData_keyInfo_t info;
    if (!smc_read_keyinfo(key, &info)) {
        return false;
    }
    if (info.dataSize == 0 || info.dataSize > 32) {
        return false;
    }
    SMCKeyData_t input;
    SMCKeyData_t output;
    memset(&input, 0, sizeof(input));
    input.key = key;
    input.keyInfo.dataSize = info.dataSize;
    input.data8 = SMC_CMD_READ_BYTES;
    if (smc_call(&input, &output) != KERN_SUCCESS || output.result != 0) {
        return false;
    }
    memset(val_out, 0, sizeof(*val_out));
    val_out->dataSize = info.dataSize;
    val_out->dataType = info.dataType;
    memcpy(val_out->bytes, output.bytes, info.dataSize);
    return true;
}

static bool smc_write_bytes(uint32_t key, uint32_t data_size, uint32_t data_type, const uint8_t *bytes) {
    if (data_size == 0 || data_size > 32) {
        return false;
    }
    SMCKeyData_t input;
    SMCKeyData_t output;
    memset(&input, 0, sizeof(input));
    input.key = key;
    input.keyInfo.dataSize = data_size;
    input.keyInfo.dataType = data_type;
    input.data8 = SMC_CMD_WRITE_BYTES;
    memcpy(input.bytes, bytes, data_size);
    if (smc_call(&input, &output) != KERN_SUCCESS || output.result != 0) {
        return false;
    }
    return true;
}

static bool smc_decode_double(const SMCValue_t *val, double *out_num) {
    const uint32_t flt_type = fourcc("flt ");
    const uint32_t fpe2_type = fourcc("fpe2");
    const uint32_t ui8_type = fourcc("ui8 ");
    const uint32_t ui16_type = fourcc("ui16");
    if (val->dataType == flt_type && val->dataSize >= 4) {
        float f = 0.0f;
        memcpy(&f, val->bytes, sizeof(float));
        if (!isfinite(f)) {
            return false;
        }
        *out_num = (double)f;
        return true;
    }
    if (val->dataType == fpe2_type && val->dataSize >= 2) {
        uint16_t raw = ((uint16_t)val->bytes[0] << 8) | (uint16_t)val->bytes[1];
        *out_num = (double)raw / 4.0;
        return true;
    }
    if (val->dataType == ui8_type && val->dataSize >= 1) {
        *out_num = (double)val->bytes[0];
        return true;
    }
    if (val->dataType == ui16_type && val->dataSize >= 2) {
        uint16_t raw = ((uint16_t)val->bytes[0] << 8) | (uint16_t)val->bytes[1];
        *out_num = (double)raw;
        return true;
    }
    return false;
}

static bool smc_write_rpm_for_key(uint32_t key, double rpm) {
    SMCKeyData_keyInfo_t info;
    if (!smc_read_keyinfo(key, &info)) {
        return false;
    }
    uint8_t buf[32];
    memset(buf, 0, sizeof(buf));
    if (info.dataType == fourcc("flt ") && info.dataSize >= 4) {
        float f = (float)rpm;
        memcpy(buf, &f, sizeof(float));
        return smc_write_bytes(key, info.dataSize, info.dataType, buf);
    }
    if (info.dataType == fourcc("fpe2") && info.dataSize >= 2) {
        long scaled = lround(rpm * 4.0);
        if (scaled < 0) scaled = 0;
        if (scaled > 65535) scaled = 65535;
        uint16_t raw = (uint16_t)scaled;
        buf[0] = (uint8_t)((raw >> 8) & 0xff);
        buf[1] = (uint8_t)(raw & 0xff);
        return smc_write_bytes(key, info.dataSize, info.dataType, buf);
    }
    return false;
}

static bool smc_write_uint_key(uint32_t key, uint16_t value) {
    SMCKeyData_keyInfo_t info;
    if (!smc_read_keyinfo(key, &info)) {
        return false;
    }
    uint8_t buf[32];
    memset(buf, 0, sizeof(buf));
    if (info.dataSize == 1) {
        buf[0] = (uint8_t)(value & 0xff);
        return smc_write_bytes(key, 1, info.dataType, buf);
    }
    if (info.dataSize == 2) {
        buf[0] = (uint8_t)((value >> 8) & 0xff);
        buf[1] = (uint8_t)(value & 0xff);
        return smc_write_bytes(key, 2, info.dataType, buf);
    }
    return false;
}

static int smc_fan_count(void) {
    SMCValue_t val;
    double n = 0;
    if (!smc_read_value(fourcc("FNum"), &val) || !smc_decode_double(&val, &n)) {
        return 0;
    }
    int count = (int)llround(n);
    if (count < 0) count = 0;
    if (count > MAX_FANS) count = MAX_FANS;
    return count;
}

static bool smc_key_exists(uint32_t key) {
    SMCKeyData_keyInfo_t info;
    return smc_read_keyinfo(key, &info);
}

static bool smc_read_fan_mode(int fan_index, int *mode_out) {
    SMCValue_t val;
    double n = 0;
    if (!smc_read_value(fourcc_fan(fan_index, 'M', 'd'), &val) || !smc_decode_double(&val, &n)) {
        return false;
    }
    *mode_out = (int)llround(n);
    return true;
}

static bool smc_set_fan_manual_apple_silicon(int fan_index) {
    uint32_t md_key = fourcc_fan(fan_index, 'M', 'd');
    if (!smc_key_exists(md_key)) {
        return false;
    }

    int cur_mode = 0;
    if (smc_read_fan_mode(fan_index, &cur_mode) && cur_mode == 1) {
        return true;
    }

    if (smc_write_uint_key(md_key, 1)) {
        if (smc_read_fan_mode(fan_index, &cur_mode) && cur_mode == 1) {
            return true;
        }
    }

    // Apple Silicon M3/M4+ 需要通过 Ftst=1 请求 thermalmonitord 让出控制权
    uint32_t ftst_key = fourcc("Ftst");
    if (smc_key_exists(ftst_key)) {
        (void)smc_write_uint_key(ftst_key, 1);
        for (int i = 0; i < FTST_RETRY_COUNT; i++) {
            (void)smc_write_uint_key(md_key, 1);
            if (smc_read_fan_mode(fan_index, &cur_mode) && cur_mode == 1) {
                return true;
            }
            usleep(FTST_RETRY_SLEEP_US);
        }
    }
    return false;
}

static bool smc_set_fan_manual_legacy(int fan_index) {
    uint32_t fs_key = fourcc("FS! ");
    SMCValue_t val;
    double mask_val = 0;
    if (!smc_read_value(fs_key, &val) || !smc_decode_double(&val, &mask_val)) {
        return false;
    }
    uint16_t mask = (uint16_t)llround(mask_val);
    mask |= (uint16_t)(1U << fan_index);
    return smc_write_uint_key(fs_key, mask);
}

static bool handle_set_fan(int fan_index, double requested_rpm, pid_t client_pid, char *err_buf, size_t err_cap) {
    int count = smc_fan_count();
    if (fan_index < 0 || fan_index >= count) {
        snprintf(err_buf, err_cap, "ERR invalid_fan_index");
        return false;
    }

    SMCValue_t min_val, max_val;
    double min_rpm = 0.0, max_rpm = 0.0;
    if (!smc_read_value(fourcc_fan(fan_index, 'M', 'n'), &min_val) ||
        !smc_decode_double(&min_val, &min_rpm) ||
        !smc_read_value(fourcc_fan(fan_index, 'M', 'x'), &max_val) ||
        !smc_decode_double(&max_val, &max_rpm)) {
        snprintf(err_buf, err_cap, "ERR read_bounds_failed");
        return false;
    }

    if (max_rpm < min_rpm) {
        max_rpm = min_rpm;
    }
    double clamped = requested_rpm;
    if (!isfinite(clamped) || clamped < min_rpm) clamped = min_rpm;
    if (clamped > max_rpm) clamped = max_rpm;

    bool mode_ok = false;
    if (smc_key_exists(fourcc_fan(fan_index, 'M', 'd'))) {
        mode_ok = smc_set_fan_manual_apple_silicon(fan_index);
    } else if (smc_key_exists(fourcc("FS! "))) {
        mode_ok = smc_set_fan_manual_legacy(fan_index);
    }

    if (!mode_ok) {
        snprintf(err_buf, err_cap, "ERR manual_mode_rejected");
        return false;
    }

    if (!smc_write_rpm_for_key(fourcc_fan(fan_index, 'T', 'g'), clamped)) {
        snprintf(err_buf, err_cap, "ERR write_target_failed");
        return false;
    }

    g_manual_mask |= (1U << fan_index);
    if (client_pid > 1) {
        g_client_pid = client_pid;
    }
    g_last_heartbeat = monotonic_seconds();
    return true;
}

static bool handle_auto_fan(int fan_index) {
    int count = smc_fan_count();
    if (fan_index < 0 || fan_index >= count) {
        return false;
    }

    bool ok = true;
    uint32_t md_key = fourcc_fan(fan_index, 'M', 'd');
    if (smc_key_exists(md_key)) {
        if (!smc_write_uint_key(md_key, 0)) {
            ok = false;
        }
    } else if (smc_key_exists(fourcc("FS! "))) {
        SMCValue_t val;
        double mask_val = 0;
        if (smc_read_value(fourcc("FS! "), &val) && smc_decode_double(&val, &mask_val)) {
            uint16_t mask = (uint16_t)llround(mask_val);
            mask &= (uint16_t)(~(1U << fan_index));
            if (!smc_write_uint_key(fourcc("FS! "), mask)) {
                ok = false;
            }
        }
    }

    g_manual_mask &= ~(1U << fan_index);
    if (g_manual_mask == 0 && smc_key_exists(fourcc("Ftst"))) {
        (void)smc_write_uint_key(fourcc("Ftst"), 0);
    }
    return ok;
}

static bool handle_auto_all(void) {
    int count = smc_fan_count();
    bool ok = true;
    for (int i = 0; i < count; i++) {
        if (!handle_auto_fan(i)) {
            ok = false;
        }
    }
    if (smc_key_exists(fourcc("FS! "))) {
        (void)smc_write_uint_key(fourcc("FS! "), 0);
    }
    if (smc_key_exists(fourcc("Ftst"))) {
        (void)smc_write_uint_key(fourcc("Ftst"), 0);
    }
    g_manual_mask = 0;
    g_client_pid = 0;
    return ok;
}

static void process_line(const char *line, char *reply, size_t reply_cap) {
    g_last_activity = monotonic_seconds();

    if (strcmp(line, "VERSION") == 0) {
        snprintf(reply, reply_cap, "OK %s\n", HELPER_VERSION);
        return;
    }

    if (strcmp(line, "AUTO_ALL") == 0) {
        if (handle_auto_all()) {
            snprintf(reply, reply_cap, "OK\n");
        } else {
            snprintf(reply, reply_cap, "ERR auto_all_failed\n");
        }
        return;
    }

    int fan_index = -1;
    double rpm = 0.0;
    long pid_val = 0;

    if (sscanf(line, "SET %d %lf %ld", &fan_index, &rpm, &pid_val) == 3) {
        char err[128];
        if (handle_set_fan(fan_index, rpm, (pid_t)pid_val, err, sizeof(err))) {
            snprintf(reply, reply_cap, "OK\n");
        } else {
            snprintf(reply, reply_cap, "%s\n", err);
        }
        return;
    }

    if (sscanf(line, "AUTO %d", &fan_index) == 1) {
        if (handle_auto_fan(fan_index)) {
            snprintf(reply, reply_cap, "OK\n");
        } else {
            snprintf(reply, reply_cap, "ERR auto_failed\n");
        }
        return;
    }

    if (sscanf(line, "HEARTBEAT %ld", &pid_val) == 1) {
        if (pid_val > 1) {
            g_client_pid = (pid_t)pid_val;
        }
        g_last_heartbeat = monotonic_seconds();
        snprintf(reply, reply_cap, "OK\n");
        return;
    }

    snprintf(reply, reply_cap, "ERR unknown_command\n");
}

static void serve_client(int client_fd) {
    char buf[512];
    ssize_t n = read(client_fd, buf, sizeof(buf) - 1);
    if (n <= 0) {
        close(client_fd);
        return;
    }
    buf[n] = '\0';
    // 截断至首个换行符
    char *nl = strpbrk(buf, "\r\n");
    if (nl) {
        *nl = '\0';
    }

    char reply[256];
    process_line(buf, reply, sizeof(reply));
    (void)write(client_fd, reply, strlen(reply));
    close(client_fd);
}

static bool is_client_alive(pid_t pid) {
    if (pid <= 1) {
        return true;
    }
    if (kill(pid, 0) == 0) {
        return true;
    }
    return errno != ESRCH;
}

int main(void) {
    signal(SIGPIPE, SIG_IGN);
    signal(SIGTERM, handle_signal);
    signal(SIGINT, handle_signal);

    int *fds = NULL;
    size_t fd_count = 0;
    int err = launch_activate_socket("Listeners", &fds, &fd_count);
    if (err != 0 || fd_count == 0 || !fds) {
        fprintf(stderr, "launch_activate_socket failed: %d\n", err);
        return 1;
    }

    int listen_fd = fds[0];
    free(fds);

    g_last_activity = monotonic_seconds();
    g_last_heartbeat = g_last_activity;

    while (!g_should_exit) {
        struct pollfd pfd;
        pfd.fd = listen_fd;
        pfd.events = POLLIN;
        pfd.revents = 0;

        int pr = poll(&pfd, 1, 2000);
        if (pr > 0 && (pfd.revents & POLLIN)) {
            int client_fd = accept(listen_fd, NULL, NULL);
            if (client_fd >= 0) {
                serve_client(client_fd);
            }
        }

        double now = monotonic_seconds();
        if (g_manual_mask != 0) {
            bool timed_out = (now - g_last_heartbeat) > HEARTBEAT_TIMEOUT_SEC;
            bool dead_client = !is_client_alive(g_client_pid);
            if (timed_out || dead_client) {
                (void)handle_auto_all();
                g_last_activity = now;
            }
        } else if ((now - g_last_activity) > IDLE_EXIT_SEC) {
            break;
        }
    }

    if (g_manual_mask != 0) {
        (void)handle_auto_all();
    }
    smc_close();
    return 0;
}
