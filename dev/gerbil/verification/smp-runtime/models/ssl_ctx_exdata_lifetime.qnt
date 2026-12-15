// Parameterized Quint model of OpenSSL 3 libssl pthread_once initialization,
// refcount-bound SSL_CTX ex_data (catrust STACK_OF(X509)) lifetime, child SSL*
// verification under early SSL_CTX release, and error-path cleanup in
// `src/std/net/ssl/libssl.ss`.
//
// Proves:
//   1. pthread_once initialization establishes both ex_data indexes before any
//      SSL_CTX or SSL accesses them (zero cold-start index race).
//   2. Attaching catrust via SSL_CTX_get_ex_new_index(..., ffi_ssl_ctx_free_catrust)
//      ties sk_X509_pop_free to OpenSSL's internal SSL_CTX refcount reaching 0,
//      preventing UAF when a child SSL* outlives Scheme's SSL_CTX foreign handle.
//   3. Zero memory leak on both normal teardown and early ffi_actor_tls_ctx errors.
//   4. Zero double-free across normal release, early failure, and set_ex_data failure.
//   5. Weak-fair progress: every lifecycle reaches clean terminal teardown.

module ssl_ctx_exdata_lifetime {
  const N_WORKERS: int
  const N_CONNS: int

  pure val WORKERS = 1.to(N_WORKERS)
  pure val CONNS = 1.to(N_CONNS)

  var onceState: str                // "uninit" | "running" | "done"
  var onceOwner: int                // 0 or worker id running pthread_once
  var ctxExIdxReady: bool           // ffi_ssl_ctx_catrust_index >= 0
  var sslExIdxReady: bool           // ffi_ssl_gerbil_data_index >= 0

  var ctxState: str                 // "none" | "creating" | "live" | "init_failed" | "freed"
  var ctxRefCount: int              // OpenSSL internal SSL_CTX->references
  var ctxSchemeOwned: bool          // Scheme SSL_CTX* foreign object still holds its ref

  var catrustAlloc: bool            // caroot_cert + sk_X509 allocated
  var catrustAttached: bool         // attached via SSL_CTX_set_ex_data with free_func
  var catrustFreeCount: int         // number of times sk_X509_pop_free ran

  var connState: int -> str         // "idle" | "live" | "verifying" | "freed"
  var connHasCatrust: int -> bool

  // Fault-injection flags (all false in initFixed)
  var bugFreeInCtxRelease: bool
  var bugLeakNoExFree: bool
  var bugLeakEarlyInitError: bool
  var bugUninitIndexRace: bool
  var bugDoubleFreeOnAttachFail: bool

  // Observable safety violation latches
  var uafObserved: bool
  var uninitIndexObserved: bool
  var doubleFreeObserved: bool

  action initWith(
    bFreeInCtxRelease: bool,
    bLeakNoExFree: bool,
    bLeakEarlyInitError: bool,
    bUninitIndexRace: bool,
    bDoubleFreeOnAttachFail: bool
  ): bool = all {
    onceState' = "uninit",
    onceOwner' = 0,
    ctxExIdxReady' = false,
    sslExIdxReady' = false,
    ctxState' = "none",
    ctxRefCount' = 0,
    ctxSchemeOwned' = false,
    catrustAlloc' = false,
    catrustAttached' = false,
    catrustFreeCount' = 0,
    connState' = CONNS.mapBy(_ => "idle"),
    connHasCatrust' = CONNS.mapBy(_ => false),
    bugFreeInCtxRelease' = bFreeInCtxRelease,
    bugLeakNoExFree' = bLeakNoExFree,
    bugLeakEarlyInitError' = bLeakEarlyInitError,
    bugUninitIndexRace' = bUninitIndexRace,
    bugDoubleFreeOnAttachFail' = bDoubleFreeOnAttachFail,
    uafObserved' = false,
    uninitIndexObserved' = false,
    doubleFreeObserved' = false,
  }

  action initFixed = initWith(false, false, false, false, false)

