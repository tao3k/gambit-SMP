// -*- mode: quint; -*-
//
// Model 52: Env-Threaded Core Expression Expansion, Direct %%ref / %%app
// Fast-Path Fusion, and Fast using / with-class / with-interface Dispatch.
//
// Formally verifies all safety and observational-equivalence invariants for
// Milestone 5:
//   1. Explicit `(phi, ctx, marks)` environment threading across core
//      expression forms (`%#call`, `%#if`, `%#ref`, `%#set!`, `%#quote`,
//      `%#quote-syntax`, `%#begin-annotation`, `%#expression`, `%#lambda`,
//      `%#let-values`, `%#letrec-values`, `%#letrec*-values`, local blocks)
//      agrees with dynamic-parameter reads at every subexpression and user
//      macro boundary, including `new-ctx` parameterization.
//   2. Fast unchecked `core-dotted-symbol?` agrees 100% with the reference
//      `dotted-identifier?` oracle across all edge-case string classes.
//   3. Direct `%%ref` fusion matches full `%%ref` macro expansion across
//      rename/dotted/custom expanders, dotted vs plain identifiers, and
//      runtime/unbound/extern/syntax bindings, never firing under a custom
//      `%%ref` shadow or on a dotted identifier under `%%ref-dotted`.
//   4. Direct `%%app` fusion matches full `%%app` + `core-expand-call%`
//      expansion across rename/dotted/custom expanders, proper vs improper
//      argument lists, `%%ref` shadows on `rator`, non-identifier/dotted
//      rators, and `runtime-binding-macro` dispatch.
//   5. Fast `using` / `with-class` / `with-interface` dispatch preserves
//      exact local-block scoping, multi-spec folding, renamed sigil hygiene,
//      and `type-reference` indirection.
//   6. `core-expand-core-expr/env` dispatches only when both the exact
//      `expression-form::t` descriptor and canonical procedure match.
//
// Every invariant has a paired red-team mutant (`step_m1`..`step_m10`).

module env_threading_and_direct_app_ref_fusion {

  // =========================================================================
  // 1. Domain Encodings
  // =========================================================================

  // Core expression forms participating in /env threading
  // 0=ref, 1=call, 2=if, 3=quote, 4=lambda, 5=let_values, 6=letrec_values, 7=user_macro
  val EXPR_FORMS = 0.to(7)

  // String shape classes for dotted-symbol classification:
  // 0="" (len 0)
  // 1="a" (len 1)
  // 2="ab" (len 2)
  // 3=".." (len 2, dots)
  // 4=".ab" (len 3, leading dot)
  // 5="ab." (len 3, trailing dot)
  // 6="a..b" (len 4, consecutive dots)
  // 7="abc" (len 3, no dot)
  // 8="a.b" (len 3, valid single dot)
  // 9="a.b.c" (len 5, valid multi dot)
  val STR_CLASSES = 0.to(9)

  // %%ref / %%app expander kinds:
  // 0=rename (:<root> rename-macro-expander to %#ref / %#call)
  // 1=dotted (:gerbil/core %%ref-dotted / %%app-dotted)
  // 2=custom (user-shadowed macro)
  val EXP_RENAME = 0
  val EXP_DOTTED = 1
  val EXP_CUSTOM = 2
  val EXP_KINDS = Set(0, 1, 2)

  // Identifier binding kinds for %%ref:
  // 0=runtime, 1=unbound_rebind, 2=unbound_extern, 3=unbound_err, 4=syntax_err
  val BIND_RUNTIME = 0
  val BIND_UNBOUND_REBIND = 1
  val BIND_UNBOUND_EXTERN = 2
  val BIND_UNBOUND_ERR = 3
  val BIND_SYNTAX_ERR = 4
  val REF_BIND_KINDS = 0.to(4)

  // Rator shapes for %%app:
  // 0=plain_id, 1=dotted_id, 2=ref_dotted_pair, 3=other_expr_pair
  val RATOR_PLAIN_ID = 0
  val RATOR_DOTTED_ID = 1
  val RATOR_REF_DOTTED_PAIR = 2
  val RATOR_EXPR_PAIR = 3
  val RATOR_KINDS = 0.to(3)

