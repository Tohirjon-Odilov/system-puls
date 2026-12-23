#include "CPulsDarwin.h"

#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <sys/sysctl.h>
#include <sys/resource.h>
#include <sys/proc_info.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/route.h>
#include <libproc.h>
#include <mach/mach.h>
#include <mach/mach_host.h>
#include <mach/mach_time.h>
#include <mach/processor_info.h>
#include <CoreAudio/CoreAudio.h>
#include <IOKit/IOKitLib.h>

// ---- AppleSMC harorat o'qish (Intel va Apple Silicon) ----

#define SMC_KERNEL_INDEX 2
#define SMC_CMD_READ_BYTES 5
#define SMC_CMD_READ_KEYINFO 9

typedef struct {
    char major;
    char minor;
    char build;
    char reserved[1];
    uint16_t release;
} PulsSMCVers;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuPLimit;
    uint32_t gpuPLimit;
    uint32_t memPLimit;
} PulsSMCPLimit;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    char dataAttributes;
} PulsSMCKeyInfo;

typedef struct {
    uint32_t key;
    PulsSMCVers vers;
    PulsSMCPLimit pLimitData;
    PulsSMCKeyInfo keyInfo;
    char result;
    char status;
    char data8;
    uint32_t data32;
    uint8_t bytes[32];
} PulsSMCKeyData;

static uint32_t fourcc(const char *s) {
    return ((uint32_t)(uint8_t)s[0] << 24) |
           ((uint32_t)(uint8_t)s[1] << 16) |
           ((uint32_t)(uint8_t)s[2] << 8) |
           (uint32_t)(uint8_t)s[3];
}

static bool smc_read_key(io_connect_t conn, const char *keyStr, double *outTemp) {
    PulsSMCKeyData inData;
    PulsSMCKeyData outData;
    memset(&inData, 0, sizeof(inData));
    memset(&outData, 0, sizeof(outData));

    inData.key = fourcc(keyStr);
    inData.data8 = SMC_CMD_READ_KEYINFO;
    size_t outSize = sizeof(outData);
    kern_return_t kr = IOConnectCallStructMethod(
        conn, SMC_KERNEL_INDEX, &inData, sizeof(inData), &outData, &outSize);
    if (kr != KERN_SUCCESS || outData.result != 0 || outData.keyInfo.dataSize == 0) {
        return false;
    }

    uint32_t dataType = outData.keyInfo.dataType;
    uint32_t dataSize = outData.keyInfo.dataSize;
    if (dataSize > sizeof(outData.bytes)) {
        return false;
    }

    memset(&inData, 0, sizeof(inData));
    inData.key = fourcc(keyStr);
    inData.keyInfo.dataSize = dataSize;
    inData.data8 = SMC_CMD_READ_BYTES;
    memset(&outData, 0, sizeof(outData));
    outSize = sizeof(outData);

    kr = IOConnectCallStructMethod(
        conn, SMC_KERNEL_INDEX, &inData, sizeof(inData), &outData, &outSize);
    if (kr != KERN_SUCCESS || outData.result != 0) {
        return false;
    }

    double val = -1.0;
    if (dataType == fourcc("sp78") && dataSize >= 2) {
        int16_t raw = (int16_t)(((uint16_t)outData.bytes[0] << 8) | outData.bytes[1]);
        val = (double)raw / 256.0;
    } else if (dataType == fourcc("flt ") && dataSize >= 4) {
        float f = 0.0f;
        memcpy(&f, outData.bytes, sizeof(float));
        val = (double)f;
    }

    if (val >= 10.0 && val <= 130.0) {
        *outTemp = val;
        return true;
    }
    return false;
}

static double read_cpu_temp(void) {
    static io_connect_t conn = 0;
    static bool triedOpen = false;

    if (!triedOpen) {
        triedOpen = true;
        io_service_t service = IOServiceGetMatchingService(
            kIOMainPortDefault, IOServiceMatching("AppleSMC"));
        if (service != 0) {
            IOServiceOpen(service, mach_task_self(), 0, &conn);
            IOObjectRelease(service);
        }
    }
    if (conn == 0) {
        return -1.0;
    }

    static const char *keys[] = {
        "Tp09", "Tp0T", "Tp01", "Tp05", "TC0P", "TC0E", "TC0D", "TC0F"
    };
    double sum = 0.0;
    int found = 0;
    for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); i++) {
        double t = -1.0;
        if (smc_read_key(conn, keys[i], &t)) {
            sum += t;
            found++;
            if (found >= 2) {
                break;
            }
        }
    }
    return found > 0 ? (sum / (double)found) : -1.0;
}