  // Negative control 1: freeing catrust manually inside ffi_release_SSL_CTX
  // while child SSL* connections still hold OpenSSL SSL_CTX references -> UAF!
  action initBug_FreeInCtxRelease = initWith(true, false, false, false, false)

  // Negative control 2: pre-M18 SSL_CTX_set_app_data with no CRYPTO_EX_free -> leak!
  action initBug_LeakNoExFree = initWith(false, true, false, false, false)

  // Negative control 3: pre-M18 early init error forgets to free unattached catrust -> leak!
  action initBug_LeakEarlyInitError = initWith(false, false, true, false, false)

  // Negative control 4: accessing ex_data index before pthread_once finishes -> race!
  action initBug_UninitIndexRace = initWith(false, false, false, true, false)

  // Negative control 5: freeing catrust manually even after attaching ex_data -> double-free!
  action initBug_DoubleFreeOnAttachFail = initWith(false, false, false, false, true)

  // Worker begins pthread_once(&ffi_libssl_init_once, ffi_libssl_init_impl)
  action startOnce(w: int): bool = all {
    onceState == "uninit",
    onceState' = "running",
    onceOwner' = w,
    ctxExIdxReady' = ctxExIdxReady,
    sslExIdxReady' = sslExIdxReady,
    ctxState' = ctxState,
    ctxRefCount' = ctxRefCount,
    ctxSchemeOwned' = ctxSchemeOwned,
    catrustAlloc' = catrustAlloc,
    catrustAttached' = catrustAttached,
    catrustFreeCount' = catrustFreeCount,
    connState' = connState,
    connHasCatrust' = connHasCatrust,
    bugFreeInCtxRelease' = bugFreeInCtxRelease,
    bugLeakNoExFree' = bugLeakNoExFree,
    bugLeakEarlyInitError' = bugLeakEarlyInitError,
    bugUninitIndexRace' = bugUninitIndexRace,
    bugDoubleFreeOnAttachFail' = bugDoubleFreeOnAttachFail,
    uafObserved' = uafObserved,
    uninitIndexObserved' = uninitIndexObserved,
    doubleFreeObserved' = doubleFreeObserved,
  }

  // Worker completes OPENSSL_init_ssl + SSL_get_ex_new_index + SSL_CTX_get_ex_new_index
  action finishOnce(w: int): bool = all {
    onceState == "running",
    onceOwner == w,
    onceState' = "done",
    onceOwner' = 0,
    ctxExIdxReady' = true,
    sslExIdxReady' = true,
    ctxState' = ctxState,
    ctxRefCount' = ctxRefCount,
    ctxSchemeOwned' = ctxSchemeOwned,
    catrustAlloc' = catrustAlloc,
    catrustAttached' = catrustAttached,
    catrustFreeCount' = catrustFreeCount,
    connState' = connState,
    connHasCatrust' = connHasCatrust,
    bugFreeInCtxRelease' = bugFreeInCtxRelease,
    bugLeakNoExFree' = bugLeakNoExFree,
    bugLeakEarlyInitError' = bugLeakEarlyInitError,
    bugUninitIndexRace' = bugUninitIndexRace,
    bugDoubleFreeOnAttachFail' = bugDoubleFreeOnAttachFail,
    uafObserved' = uafObserved,
    uninitIndexObserved' = uninitIndexObserved,
    doubleFreeObserved' = doubleFreeObserved,
  }

