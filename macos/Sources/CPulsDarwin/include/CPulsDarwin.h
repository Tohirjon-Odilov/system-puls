#ifndef CPULS_DARWIN_H
#define CPULS_DARWIN_H

#include <stdbool.h>
#include <stdint.h>
#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint64_t cpu_idle;
    uint64_t cpu_total;
    uint64_t mem_total;
    uint64_t mem_used;
    uint64_t mem_available;
    uint64_t swap_total;
    uint64_t swap_used;
    double psi;          // Xotira bosimi: 0.0 (oddiy), 6.0 (ogohlantirish), 15.0 (og'ir)
    uint64_t net_rx;
    uint64_t net_tx;
    double temp_celsius; // < 0 bo'lsa harorat datchigi topilmadi
} PulsRawMetrics;

typedef struct {
    int32_t pid;
    int32_t ppid;
    uint64_t ticks;      // CPU vaqti: 1/100 soniya birligida (CLK_TCK = 100)
    uint64_t start_sec;  // Jarayon boshlangan vaqt (soniya)
    uint64_t phys_bytes; // Haqiqiy RAM izi (ri_phys_footprint, bayt)
} PulsRawProc;

/// CPU, RAM, swap, xotira bosimi, tarmoq va haroratni bitta chaqiruvda o'qiydi.
void puls_read_metrics(PulsRawMetrics *out);

/// Barcha ishlab turgan jarayonlarni o'qiydi. Qaytgan massivni `puls_free_procs` bilan bo'shating.
int32_t puls_read_procs(PulsRawProc **out_procs);

void puls_free_procs(PulsRawProc *procs);

/// Bitta PID uchun boshlanish vaqtini qaytaradi (jarayon tugagan bo'lsa 0).
uint64_t puls_proc_start_sec(int32_t pid);

/// Hozir ovoz chiqarayotgan yoki mikrofonni ishlatayotgan jarayonlar PID ro'yxati (macOS 14.2+).
/// Qaytgan massivni `puls_free_pids` bilan bo'shating.
int32_t puls_read_audio_pids(int32_t **out_pids, bool *out_known);

void puls_free_pids(int32_t *pids);

typedef struct {
    int32_t port;
    int32_t pid;
    int32_t ppid;
    uint64_t start_sec;
    uint64_t phys_bytes;
    char host[64];
    char comm[64];
    char cwd[1024];
} PulsRawSocket;

/// Tinglanayotgan (LISTEN) barcha TCP soketlarni o'qiydi. Qaytgan massivni `puls_free_sockets` bilan bo'shating.
int32_t puls_read_listening_sockets(PulsRawSocket **out_sockets);

void puls_free_sockets(PulsRawSocket *sockets);

static inline const char *puls_socket_host(const PulsRawSocket *s) { return s->host; }
static inline const char *puls_socket_comm(const PulsRawSocket *s) { return s->comm; }
static inline const char *puls_socket_cwd(const PulsRawSocket *s) { return s->cwd; }

#ifdef __cplusplus
}
#endif

#endif