// ---- Tarmoq (64-bit bayt hisoblagichlari, faqat en0/en1/... haqiqiy qurilmalar) ----

static void read_network_bytes(uint64_t *outRx, uint64_t *outTx) {
    *outRx = 0;
    *outTx = 0;
    int mib[6] = {CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0};
    size_t len = 0;
    if (sysctl(mib, 6, NULL, &len, NULL, 0) != 0 || len == 0) {
        return;
    }
    char *buf = (char *)malloc(len);
    if (!buf) {
        return;
    }
    if (sysctl(mib, 6, buf, &len, NULL, 0) == 0) {
        char *end = buf + len;
        for (char *next = buf; next < end;) {
            struct if_msghdr *ifm = (struct if_msghdr *)next;
            if (ifm->ifm_msglen == 0) {
                break;
            }
            next += ifm->ifm_msglen;
            if (ifm->ifm_type != RTM_IFINFO2) {
                continue;
            }
            struct if_msghdr2 *ifm2 = (struct if_msghdr2 *)ifm;
            if (!(ifm2->ifm_flags & IFF_UP) || (ifm2->ifm_flags & IFF_LOOPBACK)) {
                continue;
            }
            struct sockaddr_dl *sdl = (struct sockaddr_dl *)(ifm2 + 1);
            // macOS'da haqiqiy Wi-Fi/Ethernet qurilmalar `en0`, `en1`, ... deb nomlanadi
            // (`utun*` VPN, `awdl*` AirDrop, `llw*`, `bridge*` kabi virtual tarmoqlar kirmaydi).
            if (sdl->sdl_nlen >= 3 &&
                sdl->sdl_data[0] == 'e' &&
                sdl->sdl_data[1] == 'n' &&
                sdl->sdl_data[2] >= '0' &&
                sdl->sdl_data[2] <= '9') {
                *outRx += ifm2->ifm_data.ifi_ibytes;
                *outTx += ifm2->ifm_data.ifi_obytes;
            }
        }
    }
    free(buf);
}

void puls_read_metrics(PulsRawMetrics *out) {
    if (!out) {
        return;
    }
    memset(out, 0, sizeof(*out));
    out->temp_celsius = -1.0;

    // 1. CPU
    natural_t cpuCount = 0;
    processor_info_array_t infoArray = NULL;
    mach_msg_type_number_t infoCount = 0;
    mach_port_t host = mach_host_self();
    if (host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &infoArray, &infoCount) == KERN_SUCCESS &&
        infoArray != NULL) {
        processor_cpu_load_info_t load = (processor_cpu_load_info_t)infoArray;
        uint64_t idle = 0;
        uint64_t total = 0;
        for (natural_t i = 0; i < cpuCount; i++) {
            uint64_t u = (uint64_t)load[i].cpu_ticks[CPU_STATE_USER];
            uint64_t s = (uint64_t)load[i].cpu_ticks[CPU_STATE_SYSTEM];
            uint64_t n = (uint64_t)load[i].cpu_ticks[CPU_STATE_NICE];
            uint64_t id = (uint64_t)load[i].cpu_ticks[CPU_STATE_IDLE];
            idle += id;
            total += u + s + n + id;
        }
        out->cpu_idle = idle;
        out->cpu_total = total;
        vm_deallocate(mach_task_self(), (vm_address_t)infoArray, (vm_size_t)infoCount * sizeof(integer_t));
    }

    // 2. RAM (Activity Monitor bilan bir xil formula: App + Wired + Compressed)
    uint64_t memTotal = 0;
    size_t memLen = sizeof(memTotal);
    sysctlbyname("hw.memsize", &memTotal, &memLen, NULL, 0);

    vm_size_t pageSize = 4096;
    host_page_size(host, &pageSize);

    vm_statistics64_data_t vm;
    memset(&vm, 0, sizeof(vm));
    mach_msg_type_number_t vmCount = HOST_VM_INFO64_COUNT;
    if (host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &vmCount) == KERN_SUCCESS) {
        uint64_t appPages = vm.internal_page_count > vm.purgeable_count
            ? (uint64_t)(vm.internal_page_count - vm.purgeable_count)
            : 0;
        uint64_t used = (appPages + (uint64_t)vm.wire_count + (uint64_t)vm.compressor_page_count) *
                        (uint64_t)pageSize;
        if (used > memTotal) {
            used = memTotal;
        }
        out->mem_total = memTotal;
        out->mem_used = used;
        out->mem_available = memTotal - used;
    }
    mach_port_deallocate(mach_task_self(), host);

    // 3. Swap
    struct xsw_usage swap;
    memset(&swap, 0, sizeof(swap));
    size_t swapLen = sizeof(swap);
    if (sysctlbyname("vm.swapusage", &swap, &swapLen, NULL, 0) == 0) {
        out->swap_total = swap.xsu_total;
        out->swap_used = swap.xsu_used;
    }

    // 4. Xotira bosimi (macOS memory pressure -> PSI muqobili)
    int pressure = 1;
    size_t pLen = sizeof(pressure);
    if (sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &pLen, NULL, 0) == 0) {
        if (pressure >= 4) {
            out->psi = 15.0; // CRITICAL
        } else if (pressure >= 2) {
            out->psi = 6.0;  // WARN (Trigger.isHigh psi >= 5 shartini yoqadi)
        }
    }

    // 5. Tarmoq va harorat
    read_network_bytes(&out->net_rx, &out->net_tx);
    out->temp_celsius = read_cpu_temp();
}