  // ffi_actor_tls_ctx allocates SSL_CTX (refcount=1) + caroot_cert + catrust stack
  action beginCreateCtx: bool = {
    val uninitNow = uninitIndexObserved or not(ctxExIdxReady and sslExIdxReady)
    all {
      ctxState == "none",
      bugUninitIndexRace or (onceState == "done"),
      ctxState' = "creating",
      ctxRefCount' = 1,
      ctxSchemeOwned' = true,
      catrustAlloc' = true,
      catrustAttached' = false,
      uninitIndexObserved' = uninitNow,
      onceState' = onceState,
      onceOwner' = onceOwner,
      ctxExIdxReady' = ctxExIdxReady,
      sslExIdxReady' = sslExIdxReady,
      catrustFreeCount' = catrustFreeCount,
      connState' = connState,
      connHasCatrust' = connHasCatrust,
      bugFreeInCtxRelease' = bugFreeInCtxRelease,
      bugLeakNoExFree' = bugLeakNoExFree,
      bugLeakEarlyInitError' = bugLeakEarlyInitError,
      bugUninitIndexRace' = bugUninitIndexRace,
      bugDoubleFreeOnAttachFail' = bugDoubleFreeOnAttachFail,
      uafObserved' = uafObserved,
      doubleFreeObserved' = doubleFreeObserved,
    }
  }

  // Early error during ffi_actor_tls_ctx BEFORE SSL_CTX_set_ex_data succeeds
  action failCreateBeforeAttach: bool = {
    val nextFree = if (bugLeakEarlyInitError) catrustFreeCount else (catrustFreeCount + 1)
    val dblFree = doubleFreeObserved or (nextFree > 1)
    all {
      ctxState == "creating",
      not(catrustAttached),
      ctxState' = "init_failed",
      ctxRefCount' = 0,
      ctxSchemeOwned' = false,
      catrustFreeCount' = nextFree,
      doubleFreeObserved' = dblFree,
      onceState' = onceState,
      onceOwner' = onceOwner,
      ctxExIdxReady' = ctxExIdxReady,
      sslExIdxReady' = sslExIdxReady,
      catrustAlloc' = catrustAlloc,
      catrustAttached' = false,
      connState' = connState,
      connHasCatrust' = connHasCatrust,
      bugFreeInCtxRelease' = bugFreeInCtxRelease,
      bugLeakNoExFree' = bugLeakNoExFree,
      bugLeakEarlyInitError' = bugLeakEarlyInitError,
      bugUninitIndexRace' = bugUninitIndexRace,
      bugDoubleFreeOnAttachFail' = bugDoubleFreeOnAttachFail,
      uafObserved' = uafObserved,
      uninitIndexObserved' = uninitIndexObserved,
    }
  }

  // Attach catrust via SSL_CTX_set_ex_data(ctx, ffi_ssl_ctx_catrust_index, catrust)
  action attachCatrust: bool = {
    val uninitNow = uninitIndexObserved or not(ctxExIdxReady)
    all {
      ctxState == "creating",
      not(catrustAttached),
      uninitIndexObserved' = uninitNow,
      catrustAttached' = true,
      onceState' = onceState,
      onceOwner' = onceOwner,
      ctxExIdxReady' = ctxExIdxReady,
      sslExIdxReady' = sslExIdxReady,
      ctxState' = ctxState,
      ctxRefCount' = ctxRefCount,
      ctxSchemeOwned' = ctxSchemeOwned,
      catrustAlloc' = catrustAlloc,
      catrustFreeCount' = catrustFreeCount,
      connState' = connState,
      connHasCatrust' = connHasCatrust,
      bugFreeInCtxRelease' = bugFreeInCtxRelease,
      bugLeakNoExFree' = bugLeakNoExFree,
      bugLeakEarlyInitError' = bugLeakEarlyInitError,
      bugUninitIndexRace' = bugUninitIndexRace,
      bugDoubleFreeOnAttachFail' = bugDoubleFreeOnAttachFail,
      uafObserved' = uafObserved,
      doubleFreeObserved' = doubleFreeObserved,
    }
  }