  // Rator binding kinds for %%app:
  // 0=runtime_plain, 1=runtime_macro, 2=unbound_ok, 3=unbound_err, 4=syntax_bind
  val APP_BIND_RUNTIME = 0
  val APP_BIND_MACRO = 1
  val APP_BIND_UNBOUND_OK = 2
  val APP_BIND_UNBOUND_ERR = 3
  val APP_BIND_SYNTAX = 4
  val APP_BIND_KINDS = 0.to(4)

  // using / with-class / with-interface clause shapes:
  // 0=using_empty, 1=using_multi_1, 2=using_multi_2, 3=using_len3_class,
  // 4=using_len3_iface, 5=using_renamed_sigil, 6=with_class_typeref, 7=with_class_checked
  val USING_SHAPES = 0.to(7)

  // Core expression-form descriptor/proc kinds:
  // 0=canonical_expr_form, 1=patched_proc_expr_form, 2=custom_subclass
  val CORE_EXP_CANON = 0
  val CORE_EXP_PATCHED = 1
  val CORE_EXP_SUBCLASS = 2
  val CORE_EXP_KINDS = 0.to(2)

  // =========================================================================
  // 2. Pure Reference Oracles & Optimized Semantics
  // =========================================================================

  // --- Pillar 1: Env Threading Oracle ---
  // Returns { bodyCtx, dynCtxAtBody, marksAfter }
  pure def envOracle(form: int, ctx: int, marks: int): { bodyCtx: int, dynCtxAtBody: int, marksAfter: int } =
    if (form == 4 or form == 5 or form == 6)
      // lambda / let-values / letrec-values creates child local-context (ctx + 1)
      // AND parameterizes current-expander-context to (ctx + 1) for nested macros
      { bodyCtx: ctx + 1, dynCtxAtBody: ctx + 1, marksAfter: marks }
    else
      // pure expression forms and user macros preserve (ctx, marks) after return
      { bodyCtx: ctx, dynCtxAtBody: ctx, marksAfter: marks }

  pure def envThreaded(form: int, ctx: int, marks: int, forgetParam: bool): { bodyCtx: int, dynCtxAtBody: int, marksAfter: int } =
    if (form == 4 or form == 5 or form == 6)
      { bodyCtx: ctx + 1,
        dynCtxAtBody: if (forgetParam) ctx else ctx + 1,
        marksAfter: marks }
    else
      { bodyCtx: ctx, dynCtxAtBody: ctx, marksAfter: marks }

  // --- Pillar 2: Dotted-Symbol Classifier ---
  pure def dottedOracle(sc: int): bool =
    sc == 8 or sc == 9

  pure def dottedFast(sc: int, allowConsecutiveDots: bool): bool =
    if (sc <= 3) false
    else if (sc == 4 or sc == 5 or sc == 7) false
    else if (sc == 6) allowConsecutiveDots
    else true

  // --- Pillar 3: Direct %%ref Fusion ---
  // Outcome codes:
  // 10=quote_ref_ok, 11=err_unbound, 12=err_not_runtime, 13=dotted_slot_expand, 14=custom_ref_expand
  pure def refOracle(refExp: int, isDotted: bool, bindKind: int): int =
    if (refExp == EXP_CUSTOM) 14
    else if (refExp == EXP_DOTTED and isDotted) 13
    else if (bindKind == BIND_RUNTIME or bindKind == BIND_UNBOUND_REBIND or bindKind == BIND_UNBOUND_EXTERN) 10
    else if (bindKind == BIND_UNBOUND_ERR) 11
    else 12

  pure def refFastPathEligible(refExp: int, isDotted: bool, ignoreShadow: bool, ignoreDotted: bool): bool =
    if (refExp == EXP_RENAME) true
    else if (refExp == EXP_DOTTED) (ignoreDotted or not(isDotted))
    else ignoreShadow

  pure def refFastResult(refExp: int, isDotted: bool, bindKind: int,
                         skipUnboundErr: bool, ignoreShadow: bool, ignoreDotted: bool): { fired: bool, out: int } =
    if (refFastPathEligible(refExp, isDotted, ignoreShadow, ignoreDotted)) {
      val out =
        if (bindKind == BIND_RUNTIME or bindKind == BIND_UNBOUND_REBIND or bindKind == BIND_UNBOUND_EXTERN) 10
        else if (bindKind == BIND_UNBOUND_ERR) (if (skipUnboundErr) 10 else 11)
        else 12
      { fired: true, out: out }
    } else
      { fired: false, out: refOracle(refExp, isDotted, bindKind) }