// ---- Jarayonlar ro'yxati ----

static uint64_t mach_to_centisec(uint64_t machTicks, mach_timebase_info_data_t tb) {
    if (tb.denom == 0) {
        return 0;
    }
    uint64_t ns = (machTicks / tb.denom) * tb.numer + ((machTicks % tb.denom) * tb.numer) / tb.denom;
    return ns / 10000000ULL; // 10 ms = 1/100 s (CLK_TCK = 100)
}

int32_t puls_read_procs(PulsRawProc **out_procs) {
    if (!out_procs) {
        return 0;
    }
    *out_procs = NULL;

    static mach_timebase_info_data_t tb = {0, 0};
    if (tb.denom == 0) {
        mach_timebase_info(&tb);
    }

    int est = proc_listallpids(NULL, 0);
    if (est <= 0) {
        return 0;
    }
    int cap = est * 2 + 64;
    pid_t *pids = (pid_t *)malloc((size_t)cap * sizeof(pid_t));
    if (!pids) {
        return 0;
    }

    int n = proc_listallpids(pids, cap * (int)sizeof(pid_t));
    if (n <= 0) {
        free(pids);
        return 0;
    }
    if (n > cap) {
        n = cap;
    }

    PulsRawProc *list = (PulsRawProc *)calloc((size_t)n, sizeof(PulsRawProc));
    if (!list) {
        free(pids);
        return 0;
    }

    int32_t written = 0;
    for (int i = 0; i < n; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) {
            continue;
        }
        struct proc_bsdinfo bsd;
        if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, PROC_PIDTBSDINFO_SIZE) != PROC_PIDTBSDINFO_SIZE) {
            continue;
        }

        PulsRawProc item;
        item.pid = (int32_t)pid;
        item.ppid = (int32_t)bsd.pbi_ppid;
        item.start_sec = bsd.pbi_start_tvsec;
        item.ticks = 0;
        item.phys_bytes = 0;

        struct rusage_info_v2 ri;
        if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&ri) == 0) {
            item.phys_bytes = ri.ri_phys_footprint;
            item.ticks = mach_to_centisec(ri.ri_user_time + ri.ri_system_time, tb);
        } else {
            struct proc_taskinfo ti;
            if (proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, PROC_PIDTASKINFO_SIZE) == PROC_PIDTASKINFO_SIZE) {
                item.phys_bytes = ti.pti_resident_size;
                item.ticks = mach_to_centisec(ti.pti_total_user + ti.pti_total_system, tb);
            }
        }

        list[written++] = item;
    }

    free(pids);
    *out_procs = list;
    return written;
}