  // Later error inside ffi_actor_tls_ctx AFTER catrust is attached:
  // SSL_CTX_free(ctx) decrements refcount 1 -> 0 and invokes ffi_ssl_ctx_free_catrust.
  action failCreateAfterAttach: bool = {
    val exFreeRuns = not(bugLeakNoExFree)
    val delta = (if (exFreeRuns) 1 else 0) + (if (bugDoubleFreeOnAttachFail) 1 else 0)
    val nextFree = catrustFreeCount + delta
    val dblFree = doubleFreeObserved or (nextFree > 1)
    all {
      ctxState == "creating",
      catrustAttached,
      ctxState' = "init_failed",
      ctxRefCount' = 0,
      ctxSchemeOwned' = false,
      catrustFreeCount' = nextFree,
      doubleFreeObserved' = dblFree,
      onceState' = onceState,
      onceOwner' = onceOwner,
      ctxExIdxReady' = ctxExIdxReady,
      sslExIdxReady' = sslExIdxReady,
      catrustAlloc' = catrustAlloc,
      catrustAttached' = catrustAttached,
      connState' = connState,
      connHasCatrust' = connHasCatrust,
      bugFreeInCtxRelease' = bugFreeInCtxRelease,
      bugLeakNoExFree' = bugLeakNoExFree,
      bugLeakEarlyInitError' = bugLeakEarlyInitError,
      bugUninitIndexRace' = bugUninitIndexRace,
      bugDoubleFreeOnAttachFail' = bugDoubleFreeOnAttachFail,
      uafObserved' = uafObserved,
      uninitIndexObserved' = uninitIndexObserved,
    }
  }

  // ffi_actor_tls_ctx returns live SSL_CTX* to Scheme
  action publishLiveCtx: bool = all {
    ctxState == "creating",
    catrustAttached,
    ctxState' = "live",
    onceState' = onceState,
    onceOwner' = onceOwner,
    ctxExIdxReady' = ctxExIdxReady,
    sslExIdxReady' = sslExIdxReady,
    ctxRefCount' = ctxRefCount,
    ctxSchemeOwned' = ctxSchemeOwned,
    catrustAlloc' = catrustAlloc,
    catrustAttached' = catrustAttached,
    catrustFreeCount' = catrustFreeCount,
    connState' = connState,
    connHasCatrust' = connHasCatrust,
    bugFreeInCtxRelease' = bugFreeInCtxRelease,
    bugLeakNoExFree' = bugLeakNoExFree,
    bugLeakEarlyInitError' = bugLeakEarlyInitError,
    bugUninitIndexRace' = bugUninitIndexRace,
    bugDoubleFreeOnAttachFail' = bugDoubleFreeOnAttachFail,
    uafObserved' = uafObserved,
    uninitIndexObserved' = uninitIndexObserved,
    doubleFreeObserved' = doubleFreeObserved,
  }

  // ffi_ssl_new(ctx): OpenSSL SSL_new(ctx) increments ctx->references (+1) and
  // copies catrust pointer into ssl ex_data.
  action createSslConn(c: int): bool = {
    val uninitNow = uninitIndexObserved or not(ctxExIdxReady and sslExIdxReady)
    all {
      ctxState == "live",
      ctxSchemeOwned,
      connState.get(c) == "idle",
      ctxRefCount' = ctxRefCount + 1,
      connState' = connState.set(c, "live"),
      connHasCatrust' = connHasCatrust.set(c, catrustAttached),
      uninitIndexObserved' = uninitNow,
      onceState' = onceState,
      onceOwner' = onceOwner,
      ctxExIdxReady' = ctxExIdxReady,
      sslExIdxReady' = sslExIdxReady,
      ctxState' = ctxState,
      ctxSchemeOwned' = ctxSchemeOwned,
      catrustAlloc' = catrustAlloc,
      catrustAttached' = catrustAttached,
      catrustFreeCount' = catrustFreeCount,
      bugFreeInCtxRelease' = bugFreeInCtxRelease,
      bugLeakNoExFree' = bugLeakNoExFree,
      bugLeakEarlyInitError' = bugLeakEarlyInitError,
      bugUninitIndexRace' = bugUninitIndexRace,
      bugDoubleFreeOnAttachFail' = bugDoubleFreeOnAttachFail,
      uafObserved' = uafObserved,
      doubleFreeObserved' = doubleFreeObserved,
    }
  }