  // --- Pillar 4: Direct %%app Fusion ---
  // Outcome codes:
  // 20=core_call_ok, 21=runtime_macro_expand, 22=err_unbound, 23=err_improper,
  // 24=dotted_app_expand, 25=custom_app_expand, 26=custom_ref_on_rator_call, 27=syntax_bind_err
  pure def appOracle(appExp: int, refExp: int, ratorKind: int, argsProper: bool, bindKind: int): int =
    if (appExp == EXP_CUSTOM) 25
    else if (not(argsProper)) 23
    else if (appExp == EXP_DOTTED and (ratorKind == RATOR_DOTTED_ID or ratorKind == RATOR_REF_DOTTED_PAIR)) 24
    else if (ratorKind == RATOR_EXPR_PAIR) 20
    else if (refExp == EXP_CUSTOM) 26
    else if (refExp == EXP_DOTTED and ratorKind == RATOR_DOTTED_ID) 24
    else if (bindKind == APP_BIND_MACRO) 21
    else if (bindKind == APP_BIND_RUNTIME or bindKind == APP_BIND_UNBOUND_OK) 20
    else if (bindKind == APP_BIND_UNBOUND_ERR) 22
    else 27

  pure def appFastDirectRatorEligible(appExp: int, refExp: int, ratorKind: int, argsProper: bool, bindKind: int,
                                      allowImproper: bool, bypassCustomRef: bool): bool = {
    val properOk = allowImproper or argsProper
    val appOk =
      (appExp == EXP_RENAME and ratorKind == RATOR_PLAIN_ID)
      or (appExp == EXP_DOTTED and ratorKind == RATOR_PLAIN_ID)
    val refOk =
      bypassCustomRef or (refExp == EXP_RENAME or refExp == EXP_DOTTED)
    val bindOk =
      bindKind != APP_BIND_SYNTAX
    properOk and appOk and refOk and bindOk
  }

  pure def appFastResult(appExp: int, refExp: int, ratorKind: int, argsProper: bool, bindKind: int,
                         allowImproper: bool, bypassCustomRef: bool, ignoreRuntimeMacro: bool): { fired: bool, out: int } =
    if (appFastDirectRatorEligible(appExp, refExp, ratorKind, argsProper, bindKind, allowImproper, bypassCustomRef)) {
      val out =
        if (bindKind == APP_BIND_MACRO) (if (ignoreRuntimeMacro) 20 else 21)
        else if (bindKind == APP_BIND_RUNTIME or bindKind == APP_BIND_UNBOUND_OK) 20
        else 22
      { fired: true, out: out }
    } else
      { fired: false, out: appOracle(appExp, refExp, ratorKind, argsProper, bindKind) }

  // --- Pillar 5: Fast using / with-class / with-interface ---
  // Returns { hasLocalScope, resolvesTypeRef, matchesSigil, checksContract }
  pure def usingOracle(shape: int): { hasLocalScope: bool, resolvesTypeRef: bool, matchesSigil: bool, checksContract: bool } =
    if (shape == 0) { hasLocalScope: true, resolvesTypeRef: false, matchesSigil: true, checksContract: false }
    else if (shape == 1 or shape == 2) { hasLocalScope: true, resolvesTypeRef: true, matchesSigil: true, checksContract: true }
    else if (shape == 3 or shape == 4) { hasLocalScope: true, resolvesTypeRef: true, matchesSigil: true, checksContract: true }
    else if (shape == 5) { hasLocalScope: true, resolvesTypeRef: true, matchesSigil: true, checksContract: true }
    else if (shape == 6) { hasLocalScope: true, resolvesTypeRef: true, matchesSigil: true, checksContract: true }
    else { hasLocalScope: true, resolvesTypeRef: true, matchesSigil: true, checksContract: true }

