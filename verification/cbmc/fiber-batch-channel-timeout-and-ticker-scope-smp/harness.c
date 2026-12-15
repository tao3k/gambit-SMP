/*
 * Stage M44 (Phase C97): CBMC (--mm pso) Concurrent Verification Harness
 *
 * Verifies under weak store-buffer ordering (--mm pso):
 *   S1: `fiber-send-batch-timeout!` partial progress conservation & immediate close error
 *       (-DMUTANT_BATCH_SEND_DROP_PARTIAL, -DMUTANT_BATCH_SEND_IGNORE_CLOSE),
 *   S2: `fiber-recv-batch-timeout!` no premature EOF while buffered items remain
 *       (-DMUTANT_BATCH_RECV_PREMATURE_EOF),
 *   S3: `with-fiber-ticker` lexical cleanup guarantees stopped + tick-ch closed on exit
 *       (-DMUTANT_TICKER_SKIP_STOP_ON_EXIT).
 */

#include <assert.h>
#include <stdbool.h>

extern int nondet_int(void);
extern void __CPROVER_assume(_Bool);
extern void __CPROVER_atomic_begin(void);
extern void __CPROVER_atomic_end(void);
extern void __CPROVER_fence(const char *, const char *, const char *, const char *);

static inline void fence_seq(void) {
    __CPROVER_fence("WWfence", "RRfence", "RWfence", "WRfence");
}
static inline void fence_rel(void) {
    __CPROVER_fence("WWfence", "", "RWfence", "");
}

/* ==== S1: fiber-send-batch-timeout! Partial Progress & Close Guard ==== */
static int ch_cap = 2;
static int ch_len = 0;
static int ch_closed = 0;
static int ch_sent_total = 0;
static int tx_returned = -1;
static int tx_raised_close = 0;

static void verify_send_batch_timeout_conservation(void) {
    int do_close = nondet_int();
    int do_timeout = nondet_int();
    __CPROVER_assume(do_close == 0 || do_close == 1);
    __CPROVER_assume(do_timeout == 0 || do_timeout == 1);

    int off = 0;
    int cnt = 4;

    /* Chunk 1: try-send-batch pushes up to cap=2 */
    __CPROVER_atomic_begin();
    if (!ch_closed && ch_len < ch_cap) {
        int room = ch_cap - ch_len;
        int rem = cnt - off;
        int k = (rem < room) ? rem : room;
        ch_len += k;
        ch_sent_total += k;
        off += k;
    }
    __CPROVER_atomic_end();

    if (do_close) {
        __CPROVER_atomic_begin();
        ch_closed = 1;
        __CPROVER_atomic_end();
    }

    /* Next step: check close vs timeout */
    if (off < cnt) {
        fence_seq();
        if (ch_closed) {
#ifndef MUTANT_BATCH_SEND_IGNORE_CLOSE
            tx_raised_close = 1;
            return;
#endif
        }
        if (do_timeout) {
#ifdef MUTANT_BATCH_SEND_DROP_PARTIAL
            tx_returned = 0; /* Buggy: drops already-sent count */
#else
            tx_returned = off;
#endif
        } else {
            /* Consumer drains 2 slots -> chunk 2 completes batch */
            __CPROVER_atomic_begin();
            ch_len = 0;
            int k2 = cnt - off;
            ch_len += k2;
            ch_sent_total += k2;
            off += k2;
            __CPROVER_atomic_end();
            tx_returned = off;
        }
    }

    if (do_close) {
        assert(tx_raised_close == 1);
    } else {
        assert(tx_returned == ch_sent_total);
        if (do_timeout) {
            assert(tx_returned == 2);
        } else {
            assert(tx_returned == 4);
        }
    }
}

/* ==== S2: fiber-recv-batch-timeout! No Premature EOF ==== */
static int rx_buf_len = 1;
static int rx_closed = 1; /* Closed with 1 buffered item still remaining! */
static int rx_got = 0;
static int rx_eof = 0;

static void verify_recv_batch_timeout_no_premature_eof(void) {
    /* Try batch pop BEFORE checking closed! */
#ifdef MUTANT_BATCH_RECV_PREMATURE_EOF
    if (rx_closed) {
        rx_eof = 1;
    } else if (rx_buf_len > 0) {
        rx_got = rx_buf_len;
        rx_buf_len = 0;
    }
#else
    if (rx_buf_len > 0) {
        rx_got = rx_buf_len;
        rx_buf_len = 0;
    } else if (rx_closed) {
        rx_eof = 1;
    }
#endif
    /* Must drain buffered item first, NEVER return EOF while rx_buf_len > 0! */
    assert(rx_eof == 0 && rx_got == 1 && rx_buf_len == 0);
}

/* ==== S3: with-fiber-ticker Lexical Scope Cleanup & Cap=1 Non-Accumulation ==== */
static int tk_stopped = 0;
static int tk_ch_closed = 0;
static int tk_buf = 0;
static int tk_bg_done = 0;

static void tk_bg_fiber(void) {
    for (int i = 0; i < 2; i++) {
        fence_seq();
        if (tk_stopped) break;
        __CPROVER_atomic_begin();
        if (!tk_ch_closed && tk_buf < 1) {
            tk_buf = 1;
        }
        __CPROVER_atomic_end();
    }
    fence_rel();
    tk_bg_done = 1;
}

static void verify_ticker_scope_stop_and_select(void) {
    int raised = nondet_int();
    __CPROVER_assume(raised == 0 || raised == 1);

    __CPROVER_ASYNC_1: tk_bg_fiber();

    /* Scope exits (normal or via exception): with-finally calls fiber-ticker-stop! */
#ifndef MUTANT_TICKER_SKIP_STOP_ON_EXIT
    __CPROVER_atomic_begin();
    tk_stopped = 1;
    tk_ch_closed = 1;
    __CPROVER_atomic_end();
#endif

    fence_seq();
    assert(tk_buf <= 1);
    assert(tk_stopped == 1);
    assert(tk_ch_closed == 1);
}

int main(void) {
    fence_seq();
    int mode = nondet_int();
    __CPROVER_assume(mode >= 0 && mode <= 2);
    if (mode == 0) {
        verify_send_batch_timeout_conservation();
    } else if (mode == 1) {
        verify_recv_batch_timeout_no_premature_eof();
    } else {
        verify_ticker_scope_stop_and_select();
    }
    return 0;
}