  // ffi_ssl_verify_actor(preverify, store_ctx) reads catrust from ssl ex_data.
  // Can occur AFTER Scheme has already released SSL_CTX*!
  action verifySslConn(c: int): bool = {
    val uafNow = uafObserved or (catrustFreeCount > 0)
    val uninitNow = uninitIndexObserved or not(sslExIdxReady)
    all {
      connState.get(c) == "live",
      connHasCatrust.get(c),
      connState' = connState.set(c, "verifying"),
      uafObserved' = uafNow,
      uninitIndexObserved' = uninitNow,
      onceState' = onceState,
      onceOwner' = onceOwner,
      ctxExIdxReady' = ctxExIdxReady,
      sslExIdxReady' = sslExIdxReady,
      ctxState' = ctxState,
      ctxRefCount' = ctxRefCount,
      ctxSchemeOwned' = ctxSchemeOwned,
      catrustAlloc' = catrustAlloc,
      catrustAttached' = catrustAttached,
      catrustFreeCount' = catrustFreeCount,
      connHasCatrust' = connHasCatrust,
      bugFreeInCtxRelease' = bugFreeInCtxRelease,
      bugLeakNoExFree' = bugLeakNoExFree,
      bugLeakEarlyInitError' = bugLeakEarlyInitError,
      bugUninitIndexRace' = bugUninitIndexRace,
      bugDoubleFreeOnAttachFail' = bugDoubleFreeOnAttachFail,
      doubleFreeObserved' = doubleFreeObserved,
    }
  }

  // ffi_release_SSL(ssl): SSL_free(ssl) decrements OpenSSL SSL_CTX->references.
  // When refcount hits 0, OpenSSL invokes ffi_ssl_ctx_free_catrust.
  action freeSslConn(c: int): bool = {
    val nextRefs = ctxRefCount - 1
    val exFreeNow = (nextRefs == 0) and catrustAttached and not(bugLeakNoExFree) and not(bugFreeInCtxRelease)
    val nextFree = catrustFreeCount + (if (exFreeNow) 1 else 0)
    val dblFree = doubleFreeObserved or (nextFree > 1)
    all {
      (connState.get(c) == "live") or (connState.get(c) == "verifying"),
      connState' = connState.set(c, "freed"),
      connHasCatrust' = connHasCatrust.set(c, false),
      ctxRefCount' = nextRefs,
      ctxState' = if (nextRefs == 0) "freed" else ctxState,
      catrustFreeCount' = nextFree,
      doubleFreeObserved' = dblFree,
      onceState' = onceState,
      onceOwner' = onceOwner,
      ctxExIdxReady' = ctxExIdxReady,
      sslExIdxReady' = sslExIdxReady,
      ctxSchemeOwned' = ctxSchemeOwned,
      catrustAlloc' = catrustAlloc,
      catrustAttached' = catrustAttached,
      bugFreeInCtxRelease' = bugFreeInCtxRelease,
      bugLeakNoExFree' = bugLeakNoExFree,
      bugLeakEarlyInitError' = bugLeakEarlyInitError,
      bugUninitIndexRace' = bugUninitIndexRace,
      bugDoubleFreeOnAttachFail' = bugDoubleFreeOnAttachFail,
      uafObserved' = uafObserved,
      uninitIndexObserved' = uninitIndexObserved,
    }
  }