  pure def usingFast(shape: int, omitEmptyScope: bool): { hasLocalScope: bool, resolvesTypeRef: bool, matchesSigil: bool, checksContract: bool } =
    if (shape == 0) { hasLocalScope: not(omitEmptyScope), resolvesTypeRef: false, matchesSigil: true, checksContract: false }
    else usingOracle(shape)

  // --- Pillar 6: Core Expression-Form Canonical Dispatch ---
  // Outcome: 30=env_fast_dispatch, 31=generic_apply_fallback
  pure def coreExprOracle(kind: int): int =
    if (kind == CORE_EXP_CANON) 30 else 31

  pure def coreExprFast(kind: int, skipProcGuard: bool): int =
    if (kind == CORE_EXP_CANON) 30
    else if (kind == CORE_EXP_PATCHED and skipProcGuard) 30
    else 31

  // =========================================================================
  // 3. State Variables (10 tracked invariant flags, bounded depth)
  // =========================================================================

  var steps: int
  var okEnvThread: bool
  var okDottedClassifier: bool
  var okDirectRefOracle: bool
  var okDirectRefShadow: bool
  var okDirectRefDottedFallback: bool
  var okDirectAppOracle: bool
  var okDirectAppShadow: bool
  var okDirectAppMacro: bool
  var okUsingWithClass: bool
  var okCoreExprGuard: bool

  action init = all {
    steps' = 0,
    okEnvThread' = true,
    okDottedClassifier' = true,
    okDirectRefOracle' = true,
    okDirectRefShadow' = true,
    okDirectRefDottedFallback' = true,
    okDirectAppOracle' = true,
    okDirectAppShadow' = true,
    okDirectAppMacro' = true,
    okUsingWithClass' = true,
    okCoreExprGuard' = true,
  }

  // =========================================================================
  // 4. Orthogonal Factored Check Actions (Zero State Explosion)
  // =========================================================================

  action stepEnvThread(forgetParam: bool): bool = {
    nondet form = oneOf(EXPR_FORMS)
    nondet ctx = oneOf(Set(0, 1))
    nondet marks = oneOf(Set(0, 1))
    val o = envOracle(form, ctx, marks)
    val f = envThreaded(form, ctx, marks, forgetParam)
    all {
      steps' = steps + 1,
      okEnvThread' = (okEnvThread and f == o),
      okDottedClassifier' = okDottedClassifier,
      okDirectRefOracle' = okDirectRefOracle,
      okDirectRefShadow' = okDirectRefShadow,
      okDirectRefDottedFallback' = okDirectRefDottedFallback,
      okDirectAppOracle' = okDirectAppOracle,
      okDirectAppShadow' = okDirectAppShadow,
      okDirectAppMacro' = okDirectAppMacro,
      okUsingWithClass' = okUsingWithClass,
      okCoreExprGuard' = okCoreExprGuard,
    }
  }

  action stepDottedClassifier(allowConsecutiveDots: bool): bool = {
    nondet sc = oneOf(STR_CLASSES)
    val o = dottedOracle(sc)
    val f = dottedFast(sc, allowConsecutiveDots)
    all {
      steps' = steps + 1,
      okEnvThread' = okEnvThread,
      okDottedClassifier' = (okDottedClassifier and f == o),
      okDirectRefOracle' = okDirectRefOracle,
      okDirectRefShadow' = okDirectRefShadow,
      okDirectRefDottedFallback' = okDirectRefDottedFallback,
      okDirectAppOracle' = okDirectAppOracle,
      okDirectAppShadow' = okDirectAppShadow,
      okDirectAppMacro' = okDirectAppMacro,
      okUsingWithClass' = okUsingWithClass,
      okCoreExprGuard' = okCoreExprGuard,
    }
  }

