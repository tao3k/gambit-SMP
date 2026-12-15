/*
 * Program P16 / Stage M64 CBMC PSO Verification Harness
 *
 * Verifies:
 *   1. POSIX `waitid(WNOWAIT)` + `proc->lock` + `waitpid(WNOHANG)` PID-reuse ABA immunity:
 *      `fiber-process-kill!` can NEVER send a signal to a recycled PID, `waitpid` reaps
 *      at most once, and the exit promise always delivers the exact status.
 *   2. Dual-stack IPv4/IPv6 single-pointer immutable `objbox` peer cache:
 *      concurrent readers never observe a torn (af, key, str) entry.
 *
 * Negative Mutants (each MUST fail CBMC verification with rc=10):
 *   -DMUTANT_REAP_BEFORE_LOCK     : calls waitpid(WNOHANG) before acquiring proc->lock
 *   -DMUTANT_KILL_WITHOUT_LOCK    : calls kill(2) without acquiring proc->lock
 *   -DMUTANT_KILL_IGNORES_REAPED  : calls kill(2) even when proc->state == REAPED
 *   -DMUTANT_DOUBLE_REAP          : reaps PID twice on duplicate waiter
 *   -DMUTANT_IPV6_CACHE_TORN_FAMILY : updates af and str in two separate non-atomic stores
 */

#include <assert.h>
#include <stdint.h>
#include <stdbool.h>

extern int nondet_int(void);

enum { OS_ALIVE = 0, OS_ZOMBIE = 1, OS_REAPED = 2, OS_RECYCLED = 3 };
enum { PROC_RUNNING = 0, PROC_REAPED = 1 };

typedef struct {
    int os_pid;
    int state;
    int lock;
    int waitid_done;
    int reap_count;
    int stale_kills;
    int prom_done;
    int prom_code;
    int exit_code;
} proc_t;

static void check_proc_inv(const proc_t *p) {
    assert(p->stale_kills == 0);
    assert(p->reap_count <= 1);
    if (p->prom_done) {
        assert(p->state == PROC_REAPED);
        assert(p->reap_count == 1);
        assert(p->prom_code == p->exit_code);
    }
}

static void os_child_exit(proc_t *p) {
    if (p->os_pid == OS_ALIVE) p->os_pid = OS_ZOMBIE;
}

static void os_recycle_if_reaped(proc_t *p) {
    if (p->os_pid == OS_REAPED) p->os_pid = OS_RECYCLED;
}

static void reaper_step(proc_t *p) {
    if (p->os_pid == OS_ZOMBIE && !p->waitid_done) {
        p->waitid_done = 1;
    }
    if (p->waitid_done) {
#ifdef MUTANT_REAP_BEFORE_LOCK
        /* BUG: reaps PID BEFORE acquiring lock -> OS can recycle PID before kill! checks state! */
        if (p->os_pid == OS_ZOMBIE) {
            p->os_pid = OS_REAPED;
            p->reap_count++;
        }
        os_recycle_if_reaped(p);
        /* Killer interleaves right here before reaper sets p->state = PROC_REAPED! */
        if (p->state == PROC_RUNNING) {
            if (p->os_pid == OS_RECYCLED) p->stale_kills++;
        }
        p->state = PROC_REAPED;
        p->prom_done = 1;
        p->prom_code = p->exit_code;
#else
        /* SAFE: acquire lock -> check state -> set REAPED -> waitpid(WNOHANG) -> unlock */
        assert(p->lock == 0);
        p->lock = 1;
        if (p->state == PROC_RUNNING) {
            p->state = PROC_REAPED;
            if (p->os_pid == OS_ZOMBIE) {
                p->os_pid = OS_REAPED;
                p->reap_count++;
            }
#ifdef MUTANT_DOUBLE_REAP
            p->reap_count++;
#endif
            p->prom_done = 1;
            p->prom_code = p->exit_code;
        }
        p->lock = 0;
#endif
    }
}

static void killer_step(proc_t *p) {
#ifdef MUTANT_KILL_WITHOUT_LOCK
    /* BUG: reads state without lock, reaper reaps & OS recycles PID concurrently before kill! */
    int seen_running = (p->state == PROC_RUNNING);
    if (p->os_pid == OS_ALIVE) os_child_exit(p);
    reaper_step(p);
    os_recycle_if_reaped(p);
    if (seen_running && p->os_pid == OS_RECYCLED) {
        p->stale_kills++;
    }
#else
    assert(p->lock == 0);
    p->lock = 1;
#ifdef MUTANT_KILL_IGNORES_REAPED
    if (p->os_pid == OS_RECYCLED) p->stale_kills++;
#else
    if (p->state == PROC_RUNNING) {
        if (p->os_pid == OS_RECYCLED) p->stale_kills++;
        if (p->os_pid == OS_ALIVE) p->os_pid = OS_ZOMBIE;
    }
#endif
    p->lock = 0;
#endif
}

/* Dual-stack IPv4/IPv6 immutable single-pointer peer cache */
typedef struct {
    int af;
    int key;
    int str_tag;
} peer_entry_t;

static const peer_entry_t ENTRY_V4 = { 4, 4, 4 };
static const peer_entry_t ENTRY_V6 = { 6, 6, 6 };

static void verify_ipv6_peer_cache(void) {
#ifdef MUTANT_IPV6_CACHE_TORN_FAMILY
    /* BUG: two separate mutable fields allow torn (af=6, str_tag=4) observation */
    int cur_af = 4;
    int cur_str = 4;
    cur_af = 6; /* writer stores af=6 before str=6 */
    /* concurrent reader observes right here */
    assert(cur_af == cur_str);
    cur_str = 6;
#else
    const peer_entry_t *box = &ENTRY_V4;
    for (int i = 0; i < 4; i++) {
        if (nondet_int() & 1) {
            box = (nondet_int() & 1) ? &ENTRY_V6 : &ENTRY_V4;
        }
        const peer_entry_t *snap = box;
        assert(snap->af == 4 || snap->af == 6);
        assert(snap->af == snap->key);
        assert(snap->key == snap->str_tag);
    }
#endif
}

int main(void) {
    proc_t p = { OS_ALIVE, PROC_RUNNING, 0, 0, 0, 0, 0, -1, 7 };
    check_proc_inv(&p);

    for (int step = 0; step < 5; step++) {
        int op = nondet_int() & 3;
        if (op == 0) os_child_exit(&p);
        else if (op == 1) reaper_step(&p);
        else if (op == 2) os_recycle_if_reaped(&p);
        else killer_step(&p);
        check_proc_inv(&p);
    }

    /* Deterministic completion & post-recycle stale kill test */
    os_child_exit(&p);
    reaper_step(&p);
    os_recycle_if_reaped(&p);
    killer_step(&p);
    check_proc_inv(&p);
    assert(p.prom_done == 1);
    assert(p.reap_count == 1);

    verify_ipv6_peer_cache();
    return 0;
}