  // ffi_release_SSL_CTX(ctx): Scheme drops its SSL_CTX* foreign handle.
  action releaseSchemeCtx: bool = {
    val nextRefs = ctxRefCount - 1
    val freeNow = if (bugFreeInCtxRelease)
                    catrustAttached
                  else
                    ((nextRefs == 0) and catrustAttached and not(bugLeakNoExFree))
    val nextFree = catrustFreeCount + (if (freeNow) 1 else 0)
    val dblFree = doubleFreeObserved or (nextFree > 1)
    all {
      ctxState == "live",
      ctxSchemeOwned,
      ctxSchemeOwned' = false,
      ctxRefCount' = nextRefs,
      ctxState' = if (nextRefs == 0) "freed" else ctxState,
      catrustFreeCount' = nextFree,
      doubleFreeObserved' = dblFree,
      onceState' = onceState,
      onceOwner' = onceOwner,
      ctxExIdxReady' = ctxExIdxReady,
      sslExIdxReady' = sslExIdxReady,
      catrustAlloc' = catrustAlloc,
      catrustAttached' = catrustAttached,
      connState' = connState,
      connHasCatrust' = connHasCatrust,
      bugFreeInCtxRelease' = bugFreeInCtxRelease,
      bugLeakNoExFree' = bugLeakNoExFree,
      bugLeakEarlyInitError' = bugLeakEarlyInitError,
      bugUninitIndexRace' = bugUninitIndexRace,
      bugDoubleFreeOnAttachFail' = bugDoubleFreeOnAttachFail,
      uafObserved' = uafObserved,
      uninitIndexObserved' = uninitIndexObserved,
    }
  }

  val allDone: bool = and {
    onceState == "done",
    (ctxState == "freed") or (ctxState == "init_failed"),
    ctxRefCount == 0,
    not(ctxSchemeOwned),
    CONNS.forall(c => (connState.get(c) == "idle") or (connState.get(c) == "freed")),
    catrustAlloc implies (catrustFreeCount == 1),
  }

  action stutterDone: bool = all {
    allDone,
    onceState' = onceState,
    onceOwner' = onceOwner,
    ctxExIdxReady' = ctxExIdxReady,
    sslExIdxReady' = sslExIdxReady,
    ctxState' = ctxState,
    ctxRefCount' = ctxRefCount,
    ctxSchemeOwned' = ctxSchemeOwned,
    catrustAlloc' = catrustAlloc,
    catrustAttached' = catrustAttached,
    catrustFreeCount' = catrustFreeCount,
    connState' = connState,
    connHasCatrust' = connHasCatrust,
    bugFreeInCtxRelease' = bugFreeInCtxRelease,
    bugLeakNoExFree' = bugLeakNoExFree,
    bugLeakEarlyInitError' = bugLeakEarlyInitError,
    bugUninitIndexRace' = bugUninitIndexRace,
    bugDoubleFreeOnAttachFail' = bugDoubleFreeOnAttachFail,
    uafObserved' = uafObserved,
    uninitIndexObserved' = uninitIndexObserved,
    doubleFreeObserved' = doubleFreeObserved,
  }

  action step = any {
    nondet w = oneOf(WORKERS)
    startOnce(w),
    nondet w = oneOf(WORKERS)
    finishOnce(w),
    beginCreateCtx,
    failCreateBeforeAttach,
    attachCatrust,
    failCreateAfterAttach,
    publishLiveCtx,
    nondet c = oneOf(CONNS)
    createSslConn(c),
    nondet c = oneOf(CONNS)
    verifySslConn(c),
    nondet c = oneOf(CONNS)
    freeSslConn(c),
    releaseSchemeCtx,
    stutterDone,
  }

  val activeConns: int =
    CONNS.fold(0, (acc, c) =>
      if ((connState.get(c) == "live") or (connState.get(c) == "verifying")) acc + 1 else acc)

  val safe: bool = and {
    not(uafObserved),
    not(uninitIndexObserved),
    not(doubleFreeObserved),
    catrustFreeCount <= 1,
    ctxRefCount >= 0,
    (ctxState == "live") implies (ctxRefCount == (if (ctxSchemeOwned) 1 else 0) + activeConns),
    (ctxRefCount > 0 and catrustAttached) implies (catrustFreeCount == 0),
    ((ctxState == "freed") or (ctxState == "init_failed")) implies
      (catrustAlloc implies (catrustFreeCount == 1)),
  }

  temporal progress =
    weakFair(step, (onceState, onceOwner, ctxState, ctxRefCount, ctxSchemeOwned, catrustAttached, catrustFreeCount, connState))
      implies eventually(allDone)
}