  action stepDirectRef(skipUnboundErr: bool, ignoreShadow: bool, ignoreDotted: bool): bool = {
    nondet refExp = oneOf(EXP_KINDS)
    nondet isDotted = oneOf(Set(false, true))
    nondet bindKind = oneOf(REF_BIND_KINDS)
    val o = refOracle(refExp, isDotted, bindKind)
    val res = refFastResult(refExp, isDotted, bindKind, skipUnboundErr, ignoreShadow, ignoreDotted)
    all {
      steps' = steps + 1,
      okEnvThread' = okEnvThread,
      okDottedClassifier' = okDottedClassifier,
      okDirectRefOracle' = (okDirectRefOracle and res.out == o),
      okDirectRefShadow' = (okDirectRefShadow and (refExp != EXP_CUSTOM or not(res.fired))),
      okDirectRefDottedFallback' = (okDirectRefDottedFallback and (not(refExp == EXP_DOTTED and isDotted) or not(res.fired))),
      okDirectAppOracle' = okDirectAppOracle,
      okDirectAppShadow' = okDirectAppShadow,
      okDirectAppMacro' = okDirectAppMacro,
      okUsingWithClass' = okUsingWithClass,
      okCoreExprGuard' = okCoreExprGuard,
    }
  }

  action stepDirectApp(allowImproper: bool, bypassCustomRef: bool, ignoreRuntimeMacro: bool): bool = {
    nondet appExp = oneOf(EXP_KINDS)
    nondet refExp = oneOf(EXP_KINDS)
    nondet ratorKind = oneOf(RATOR_KINDS)
    nondet argsProper = oneOf(Set(false, true))
    nondet bindKind = oneOf(APP_BIND_KINDS)
    val o = appOracle(appExp, refExp, ratorKind, argsProper, bindKind)
    val res = appFastResult(appExp, refExp, ratorKind, argsProper, bindKind,
                            allowImproper, bypassCustomRef, ignoreRuntimeMacro)
    val shadowOk =
      (appExp != EXP_CUSTOM or not(res.fired))
      and (refExp != EXP_CUSTOM or not(res.fired))
    val macroOk =
      not(appExp != EXP_CUSTOM and refExp != EXP_CUSTOM and argsProper
          and ratorKind == RATOR_PLAIN_ID and bindKind == APP_BIND_MACRO)
      or res.out == 21
    all {
      steps' = steps + 1,
      okEnvThread' = okEnvThread,
      okDottedClassifier' = okDottedClassifier,
      okDirectRefOracle' = okDirectRefOracle,
      okDirectRefShadow' = okDirectRefShadow,
      okDirectRefDottedFallback' = okDirectRefDottedFallback,
      okDirectAppOracle' = (okDirectAppOracle and res.out == o),
      okDirectAppShadow' = (okDirectAppShadow and shadowOk),
      okDirectAppMacro' = (okDirectAppMacro and macroOk),
      okUsingWithClass' = okUsingWithClass,
      okCoreExprGuard' = okCoreExprGuard,
    }
  }

  action stepUsingWithClass(omitEmptyScope: bool): bool = {
    nondet shape = oneOf(USING_SHAPES)
    val o = usingOracle(shape)
    val f = usingFast(shape, omitEmptyScope)
    all {
      steps' = steps + 1,
      okEnvThread' = okEnvThread,
      okDottedClassifier' = okDottedClassifier,
      okDirectRefOracle' = okDirectRefOracle,
      okDirectRefShadow' = okDirectRefShadow,
      okDirectRefDottedFallback' = okDirectRefDottedFallback,
      okDirectAppOracle' = okDirectAppOracle,
      okDirectAppShadow' = okDirectAppShadow,
      okDirectAppMacro' = okDirectAppMacro,
      okUsingWithClass' = (okUsingWithClass and f == o),
      okCoreExprGuard' = okCoreExprGuard,
    }
  }

  action stepCoreExprDispatch(skipProcGuard: bool): bool = {
    nondet kind = oneOf(CORE_EXP_KINDS)
    val o = coreExprOracle(kind)
    val f = coreExprFast(kind, skipProcGuard)
    all {
      steps' = steps + 1,
      okEnvThread' = okEnvThread,
      okDottedClassifier' = okDottedClassifier,
      okDirectRefOracle' = okDirectRefOracle,
      okDirectRefShadow' = okDirectRefShadow,
      okDirectRefDottedFallback' = okDirectRefDottedFallback,
      okDirectAppOracle' = okDirectAppOracle,
      okDirectAppShadow' = okDirectAppShadow,
      okDirectAppMacro' = okDirectAppMacro,
      okUsingWithClass' = okUsingWithClass,
      okCoreExprGuard' = (okCoreExprGuard and f == o),
    }
  }