void puls_free_procs(PulsRawProc *procs) {
    free(procs);
}

uint64_t puls_proc_start_sec(int32_t pid) {
    if (pid <= 0) {
        return 0;
    }
    struct proc_bsdinfo bsd;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, PROC_PIDTBSDINFO_SIZE) != PROC_PIDTBSDINFO_SIZE) {
        return 0;
    }
    return bsd.pbi_start_tvsec;
}

// ---- CoreAudio ovoz / mikrofon aniqlash (macOS 14.2+) ----

#define PULS_AUDIO_PROC_LIST 0x70727323u // kAudioHardwarePropertyProcessObjectList ('prs#')
#define PULS_AUDIO_PROC_PID  0x70706964u // kAudioProcessPropertyPID ('ppid')
#define PULS_AUDIO_PROC_RUN  0x7069723fu // kAudioProcessPropertyIsRunning ('pir?')

int32_t puls_read_audio_pids(int32_t **out_pids, bool *out_known) {
    if (out_pids) {
        *out_pids = NULL;
    }
    if (out_known) {
        *out_known = false;
    }
    if (!out_pids || !out_known) {
        return 0;
    }

    AudioObjectPropertyAddress listAddr = {
        PULS_AUDIO_PROC_LIST,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    if (!AudioObjectHasProperty(kAudioObjectSystemObject, &listAddr)) {
        return 0;
    }
    *out_known = true;

    UInt32 dataSize = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &listAddr, 0, NULL, &dataSize) != noErr ||
        dataSize < sizeof(AudioObjectID)) {
        return 0;
    }

    UInt32 count = dataSize / (UInt32)sizeof(AudioObjectID);
    AudioObjectID *objs = (AudioObjectID *)malloc(dataSize);
    if (!objs) {
        return 0;
    }
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &listAddr, 0, NULL, &dataSize, objs) != noErr) {
        free(objs);
        return 0;
    }

    int32_t *active = (int32_t *)malloc((size_t)count * sizeof(int32_t));
    if (!active) {
        free(objs);
        return 0;
    }

    AudioObjectPropertyAddress runAddr = {
        PULS_AUDIO_PROC_RUN,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    AudioObjectPropertyAddress pidAddr = {
        PULS_AUDIO_PROC_PID,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };

    int32_t activeCount = 0;
    for (UInt32 i = 0; i < count; i++) {
        UInt32 running = 0;
        UInt32 runSz = sizeof(running);
        if (AudioObjectGetPropertyData(objs[i], &runAddr, 0, NULL, &runSz, &running) == noErr && running != 0) {
            pid_t pid = 0;
            UInt32 pidSz = sizeof(pid);
            if (AudioObjectGetPropertyData(objs[i], &pidAddr, 0, NULL, &pidSz, &pid) == noErr && pid > 0) {
                active[activeCount++] = (int32_t)pid;
            }
        }
    }

    free(objs);
    *out_pids = active;
    return activeCount;
}

void puls_free_pids(int32_t *pids) {
    free(pids);
}

// ---- Tinglanayotgan (LISTEN) TCP soketlar va jarayon ishchi papkasi (CWD) ----