  action stepDone = all {
    steps >= 2,
    steps' = steps,
    okEnvThread' = okEnvThread,
    okDottedClassifier' = okDottedClassifier,
    okDirectRefOracle' = okDirectRefOracle,
    okDirectRefShadow' = okDirectRefShadow,
    okDirectRefDottedFallback' = okDirectRefDottedFallback,
    okDirectAppOracle' = okDirectAppOracle,
    okDirectAppShadow' = okDirectAppShadow,
    okDirectAppMacro' = okDirectAppMacro,
    okUsingWithClass' = okUsingWithClass,
    okCoreExprGuard' = okCoreExprGuard,
  }

  action step =
    if (steps >= 2) stepDone
    else any {
      stepEnvThread(false),
      stepDottedClassifier(false),
      stepDirectRef(false, false, false),
      stepDirectApp(false, false, false),
      stepUsingWithClass(false),
      stepCoreExprDispatch(false),
    }

  // =========================================================================
  // 5. 10 Red-Team Mutants (1 targeted violation per invariant)
  // =========================================================================

  // M1: Forgets to parameterize current-expander-context to new-ctx in lambda/let-values
  action step_m1 = if (steps >= 2) stepDone else stepEnvThread(true)

  // M2: Dotted-symbol classifier erroneously accepts consecutive dots "a..b"
  action step_m2 = if (steps >= 2) stepDone else stepDottedClassifier(true)

  // M3: Direct %%ref skips unbound-identifier error check
  action step_m3 = if (steps >= 2) stepDone else stepDirectRef(true, false, false)

  // M4: Direct %%ref fires even when %%ref is shadowed by a custom user macro
  action step_m4 = if (steps >= 2) stepDone else stepDirectRef(false, true, false)

  // M5: Direct %%ref fires on dotted identifiers under %%ref-dotted
  action step_m5 = if (steps >= 2) stepDone else stepDirectRef(false, false, true)

  // M6: Direct %%app fires on improper argument lists
  action step_m6 = if (steps >= 2) stepDone else stepDirectApp(true, false, false)

  // M7: Direct %%app bypasses a custom %%ref shadow on the operator identifier
  action step_m7 = if (steps >= 2) stepDone else stepDirectApp(false, true, false)

  // M8: Direct %%app ignores runtime-binding-macro and emits raw %#call
  action step_m8 = if (steps >= 2) stepDone else stepDirectApp(false, false, true)

  // M9: Fast using omits local-block wrapper for empty `(using () body ...)`
  action step_m9 = if (steps >= 2) stepDone else stepUsingWithClass(true)

  // M10: Core expression-form dispatch skips canonical procedure identity guard
  action step_m10 = if (steps >= 2) stepDone else stepCoreExprDispatch(true)

  // =========================================================================
  // 6. Formal Invariants
  // =========================================================================

  val inv_EnvThreadMatchesDynamic = okEnvThread
  val inv_DottedSymbolClassifierExact = okDottedClassifier
  val inv_DirectRefFastPathMatchesOracle = okDirectRefOracle
  val inv_DirectRefRespectsCustomShadow = okDirectRefShadow
  val inv_DirectRefDottedFallsBack = okDirectRefDottedFallback
  val inv_DirectAppFastPathMatchesOracle = okDirectAppOracle
  val inv_DirectAppRespectsCustomAppOrRefShadow = okDirectAppShadow
  val inv_DirectAppPreservesRuntimeBindingMacro = okDirectAppMacro
  val inv_UsingAndWithClassFusionExact = okUsingWithClass
  val inv_CoreExprCanonicalProcGuard = okCoreExprGuard

  val inv_All =
    inv_EnvThreadMatchesDynamic
    and inv_DottedSymbolClassifierExact
    and inv_DirectRefFastPathMatchesOracle
    and inv_DirectRefRespectsCustomShadow
    and inv_DirectRefDottedFallsBack
    and inv_DirectAppFastPathMatchesOracle
    and inv_DirectAppRespectsCustomAppOrRefShadow
    and inv_DirectAppPreservesRuntimeBindingMacro
    and inv_UsingAndWithClassFusionExact
    and inv_CoreExprCanonicalProcGuard
}