int32_t puls_read_listening_sockets(PulsRawSocket **out_sockets) {
    if (!out_sockets) {
        return 0;
    }
    *out_sockets = NULL;

    int est = proc_listallpids(NULL, 0);
    if (est <= 0) {
        return 0;
    }
    int pidCap = est * 2 + 64;
    pid_t *pids = (pid_t *)malloc((size_t)pidCap * sizeof(pid_t));
    if (!pids) {
        return 0;
    }
    int nPids = proc_listallpids(pids, pidCap * (int)sizeof(pid_t));
    if (nPids <= 0) {
        free(pids);
        return 0;
    }
    if (nPids > pidCap) {
        nPids = pidCap;
    }

    int32_t cap = 32;
    int32_t count = 0;
    PulsRawSocket *list = (PulsRawSocket *)calloc((size_t)cap, sizeof(PulsRawSocket));
    if (!list) {
        free(pids);
        return 0;
    }

    for (int i = 0; i < nPids; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) {
            continue;
        }
        int fdBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
        if (fdBytes <= 0) {
            continue;
        }
        struct proc_fdinfo *fds = (struct proc_fdinfo *)malloc((size_t)fdBytes);
        if (!fds) {
            continue;
        }
        int actual = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, fdBytes);
        if (actual <= 0) {
            free(fds);
            continue;
        }
        int fdCount = actual / (int)sizeof(struct proc_fdinfo);

        bool metaLoaded = false;
        int32_t ppid = 0;
        uint64_t startSec = 0;
        uint64_t physBytes = 0;
        char comm[64];
        char cwd[1024];
        comm[0] = '\0';
        cwd[0] = '\0';

        for (int j = 0; j < fdCount; j++) {
            if (fds[j].proc_fdtype != PROX_FDTYPE_SOCKET) {
                continue;
            }
            struct socket_fdinfo si;
            int rc = proc_pidfdinfo(pid, fds[j].proc_fd, PROC_PIDFDSOCKETINFO, &si, (int)sizeof(si));
            if (rc < (int)sizeof(si)) {
                continue;
            }
            if (si.psi.soi_kind != SOCKINFO_TCP) {
                continue;
            }
            if (si.psi.soi_proto.pri_tcp.tcpsi_state != TSI_S_LISTEN) {
                continue;
            }
            int port = (int)ntohs((uint16_t)si.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport);
            if (port <= 0 || port > 65535) {
                continue;
            }

            if (!metaLoaded) {
                metaLoaded = true;
                struct proc_bsdinfo bsd;
                if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, PROC_PIDTBSDINFO_SIZE) == PROC_PIDTBSDINFO_SIZE) {
                    ppid = (int32_t)bsd.pbi_ppid;
                    startSec = bsd.pbi_start_tvsec;
                    strncpy(comm, bsd.pbi_name[0] ? bsd.pbi_name : bsd.pbi_comm, sizeof(comm) - 1);
                    comm[sizeof(comm) - 1] = '\0';
                }
                if (comm[0] == '\0') {
                    proc_name(pid, comm, (uint32_t)(sizeof(comm) - 1));
                    comm[sizeof(comm) - 1] = '\0';
                }
                struct rusage_info_v2 ri;
                if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&ri) == 0) {
                    physBytes = ri.ri_phys_footprint;
                }
                struct proc_vnodepathinfo vpi;
                if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vpi, (int)sizeof(vpi)) == (int)sizeof(vpi)) {
                    strncpy(cwd, vpi.pvi_cdir.vip_path, sizeof(cwd) - 1);
                    cwd[sizeof(cwd) - 1] = '\0';
                }
            }

            if (count >= cap) {
                int32_t newCap = cap * 2;
                PulsRawSocket *grown = (PulsRawSocket *)realloc(list, (size_t)newCap * sizeof(PulsRawSocket));
                if (!grown) {
                    break;
                }
                list = grown;
                cap = newCap;
            }

            PulsRawSocket *entry = &list[count++];
            memset(entry, 0, sizeof(*entry));
            entry->port = (int32_t)port;
            entry->pid = (int32_t)pid;
            entry->ppid = ppid;
            entry->start_sec = startSec;
            entry->phys_bytes = physBytes;
            strncpy(entry->comm, comm, sizeof(entry->comm) - 1);
            strncpy(entry->cwd, cwd, sizeof(entry->cwd) - 1);

            uint8_t vflag = si.psi.soi_proto.pri_tcp.tcpsi_ini.insi_vflag;
            if ((vflag & INI_IPV4) != 0) {
                inet_ntop(AF_INET,
                          &si.psi.soi_proto.pri_tcp.tcpsi_ini.insi_laddr.ina_46.i46a_addr4,
                          entry->host,
                          (socklen_t)sizeof(entry->host));
            } else if ((vflag & INI_IPV6) != 0) {
                inet_ntop(AF_INET6,
                          &si.psi.soi_proto.pri_tcp.tcpsi_ini.insi_laddr.ina_6,
                          entry->host,
                          (socklen_t)sizeof(entry->host));
            } else {
                strncpy(entry->host, "0.0.0.0", sizeof(entry->host) - 1);
            }
        }

        free(fds);
    }

    free(pids);
    *out_sockets = list;
    return count;
}

void puls_free_sockets(PulsRawSocket *sockets) {
    free(sockets);
}

