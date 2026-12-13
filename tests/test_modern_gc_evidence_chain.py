"""End-to-end integrity and traceability tests for the Modern GC amplification evidence chain."""

import hashlib
import json
from pathlib import Path
import re
import unittest

from gambit_smp import paper_cache as papers


ROOT = papers.ROOT

def read_conc_primitives_tree() -> str:
    """Return the conc_primitives.h umbrella concatenated with all 7 _conc/*.h domain headers."""
    lib_dir = ROOT / "vendor/gambit/lib"
    parts = [(lib_dir / "conc_primitives.h").read_text(encoding="utf-8")]
    conc_dir = lib_dir / "_conc"
    if conc_dir.is_dir():
        for h in sorted(conc_dir.glob("*.h")):
            parts.append(h.read_text(encoding="utf-8"))
    return "\n".join(parts)

def read_scm_with_fragments(rel_path: str) -> str:
    """Read a Scheme coordinator plus any sibling subdirectory fragments of the same stem."""
    coord = ROOT / rel_path
    parts = [coord.read_text(encoding="utf-8")]
    frag_dir = coord.with_suffix("")
    if frag_dir.is_dir():
        for f in sorted(frag_dir.glob("*.scm")):
            parts.append(f.read_text(encoding="utf-8"))
    return "\n".join(parts)

CHAIN_PATH = ROOT / "dev/modeling/inputs/papers-modern-gc-amplification.json"
RECEIPT_PATH = ROOT / "evidence/modern-gc-amplification-verification-receipt.json"
MANIFEST_PATH = ROOT / "evidence/papers-modern-gc-architecture.json"
LOCK_PATH = ROOT / "evidence/papers-modern-gc-architecture.lock.json"
SYSML_PATH = ROOT / "dev/refactoring/modern-c/models/sysml/modern-gc-amplification.sysml"
SYSML_DEEP_PATH = ROOT / "dev/refactoring/modern-c/models/sysml/amp-algorithms-and-adversarial-contracts.sysml"
SYSML_AMP4_PATH = ROOT / "dev/refactoring/modern-c/models/sysml/amp4-pacing-refc-and-amp1-cut.sysml"
QUINT_PATH = ROOT / "dev/refactoring/modern-c/models/quint/v2/modern_gc_amplification_v2.qnt"
QUINT_DEEP_PATH = ROOT / "dev/refactoring/modern-c/models/quint/v2/amp_deep_protocols_v2.qnt"
QUINT_AMP4_PATH = ROOT / "dev/refactoring/modern-c/models/quint/v2/amp4_pacing_refc_and_lbo_v2.qnt"
LEAN_PATH = ROOT / "dev/refactoring/modern-c/models/lean/ModernGcAmplificationRefinement.lean"
LEAN_DEEP_PATH = ROOT / "dev/refactoring/modern-c/models/lean/AmpDeepAlgorithmsRefinement.lean"
LEAN_AMP4_PATH = ROOT / "dev/refactoring/modern-c/models/lean/Amp4PacingAndRefcRefinement.lean"
LEAN_WAVE22_PATH = ROOT / "dev/refactoring/modern-c/models/lean/Wave22ZeroHardcodeConcurrencyRefinement.lean"
LEAN_WAVE23_PATH = ROOT / "dev/refactoring/modern-c/models/lean/Wave23SchedulerAndSingleVecMpmcRefinement.lean"
LEAN_WAVE24_PATH = ROOT / "dev/refactoring/modern-c/models/lean/Wave24FreshNurseryBitmaskStealAndClockRefinement.lean"
LEAN_WAVE25_PATH = ROOT / "dev/refactoring/modern-c/models/lean/Wave25CachedTailLfqBatchStealPrimlockGcAndLazyMaskRefinement.lean"
LEAN_WAVE26_PATH = ROOT / "dev/refactoring/modern-c/models/lean/Wave26HysteresisLfqFrameDietProgressBackoffAndStealRefinement.lean"
LEAN_WAVE27_PATH = ROOT / "dev/refactoring/modern-c/models/lean/Wave27WorkAwareYieldLeafAtomicsPrimCleanGloAndKeyRestRefinement.lean"
LEAN_WAVE28_PATH = ROOT / "dev/refactoring/modern-c/models/lean/Wave28GcChunkBitmaskMatureCacheLeanLfqAndAdaptiveStealRefinement.lean"
LEAN_WAVE29_PATH = ROOT / "dev/refactoring/modern-c/models/lean/Wave29RadixMarkDirectScanAdaptiveYieldFusedCtAndUnrolledRestRefinement.lean"
LEAN_WAVE30_PATH = ROOT / "dev/refactoring/modern-c/models/lean/Wave30InlineRadixLeanYieldZeroDmbAndFastAllocRefinement.lean"
LEAN_WAVE31_PATH = ROOT / "dev/refactoring/modern-c/models/lean/Wave31ValidatedRawMarksStormStealZeroSpillLfqAndLeanWbRefinement.lean"
LEAN_WAVE32_PATH = ROOT / "dev/refactoring/modern-c/models/lean/Wave32WarmMinorReclaimMajorHeadroomZeroSpillEnqAndFastNumStrRefinement.lean"
LEAN_WAVE33_PATH = ROOT / "dev/refactoring/modern-c/models/lean/Wave33BatchedGlobalRootDedicatedYieldSrfi230FastAndHoistedNumStrRefinement.lean"
LEAN_WAVE34_PATH = ROOT / "dev/refactoring/modern-c/models/lean/Wave34ScanFastChunkFifoSinglePassKeyAndIoModRefinement.lean"
LEAN_WAVE35_PATH = ROOT / "dev/refactoring/modern-c/models/lean/Wave35CopyCacheNurseryCowTableOutlinedStealAndEvalModRefinement.lean"
LEAN_WAVE36_PATH = ROOT / "dev/refactoring/modern-c/models/lean/Wave36LeafSatbFastRbtreeSealedConcAndReplModRefinement.lean"
LEAN_WAVE37_PATH = ROOT / "dev/refactoring/modern-c/models/lean/Wave37CachedCtxExitZeroBounceChunkInlineSatbAndSystemModRefinement.lean"
STAGE_REVIEW_W22_36_PATH = ROOT / "dev/refactoring/modern-c/stage-review-wave22-36.org"
CBMC_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/modern_gc_amplification_pso.c"
CBMC_DEEP_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/amp_chase_lev_and_radix_pso.c"
CBMC_AMP4_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/amp4_refc_and_pacing_pso.c"
CBMC_WAVE7_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave7_futex_barrier_and_static_gen_pso.c"
CBMC_WAVE8_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave8_segqueue_and_sync_barrier_pso.c"
CBMC_WAVE9_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave9_direct_binding_and_ffi_park_pso.c"
CBMC_WAVE10_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave10_inline_binding_rest_and_gc_steal_pso.c"
CBMC_WAVE11_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave11_inline256_cow_bucket_ticket_and_mature_cache_pso.c"
CBMC_WAVE12_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave12_sentinel_mpmc_chase_lev_and_wb_pso.c"
CBMC_WAVE13_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave13_faa_mpmc_cached_chase_lev_and_fast_minor_pso.c"
CBMC_WAVE14_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave14_ttas_cas_ticketlock_remset_split_and_imm_sentinel_pso.c"
CBMC_WAVE15_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave15_fill_rest_yield_pso.c"
CBMC_WAVE16_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave16_futex_mutex_rest_and_concurrent_pso.c"
CBMC_WAVE17_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave17_futex_cond_gc_barrier_cas_and_steal_pso.c"
CBMC_WAVE18_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave18_hybrid_mpmc_fast_major_gc_backoff_and_barrier_pso.c"
CBMC_WAVE19_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave19_padded_srfi230_young_wb_lockfree_ffi_and_steal_pso.c"
CBMC_WAVE20_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave20_rest_local_nursery_futex_ticketlock_prim_any_and_ffi_retry_pso.c"
CBMC_WAVE21_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave21_mailbox_publish_satb_dedup_adaptive_barrier_and_steal_pso.c"
CBMC_WAVE22_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave22_batched_minor_shade_pstate_backoff_lfq_and_lse_scan_pso.c"
CBMC_WAVE23_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave23_p2c_sched_steal_yield_singlevec_mpmc_pso.c"
CBMC_WAVE24_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave24_fresh_nursery_bitmask_steal_and_lfq_wb_pso.c"
CBMC_WAVE25_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave25_cached_tail_lfq_batch_steal_primlock_gc_and_lazy_mask_pso.c"
CBMC_WAVE26_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave26_hysteresis_lfq_frame_diet_progress_backoff_and_steal_pso.c"
CBMC_WAVE27_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave27_work_aware_yield_leaf_atomics_prim_clean_glo_and_key_rest_pso.c"
CBMC_WAVE28_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave28_gc_chunk_bitmask_mature_cache_lean_lfq_and_adaptive_steal_pso.c"
CBMC_WAVE29_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave29_radix_mark_direct_scan_adaptive_yield_fused_ct_and_unrolled_rest_pso.c"
CBMC_WAVE30_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave30_inline_radix_lean_yield_zero_dmb_and_fast_alloc_pso.c"
CBMC_WAVE31_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave31_validated_raw_marks_storm_steal_zero_spill_lfq_and_lean_wb_pso.c"
CBMC_WAVE32_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave32_warm_minor_reclaim_major_headroom_zero_spill_enq_and_fast_num_str_pso.c"
CBMC_WAVE33_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave33_batched_global_root_dedicated_yield_srfi230_fast_and_hoisted_num_str_pso.c"
CBMC_WAVE34_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave34_scan_fast_chunk_fifo_single_pass_key_pso.c"
CBMC_WAVE35_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave35_copy_cache_nursery_cow_table_outlined_steal_pso.c"
CBMC_WAVE36_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave36_leaf_satb_fast_rbtree_sealed_conc_pso.c"
CBMC_WAVE37_PATH = ROOT / "dev/refactoring/modern-c/models/cbmc/wave37_cached_ctx_zero_bounce_chunk_inline_satb_pso.c"
MATRIX_ORG_PATH = ROOT / "dev/refactoring/modern-c/amp1-amp4-adversarial-verification-matrix.org"
BLUEPRINT_ORG_PATH = ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
ALGO_TEST_PATH = ROOT / "tests/test_amplification_algorithms.py"


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


class ModernGcEvidenceChainTests(unittest.TestCase):
    def test_chain_covers_every_locked_paper_with_matching_sha_and_notes(self):
        chain = json.loads(CHAIN_PATH.read_text())
        self.assertEqual("gambit-smp-paper-evidence-chain.v1", chain["schema"])

        manifest = json.loads(MANIFEST_PATH.read_text())["papers"]
        pins = papers.paper_pins(LOCK_PATH, manifest)

        chain_ids = [entry["id"] for entry in chain["lockedPapers"]]
        self.assertEqual(len(set(chain_ids)), len(chain_ids))
        self.assertEqual(set(pins), set(chain_ids))

        for entry in chain["lockedPapers"]:
            pin = pins[entry["id"]]
            self.assertEqual(pin["pdfSha256"], entry["pdfSha256"])
            self.assertEqual(pin["notes"], entry["notes"])
            self.assertEqual("chapter_complete", entry["readStatus"])
            self.assertTrue((ROOT / entry["notes"]).is_file())
            self.assertTrue(entry["adopted"].strip())
            self.assertTrue(entry["non_import"].strip())
            self.assertTrue(entry["native_acceptance_gate"].strip())

    def test_all_referenced_formal_symbols_and_vendor_anchors_exist(self):
        chain = json.loads(CHAIN_PATH.read_text())
        sysml_text = SYSML_PATH.read_text()
        quint_text = QUINT_PATH.read_text()
        lean_text = LEAN_PATH.read_text()
        cbmc_text = CBMC_PATH.read_text()

        # Zero sorry in Lean proof file
        self.assertIsNone(re.search(r"\bsorry\b", lean_text))

        # SysML admission gate tracks Phase A/B/C merge (c1d51213) and Amp-1 native implementation
        self.assertIn("requirement def AmpWaveAdmissionLaw", sysml_text)
        self.assertIn("attribute :>> phaseABCStabilized = true;", sysml_text)
        self.assertIn("attribute :>> amp1ImplementationAdmitted = true;", sysml_text)

        for entry in chain["lockedPapers"]:
            for req in entry["sysml_requirements"]:
                self.assertRegex(
                    sysml_text,
                    rf"\brequirement\s+def\s+{re.escape(req)}\b",
                    f"missing SysML requirement {req} referenced by {entry['id']}",
                )
            for qrun in entry["quint_obligations"]:
                self.assertRegex(
                    quint_text,
                    rf"\brun\s+{re.escape(qrun)}\b",
                    f"missing Quint run {qrun} referenced by {entry['id']}",
                )
            for thm in entry["lean_theorems"]:
                self.assertRegex(
                    lean_text,
                    rf"\btheorem\s+{re.escape(thm)}\b",
                    f"missing Lean theorem {thm} referenced by {entry['id']}",
                )
            for macro in entry["cbmc_contracts"]:
                self.assertRegex(
                    cbmc_text,
                    rf"\b{re.escape(macro)}\b",
                    f"missing CBMC mutant macro {macro} referenced by {entry['id']}",
                )
            for anchor in entry["vendor_anchors"]:
                self.assertTrue(
                    (ROOT / anchor).is_file(),
                    f"missing vendor anchor {anchor} referenced by {entry['id']}",
                )

    def test_verification_receipt_digests_match_live_files_and_preserve_honesty_boundaries(self):
        receipt = json.loads(RECEIPT_PATH.read_text())
        self.assertEqual("gambit-smp-amplification-verification-receipt.v1", receipt["schema"])

        # Honesty boundaries: Phase A/B/C merged & Amp-1 native Cuts 1A-1C verified on core PBT/LBO,
        # while full nativeRuntimeAdmitted and releaseAdmitted remain strictly false until full TSan/Gerbil/END_OF_CONT closure
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])
        self.assertTrue(receipt["admissionBoundaries"]["phaseABCPrerequisiteSatisfied"])
        self.assertTrue(receipt["admissionBoundaries"]["amp1ImplementationAdmitted"])
        self.assertEqual(36, receipt["verificationResults"]["nativeAmp1RuntimeVerification"]["coreGcAndSrfi230Pbt"]["passed"])
        self.assertEqual(36, receipt["verificationResults"]["nativeAmp2RuntimeVerification"]["coreGcAndSrfi230Pbt"]["passed"])
        self.assertEqual(36, receipt["verificationResults"]["nativeAmp3RuntimeVerification"]["coreGcAndSrfi230Pbt"]["passed"])
        self.assertEqual(50, receipt["verificationResults"]["nativeAmp3RuntimeVerification"]["c14P8ZeroCrashStress"]["v5Passed"])
        self.assertEqual(20, receipt["verificationResults"]["nativeAmp3RuntimeVerification"]["c14P8ZeroCrashStress"]["v6FinalPassed"])
        self.assertEqual(36, receipt["verificationResults"]["nativeAmp4RuntimeVerification"]["coreGcAndSrfi230Pbt"]["passed"])
        self.assertEqual(20, receipt["verificationResults"]["nativeAmp4RuntimeVerification"]["c14P8ZeroCrashStress"]["passed"])
        self.assertEqual(6, receipt["verificationResults"]["nativeAmp4RuntimeVerification"]["adversarialVerify"]["passed"])

        # Wave 5 native runtime hardening, TSan/ASan+UBSan qualification, and 104/104 unified matrix
        w5 = receipt["verificationResults"]["nativeRuntimeHardeningAndSanitizerQualification"]
        self.assertEqual(10, w5["nativeClangTsan"]["passed"])
        self.assertEqual(0, w5["nativeClangTsan"]["totalWarnings"])
        self.assertEqual(10, w5["nativeClangAsanUbsan"]["passed"])
        self.assertEqual(0, w5["nativeClangAsanUbsan"]["totalAsanErrors"])
        self.assertEqual(0, w5["nativeClangAsanUbsan"]["totalUbsanErrors"])
        self.assertEqual(104, w5["unifiedMulticoreMatrix"]["totalPassed"])
        self.assertEqual(104, w5["unifiedMulticoreMatrix"]["totalCases"])

        # Wave 6 remembered-set parallelism, gc_is_dest race fix, 11/11 TSan/ASan, 108/108 matrix, and Gerbil v0.19 SMP build+audit
        w6 = receipt["verificationResults"]["wave6RememberedSetAndGerbilQualification"]
        self.assertEqual(11, w6["nativeClangTsan"]["passed"])
        self.assertEqual(0, w6["nativeClangTsan"]["totalWarnings"])
        self.assertEqual(11, w6["nativeClangAsanUbsan"]["passed"])
        self.assertEqual(0, w6["nativeClangAsanUbsan"]["totalAsanErrors"])
        self.assertEqual(0, w6["nativeClangAsanUbsan"]["totalUbsanErrors"])
        self.assertEqual(108, w6["unifiedMulticoreMatrix"]["totalPassed"])
        self.assertEqual(108, w6["unifiedMulticoreMatrix"]["totalCases"])
        self.assertEqual(8, w6["gerbilV019SmpQualification"]["buildStagesPassed"])
        self.assertEqual(8, w6["gerbilV019SmpQualification"]["buildStagesTotal"])
        self.assertTrue(w6["gerbilV019SmpQualification"]["originalGerbilSourceUnchanged"])
        self.assertEqual(45, w6["gerbilV019SmpQualification"]["smpQualification"]["p4Passed"])
        self.assertEqual(45, w6["gerbilV019SmpQualification"]["smpQualification"]["p12Passed"])
        self.assertEqual(0, w6["gerbilV019SmpQualification"]["smpSpecificFailures"])

        # Every tracked artifact SHA-256 digest in the receipt must match the file on disk
        artifacts = receipt["artifactSha256"]
        self.assertGreaterEqual(len(artifacts), 15)
        for rel_path, expected_sha in artifacts.items():
            full_path = ROOT / rel_path
            self.assertTrue(full_path.is_file(), f"receipt artifact missing: {rel_path}")
            self.assertRegex(expected_sha, r"^[0-9a-f]{64}$")
            self.assertEqual(
                expected_sha,
                sha256_file(full_path),
                f"SHA-256 drift detected for {rel_path}; regenerate receipt after edits",
            )

        # Every PDF digest in receipt matches the additive lock
        lock_pins = {p["id"]: p["pdfSha256"] for p in json.loads(LOCK_PATH.read_text())["papers"]}
        self.assertEqual(lock_pins, receipt["lockedPdfSha256"])

    def test_non_pdf_backlog_disjoint_from_locked_papers_and_legacy_lock(self):
        chain = json.loads(CHAIN_PATH.read_text())
        locked_ids = {p["id"] for p in chain["lockedPapers"]}
        legacy_ids = {p["id"] for p in json.loads((ROOT / "evidence/papers.lock.json").read_text())["papers"]}
        backlog_ids = {p["id"] for p in chain["remainingNonPdfBacklog"]}

        self.assertEqual(set(), locked_ids & legacy_ids)
        self.assertEqual(set(), locked_ids & backlog_ids)
        self.assertEqual(set(), legacy_ids & backlog_ids)
        for item in chain["remainingNonPdfBacklog"]:
            self.assertIn(
                item["status"],
                ("metadata_only_paywalled", "metadata_only_tls_unreachable", "external_html_spec"),
            )

    def test_round2_deep_adversarial_models_and_matrix_symbols_exist(self):
        sysml_deep = SYSML_DEEP_PATH.read_text()
        quint_deep = QUINT_DEEP_PATH.read_text()
        lean_deep = LEAN_DEEP_PATH.read_text()
        cbmc_deep = CBMC_DEEP_PATH.read_text()
        matrix_org = MATRIX_ORG_PATH.read_text()
        algo_tests = ALGO_TEST_PATH.read_text()

        # Zero sorry in upgraded Lean 4 N-heap & deep proofs file
        self.assertIsNone(re.search(r"\bsorry\b", lean_deep))

        # Round-2 SysML v2 package & all 6 deep requirement defs
        self.assertIn("package GambitAmpAlgorithmsAndAdversarial", sysml_deep)
        for req in (
            "LocalEscapeBlackAllocAndEqIdentityLaw",
            "RadixDirectoryPublishAndQuiescentRetireLaw",
            "PrefetchRingAddrmapTerminationLaw",
            "ChaseLevWeakMemoryFenceLaw",
            "StaticGenDirtyBarrierAndOverflowImmixLaw",
            "MemBalancerAdversarialBurstSafetyLaw",
        ):
            self.assertRegex(sysml_deep, rf"\brequirement\s+def\s+{re.escape(req)}\b")
            self.assertIn(req, matrix_org)

        # Round-2 Quint V2 deep protocol runs (1 happy path + 8 mutation-killers)
        for qrun in (
            "happyPathDeepProtocolsTest",
            "mutant1LocalPromoteUnmarkedDuringSatbTest",
            "mutant2DuplicateLocalRootBreaksEqTest",
            "mutant3EscapeBudgetExhaustedWithoutFallbackTest",
            "mutant4RadixPublishWithoutInitTest",
            "mutant5RetireMsectionWhileReaderActiveTest",
            "mutant6MarkTerminatesWithNonEmptyAddrmapOrRingTest",
            "mutant7StaticMutationWithoutDirtyBarrierTest",
            "mutant8OverflowOverwritesLiveOrPinnedLineTest",
        ):
            self.assertRegex(quint_deep, rf"\brun\s+{re.escape(qrun)}\b")

        # Round-2 Lean 4 unbounded N-heap + deep protocol theorems
        for thm in (
            "membalancer_n_heap_cauchy_schwarz_optimality",
            "mark_work_conservation_stack_to_ring",
            "mark_work_conservation_stack_to_addrmap",
            "mark_termination_requires_all_three_empty",
            "local_promote_preserves_satb_black",
            "forwarding_preserves_scheme_eq_identity",
            "radix_two_level_index_bijection",
            "static_dirty_barrier_preserves_nonstatic_child",
            "immix_overflow_disjoint_from_recycled_live",
        ):
            self.assertRegex(lean_deep, rf"\btheorem\s+{re.escape(thm)}\b")

        # Round-2 CBMC PSO 5 weak-memory mutants
        for macro in (
            "MUTANT_CHASE_LEV_DROP_PUSH_RELEASE",
            "MUTANT_CHASE_LEV_DROP_TAKE_FENCE",
            "MUTANT_CHASE_LEV_DROP_STEAL_FENCE",
            "MUTANT_RADIX_DROP_PUBLISH_FENCE",
            "MUTANT_LOCAL_PROMOTE_UNMARKED_SATB",
        ):
            self.assertIn(macro, cbmc_deep)
            self.assertIn(macro, matrix_org)

        # All 8 executable algorithm verifiers/fuzzers referenced in the matrix exist
        for fn in (
            "test_membalancer_8proc_adversarial_pareto",
            "test_ocaml5_prefetch_ring_and_addrmap_completeness",
            "test_immix_multihole_and_overflow_allocator",
            "test_lxr_satb_and_line_epoch_adversarial_fuzzer",
            "test_stack_watermark_with_multishot_callcc_fuzzer",
            "test_escape_forwarding_preserves_eq_identity",
            "test_radix_two_level_bijection_and_retire",
            "test_static_gen_dirty_barrier_fuzzer",
        ):
            self.assertRegex(algo_tests, rf"\bdef\s+{re.escape(fn)}\b")
            self.assertIn(fn, matrix_org)

    def test_round3_amp1_cut_amp4_formal_and_c23_symbols_exist(self):
        sysml_amp4 = SYSML_AMP4_PATH.read_text()
        quint_amp4 = QUINT_AMP4_PATH.read_text()
        lean_amp4 = LEAN_AMP4_PATH.read_text()
        cbmc_amp4 = CBMC_AMP4_PATH.read_text()
        blueprint = BLUEPRINT_ORG_PATH.read_text()

        # Zero sorry in Amp-4 Lean 4 proof module
        self.assertIsNone(re.search(r"\bsorry\b", lean_amp4))

        # Round-3 SysML v2 package & all 4 requirement defs
        self.assertIn("package GambitAmp4PacingRefcAndAmp1Cut", sysml_amp4)
        for req in (
            "Amp1DropInC23CutLaw",
            "OffHeapImmutableRefcBinaryLaw",
            "GlobalMajorPacingAndPhantomBytesLaw",
            "LboMulticoreAdmissionGateLaw",
        ):
            self.assertRegex(sysml_amp4, rf"\brequirement\s+def\s+{re.escape(req)}\b")

        # Round-3 Quint V2 Amp-4 runs (1 happy path + 6 mutation-killers)
        for qrun in (
            "happyPathAmp4PacingAndRefcTest",
            "mutant1RefcFreeWhileReaderAliveTest",
            "mutant2MutableBinarySharedOffHeapTest",
            "mutant3RefcDropWithoutReleaseFenceTest",
            "mutant4AllocExceedsLimitWithoutWorkSliceTest",
            "mutant5PhantomBytesIgnoredOomTest",
            "mutant6PacingCounterNonAtomicDriftTest",
        ):
            self.assertRegex(quint_amp4, rf"\brun\s+{re.escape(qrun)}\b")

        # Round-3 Lean 4 Amp-4 theorems
        for thm in (
            "refc_positive_blocks_free",
            "refc_zero_implies_unique_last_drop",
            "immutable_tag_required_for_offheap_share",
            "pacing_step_preserves_invariant",
            "pacing_rate_guarantees_mark_completion_before_limit",
            "phantom_bytes_included_prevents_hidden_rss_overflow",
            "ignoring_phantom_bytes_permits_arbitrary_rss_overflow",
            "lbo_pareto_dominance_transitive",
            "lbo_pareto_dominance_asymmetric",
        ):
            self.assertRegex(lean_amp4, rf"\btheorem\s+{re.escape(thm)}\b")

        # Round-3 CBMC PSO 4 weak-memory mutants
        for macro in (
            "MUTANT_REFC_DROP_WITHOUT_RELEASE",
            "MUTANT_REFC_FREE_WITHOUT_ACQUIRE",
            "MUTANT_REFC_MUTATE_SHARED_BINARY",
            "MUTANT_PACING_NONATOMIC_WORK_PUBLISH",
        ):
            self.assertIn(macro, cbmc_amp4)
            self.assertIn(macro, blueprint)

        # Native Amp-4 runtime C23 anchors exist in vendor/gambit
        refc_src = (ROOT / "vendor/gambit/lib/_mem/refc-binary.inc").read_text()
        cm_src = (ROOT / "vendor/gambit/lib/_mem/concurrent-major.inc").read_text()
        for sym in (
            "___gc_register_phantom_bytes",
            "___gc_refc_bin_create",
            "___gc_refc_bin_share",
            "___gc_refc_bin_freeze",
            "___gc_refc_bin_release",
            "___gc_refc_bin_wrap",
            "___REFC_BIN_FLAG_IMMUTABLE",
        ):
            self.assertIn(sym, refc_src)
        for sym in (
            "gc_major_pace_alloc_words",
            "gc_pacing_sample_mutator",
            "gc_pacing_on_major_gc",
            "___gc_pacing_stats",
        ):
            self.assertIn(sym, cm_src)

        # Wave 5 native C23 TSan/UBSan hardening anchors exist in vendor/gambit
        stk_ops = (ROOT / "vendor/gambit/include/_gambit/stack_operations.h.in").read_text()
        self.assertIn("fp[-___CAST(___SSIZE_T,(fpo))]", stk_ops)
        gvm_ops = (ROOT / "vendor/gambit/include/_gambit/gvm_operations.h.in").read_text()
        self.assertIn("#define ___VECTORREF(v,i)___WORD_LOAD_RELAXED(", gvm_ops)
        setup_src = (ROOT / "vendor/gambit/lib/setup.c").read_text() + "\n" + "\n".join(
            p.read_text() for p in sorted((ROOT / "vendor/gambit/lib/_setup").glob("*.inc"))
        )
        self.assertIn("__atomic_compare_exchange_n (&___GSTATE->setup_params.debug_settings", setup_src)
        rc_alloc = (ROOT / "vendor/gambit/lib/_mem/rc-allocation.inc").read_text()
        self.assertIn("___WORD_STORE_RELAXED(&___rest_before_collect_pops", rc_alloc)
        parallel_dir = ROOT / "vendor/gambit/lib/gambit/parallel"
        parallel_src = "\n".join(
            (parallel_dir / fname).read_text()
            for fname in ("parallel.scm", "deque.scm", "atomics.scm")
            if (parallel_dir / fname).is_file()
        )
        self.assertTrue(
            "(atomic-fxbox-set! (macro-work-stealing-deque-bottom q) (##fx+ b 1) 'release)" in parallel_src
            or (
                "(%fxatom-store-rel! bot-box (##fx+ b 1))" in parallel_src
                and "(atomic-fxbox-set! box val 'release)" in parallel_src
            ),
            "parallel.scm deque-push-bottom! must publish bottom with release ordering",
        )

        # Wave 6 remembered-set card-map, value-aware write barrier, and gc_is_dest Release-Acquire anchors
        cfg_src = (ROOT / "vendor/gambit/lib/_mem/configuration.inc").read_text()
        self.assertIn("___STILL_FLAG_CARD_MAP", cfg_src)
        self.assertIn("still_card_bitmap_words", cfg_src)
        gen_src = (ROOT / "vendor/gambit/lib/_mem/generational.inc").read_text()
        self.assertIn("___gc_write_barrier_slow_val", gen_src)
        self.assertIn("scan_mature_still_card_strip", gen_src)
        self.assertIn("__atomic_load_n(&sec->gc_is_dest, __ATOMIC_ACQUIRE)", gen_src)
        hs_src = (ROOT / "vendor/gambit/lib/_mem/heap-sections.inc").read_text()
        self.assertIn("__atomic_store_n(&section->gc_is_dest, new_dest, __ATOMIC_RELEASE)", hs_src)
        cr_src = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        self.assertIn("__atomic_load_n(&section->gc_is_dest, __ATOMIC_ACQUIRE)", cr_src)
        cp_src = (ROOT / "vendor/gambit/lib/_mem/copy-planning.inc").read_text()
        self.assertIn("fast_minor_pre_nb", cp_src)

        # Wave 7 CBMC PSO weak-memory mutants + native OS futex, spare pool, and GEN_STATIC anchors
        cbmc_w7 = CBMC_WAVE7_PATH.read_text()
        for macro in (
            "MUTANT_FUTEX_DROP_WAKE_FENCE",
            "MUTANT_FUTEX_DROP_WAITER_SEQ_CST",
            "MUTANT_STATIC_CLEAR_DIRTY_WITH_NONSTATIC_REF",
            "MUTANT_STATIC_SKIP_MATURE_WRITE_BARRIER",
        ):
            self.assertIn(macro, cbmc_w7)
            self.assertIn(macro, blueprint)

        life_h = (ROOT / "vendor/gambit/lib/lifecycle.h").read_text()
        self.assertIn("___gc_futex_wait_u32", life_h)
        self.assertIn("___gc_futex_wake_all_u32", life_h)
        ms_h = (ROOT / "vendor/gambit/include/_gambit/memory_state.h.in").read_text()
        for sym in (
            "major_static_gen",
            "major_survive_count",
            "static_major_dirty",
            "msection_spare_head_",
            "nb_msections_static_",
            "major_static_skipped_sections_",
        ):
            self.assertIn(sym, ms_h)
        mv_src = (ROOT / "vendor/gambit/lib/_mem/movable-sections.inc").read_text()
        for sym in ("msection_spare_pool_pop", "msection_spare_pool_push", "msection_spare_pool_purge", "MADV_FREE_REUSABLE"):
            self.assertIn(sym, mv_src)
        obj_src = (ROOT / "vendor/gambit/lib/_mem/object-scanning.inc").read_text()
        self.assertIn("has_reached_gc_hash_tables", obj_src)
        for sym in ("major_scan_dirty_static_section", "major_initial_mark_seed_static_dirty_parallel"):
            self.assertIn(sym, cm_src)

        receipt = json.loads(RECEIPT_PATH.read_text())
        w7 = receipt["verificationResults"]["wave7FutexBarrierZeroMmapAndStaticGen"]
        self.assertEqual(w7["cbmcWave7PsoSafe"]["status"], "VERIFICATION_SUCCESSFUL")
        self.assertEqual(w7["cbmcWave7PsoMutants"]["killed"], 4)
        self.assertEqual(w7["runtimeTsanQualification"]["passed"], 12)
        self.assertEqual(w7["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w7["runtimeAsanUbsanQualification"]["passed"], 12)
        self.assertEqual(w7["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w7["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w7["unifiedMulticoreMatrixAndStress"]["passed"], 112)

        # Wave 8 CBMC PSO weak-memory mutants + native lock-free concurrent, futex sync, anti-convoy ticketlock, and C23 atomic header anchors
        cbmc_w8 = CBMC_WAVE8_PATH.read_text()
        for macro in (
            "MUTANT_SEGQ_DROP_SLOT_RELEASE",
            "MUTANT_SEGQ_DROP_NEXT_RELEASE",
            "MUTANT_SYNCBAR_DROP_WAKE_FENCE",
            "MUTANT_SYNCBAR_DROP_PAYLOAD_RELEASE",
        ):
            self.assertIn(macro, cbmc_w8)
            self.assertIn(macro, blueprint)

        ps_h = (ROOT / "vendor/gambit/include/_gambit/processor_state.h.in").read_text()
        for sym in ("sync_futex_seq", "sync_futex_waiters"):
            self.assertIn(sym, ps_h)
            self.assertIn(sym, setup_src)
        self.assertIn("sync_bar_out_sop", life_h)
        self.assertIn("sync_bar_waiters", life_h)
        self.assertIn("sync_bar_out_sop[slot]", setup_src)
        self.assertIn("___GC_MSECTION_SPARE_MAX", mv_src)
        self.assertIn("___GC_MSECTION_SPARE_MIN", mv_src)
        obj_acc = (ROOT / "vendor/gambit/include/_gambit/object_access.h.in").read_text()
        self.assertIn("___WORD_STORE_RELAXED(&___hp[0],___MAKE_HD_WORDS(n,___sVECTOR))", obj_acc)
        conc_src = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        for sym in ("%lfq-enq-fast!", "%lfq-deq-fast!", "%ct-fast-fixnum-ref", "%ws-pop-raw!", "%ws-steal-raw!"):
            self.assertIn(sym, conc_src)

        w8 = receipt["verificationResults"]["wave8LockFreeConcurrentAndSyncFutex"]
        self.assertEqual(w8["cbmcWave8PsoSafe"]["status"], "VERIFICATION_SUCCESSFUL")
        self.assertEqual(w8["cbmcWave8PsoMutants"]["killed"], 4)
        self.assertEqual(w8["runtimeTsanQualification"]["passed"], 13)
        self.assertEqual(w8["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w8["runtimeAsanUbsanQualification"]["passed"], 13)
        self.assertEqual(w8["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w8["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w8["unifiedMulticoreMatrixAndStress"]["passed"], 116)

        # Wave 9 CBMC PSO weak-memory mutants + native O(1) direct global binding, 256-bit primitive override bloom,
        # inline concurrent/SRFI-230 macros, and blocking-FFI unpark conditional broadcast anchors
        cbmc_w9 = CBMC_WAVE9_PATH.read_text()
        for macro in (
            "MUTANT_DIR_DROP_PUBLISH_RELEASE",
            "MUTANT_PAGE_DROP_ENTRY_RELEASE",
            "MUTANT_PRIM_SET_OVERRIDE_BEFORE_CELL",
            "MUTANT_FFI_SKIP_BROADCAST_WHEN_BLOCKING",
        ):
            self.assertIn(macro, cbmc_w9)
            self.assertIn(macro, blueprint)

        np_h = (ROOT / "vendor/gambit/include/_gambit/native_platform.h.in").read_text()
        for sym in ("direct_cap", "prim_override_bits"):
            self.assertIn(sym, np_h)
        de_h = (ROOT / "vendor/gambit/include/_gambit/declarations_end.h.in").read_text()
        for sym in ("___BINDING_NOINLINE", "direct_cap", "prim_override_bits"):
            self.assertIn(sym, de_h)
        gs_inc = (ROOT / "vendor/gambit/lib/_mem/global-storage.inc").read_text()
        for sym in ("___GLOBAL_DIRECT_MAX_PAGES", "direct_cap"):
            self.assertIn(sym, gs_inc)
        gb_inc = (ROOT / "vendor/gambit/lib/_mem/global-bindings.inc").read_text()
        self.assertIn("prim_override_bits", gb_inc)
        self.assertIn("sync_op_state_u32", life_h)
        self.assertIn("sync_op_state_u32", setup_src)
        self.assertIn("sync_block_new_parks > 0", setup_src)
        for sym in ("macro-lf-queue-head", "macro-ws-deque-top"):
            self.assertIn(sym, conc_src)
        srfi230_src = (ROOT / "vendor/gambit/lib/srfi/230/230.scm").read_text()
        for sym in ("macro-order->code", "macro-raw-fx-load", "macro-raw-slot-cas!"):
            self.assertIn(sym, srfi230_src)

        w9 = receipt["verificationResults"]["wave9DirectBindingAndInlineConcurrent"]
        self.assertEqual(w9["cbmcWave9PsoSafe"]["status"], "VERIFICATION_SUCCESSFUL")
        self.assertEqual(w9["cbmcWave9PsoMutants"]["killed"], 4)
        self.assertEqual(w9["runtimeTsanQualification"]["passed"], 14)
        self.assertEqual(w9["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w9["runtimeAsanUbsanQualification"]["passed"], 14)
        self.assertEqual(w9["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w9["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w9["unifiedMulticoreMatrixAndStress"]["passed"], 120)

        # Wave 10 CBMC PSO weak-memory mutants + native inline_pages[32], relaxed bloom, universal inline
        # ___group_demand_commit, zero-call ___rest_hooks_gate fast path, packed scan_state GC chunk-stealing,
        # and fast selective-evacuation minor admission anchors
        cbmc_w10 = CBMC_WAVE10_PATH.read_text()
        for macro in (
            "MUTANT_INLINE_PAGE_DROP_RELEASE",
            "MUTANT_PRIM_BLOOM_DROP_RELEASE",
            "MUTANT_REST_GATE_CLEAR_WHILE_ARMED",
            "MUTANT_GC_STEAL_DROP_CHUNK_RELEASE",
            "MUTANT_GC_STEAL_RESURRECT_AFTER_ZERO",
        ):
            self.assertIn(macro, cbmc_w10)
            self.assertIn(macro, blueprint)

        for sym in ("___GLOBAL_INLINE_PAGES", "inline_pages"):
            self.assertIn(sym, np_h)
            self.assertIn(sym, de_h)
        for sym in ("___binding_glo_slow", "___binding_prm_slow"):
            self.assertIn(sym, de_h)
        rp_h = (ROOT / "vendor/gambit/include/_gambit/runtime_protocols.h.in").read_text()
        self.assertIn("___LBLCOUNT < 4000", rp_h)
        self.assertIn("___group_demand_commit", rp_h)
        for sym in ("___rest_hooks_gate", "___rest_fast_grant_fits_inline"):
            self.assertIn(sym, life_h)
        self.assertIn("___rest_hooks_gate", rc_alloc)
        coll_h = (ROOT / "vendor/gambit/lib/collector.h").read_text()
        self.assertIn("scan_state", coll_h)
        self.assertIn("scan_state", hs_src)
        cr_round = (ROOT / "vendor/gambit/lib/_mem/collection-round.inc").read_text()
        self.assertIn("scan_state", cr_round)
        self.assertIn("continue_steal", cr_round)
        self.assertIn("evac_selective", cp_src)

        w10 = receipt["verificationResults"]["wave10InlineBindingRestAndGcSteal"]
        self.assertEqual(w10["cbmcWave10PsoSafe"]["status"], "VERIFICATION_SUCCESSFUL")
        self.assertEqual(w10["cbmcWave10PsoMutants"]["killed"], 5)
        self.assertEqual(w10["runtimeTsanQualification"]["passed"], 15)
        self.assertEqual(w10["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w10["runtimeAsanUbsanQualification"]["passed"], 15)
        self.assertEqual(w10["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w10["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w10["unifiedMulticoreMatrixAndStress"]["passed"], 124)

        # Wave 11 CBMC PSO weak-memory mutants + native 256-page inline globals, lock-free COW flat vector
        # buckets + zero-alloc empty values, zero-closure gsc call-with-values expansion, dual-cache Minor GC
        # mature_skip, progress-aware backoff ticketlock, and atomic rest reload/claim counters
        cbmc_w11 = CBMC_WAVE11_PATH.read_text()
        for macro in (
            "MUTANT_INLINE256_DROP_RELEASE",
            "MUTANT_COW_BUCKET_DROP_RELEASE",
            "MUTANT_COW_BUCKET_MUTATE_IN_PLACE",
            "MUTANT_TICKET_DROP_UNLOCK_RELEASE",
            "MUTANT_MATURE_CACHE_SKIP_SATB_SHADE",
        ):
            self.assertIn(macro, cbmc_w11)
            self.assertIn(macro, blueprint)

        self.assertIn("#define ___GLOBAL_INLINE_PAGES 256", np_h)
        for sym in ("%empty-values-2", "%ct-empty-bucket", "%ct-vec-copy-range!", "%ct-vec-replace-at", "%ct-vec-delete"):
            self.assertIn(sym, conc_src)
        prims_dir = ROOT / "vendor/gambit/gsc/_prims"
        prims_scm = (ROOT / "vendor/gambit/gsc/_prims.scm").read_text() + (
            "".join(p.read_text() for p in sorted(prims_dir.glob("*.scm")))
            if prims_dir.is_dir() else ""
        )
        self.assertIn("make-call-with-values-expander", prims_scm)
        for sym_pair in (
            ("mature_skip_section_", "mature_skip_secs_"),
            ("mature_skip_base_", "mature_skip_bases_"),
            ("mature_skip_epoch_", "mature_skip_epoch_"),
        ):
            self.assertTrue(any(s in coll_h for s in sym_pair))
            self.assertTrue(any(s in hs_src for s in sym_pair))
            self.assertTrue(any(s in cr_src for s in (*sym_pair, "mature_radix_lookup_ro")))
        self.assertIn("___last_cur", gvm_ops)
        self.assertIn("___WORD_FETCH_ADD_RELAXED(&___rest_resume_reloads, 1)", rc_alloc)
        self.assertIn("___WORD_FETCH_ADD_RELAXED(&___rest_ready_claims, 1)", rc_alloc)

        w11 = receipt["verificationResults"]["wave11Inline256CowBucketCwvAndMatureCache"]
        self.assertEqual(w11["cbmcWave11PsoSafe"]["status"], "VERIFICATION_SUCCESSFUL")
        self.assertEqual(w11["cbmcWave11PsoMutants"]["killed"], 5)
        self.assertEqual(w11["runtimeTsanQualification"]["passed"], 16)
        self.assertEqual(w11["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w11["runtimeAsanUbsanQualification"]["passed"], 16)
        self.assertEqual(w11["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w11["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w11["unifiedMulticoreMatrixAndStress"]["passed"], 128)

        # Wave 12 CBMC PSO weak-memory mutants + native forced-inline bindings, 504-slot single-vector
        # ___UNB2 sentinel MPMC queue, relaxed-peek Chase-Lev + 128-byte padded SRFI-230 boxes,
        # and target-first / local-nursery generational write barrier anchors
        cbmc_w12 = CBMC_WAVE12_PATH.read_text()
        for macro in (
            "MUTANT_LFQ_SENTINEL_DROP_RELEASE",
            "MUTANT_LFQ_CLEAR_TO_FALSE_NOT_SENTINEL",
            "MUTANT_CHASE_LEV_DROP_SEQ_CST_FENCE",
            "MUTANT_CHASE_LEV_DROP_PUSH_RELEASE",
            "MUTANT_WB_SKIP_LOCAL_NURSERY_CARD",
        ):
            self.assertIn(macro, cbmc_w12)
            self.assertIn(macro, blueprint)

        self.assertIn("static inline __attribute__((always_inline))", de_h)
        for sym in ("%lfq-slot-empty", "___UNB2", "t_peek < b_peek"):
            self.assertIn(sym, conc_src)
        self.assertIn("(##make-vector 16 0)", srfi230_src)
        self.assertIn("val_in_local_nursery", gen_src)

        w12 = receipt["verificationResults"]["wave12AlwaysInlineSentinelMpmcChaseLevAndTargetFirstWb"]
        self.assertEqual(w12["cbmcWave12PsoSafe"]["status"], "VERIFICATION_SUCCESSFUL")
        self.assertEqual(w12["cbmcWave12PsoMutants"]["killed"], 5)
        self.assertEqual(w12["runtimeTsanQualification"]["passed"], 17)
        self.assertEqual(w12["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w12["runtimeAsanUbsanQualification"]["passed"], 17)
        self.assertEqual(w12["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w12["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w12["unifiedMulticoreMatrixAndStress"]["passed"], 132)

        # Wave 13 CBMC PSO weak-memory mutants + native 256-slot cache-line-permuted FAA MPMC queue,
        # owner-private cached_top Chase-Lev, raw_marks/parked fast_minor_admitted, core-library
        # inline demand/bindings/rest helpers, and min_heap-bounded SMP active nursery anchors
        cbmc_w13 = CBMC_WAVE13_PATH.read_text()
        for macro in (
            "MUTANT_LCRQ_DROP_ENQ_RELEASE",
            "MUTANT_LCRQ_SKIP_CANCEL_RETRY",
            "MUTANT_LCRQ_DEQ_IGNORE_CLOSED_SEG",
            "MUTANT_CL_STALE_CACHED_TOP_OVERWRITE",
            "MUTANT_FAST_MINOR_OMIT_RAW_SPAN_BOUND",
        ):
            self.assertIn(macro, cbmc_w13)
            self.assertIn(macro, blueprint)

        for sym in ("___DELETED", "bvec[1]"):
            self.assertIn(sym, conc_src)
        self.assertTrue(
            "((t & 15) << 4) | (t >> 4)" in conc_src
            or "((t & 15) * 28) + (t >> 4)" in conc_src
            or "___conc_lfq_phys_slot(t)" in conc_src
            or "___conc_lfq_phys_slot_cl28(t)" in conc_src
            or "___conc_lfq_phys_slot_cl28_fast(t)" in conc_src
            or "___conc_lfq_phys_slot_cl28_fast(___INT(t_raw))" in conc_src
        )
        self.assertTrue(
            "raw_span" in cp_src
            or "cl->raw_stack_count" in cp_src
            or "cl->raw_marks" in cp_src
        )
        self.assertIn("cl->parked_words", cp_src)
        self.assertIn("defined(___LIBRARY) && defined(__OPTIMIZE__)", rp_h)
        self.assertIn("defined(___LIBRARY) && defined(__OPTIMIZE__)", de_h)
        self.assertIn("___REST_FAST_INLINE", life_h)
        cap_src = (ROOT / "vendor/gambit/lib/_mem/capacity-resize.inc").read_text()
        self.assertIn("___GSTATE->setup_params.min_heap > 0", cap_src)

        w13 = receipt["verificationResults"]["wave13LcrqFaaCachedChaseLevFastMinorAndLibInline"]
        self.assertEqual(w13["cbmcWave13PsoSafe"]["status"], "VERIFICATION_SUCCESSFUL")
        self.assertEqual(w13["cbmcWave13PsoMutants"]["killed"], 5)
        self.assertEqual(w13["runtimeTsanQualification"]["passed"], 18)
        self.assertEqual(w13["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w13["runtimeAsanUbsanQualification"]["passed"], 18)
        self.assertEqual(w13["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w13["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w13["unifiedMulticoreMatrixAndStress"]["passed"], 136)

        # Wave 14 CBMC PSO weak-memory mutants + immediate-fast-path / TTAS-pointer CAS,
        # minimal-hold bump_heap_section_for_demand + 1024-spin ticketlock, zero-global-lookup
        # immediate-sentinel concurrent queues, and object-disjoint remset card-run splitting
        cbmc_w14 = CBMC_WAVE14_PATH.read_text()
        for macro in (
            "MUTANT_TTAS_CAS_DROP_BARRIER_ORDER",
            "MUTANT_TTAS_CAS_SKIP_WB_ON_HIT",
            "MUTANT_TICKETLOCK_DROP_UNLOCK_RELEASE",
            "MUTANT_MPMC_ALIAS_FALSE_SENTINEL",
            "MUTANT_REMSET_SPLIT_UNSAFE_NONVECTOR",
        ):
            self.assertIn(macro, cbmc_w14)
            self.assertIn(macro, blueprint)

        self.assertIn("___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, slot))", rp_h)
        for sym in (
            "___MEM_ALLOCATED(___cv_val)||___MEM_ALLOCATED(___cv_old)",
            "___MEM_ALLOCATED(___cs_val)||___MEM_ALLOCATED(___cs_old)",
            "if (___spins < 1024)",
        ):
            self.assertIn(sym, gvm_ops)
        al_src = (ROOT / "vendor/gambit/lib/_mem/allocation-limits.inc").read_text()
        self.assertIn("ms=next_msection_without_locking(___ps, stack_msection);", al_src)
        self.assertIn("set_heap_msection_possibly_sharing_with_stack(___ps, ms);", al_src)
        for sym in (
            "%imm-sentinel-empty?",
            "%imm-sentinel-retry?",
            "macro-lf-queue-empty-ret",
            "macro-ws-deque-empty-ret",
        ):
            self.assertIn(sym, conc_src)
        for sym in ("remset_cards_split_safe", "___REMSET_CARD_RUN_TARGET"):
            self.assertIn(sym, gen_src)

        w14 = receipt["verificationResults"]["wave14TtasCasTicketlockRemsetSplitAndImmSentinel"]
        self.assertEqual(w14["cbmcWave14PsoSafe"]["status"], "VERIFICATION_SUCCESSFUL")
        self.assertEqual(w14["cbmcWave14PsoMutants"]["killed"], 5)
        self.assertEqual(w14["runtimeTsanQualification"]["passed"], 19)
        self.assertEqual(w14["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w14["runtimeAsanUbsanQualification"]["passed"], 19)
        self.assertEqual(w14["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w14["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w14["unifiedMulticoreMatrixAndStress"]["passed"], 140)

        # Wave 15 4-thread CBMC PSO weak-memory mutants + ARM64 NEON/8-wide homogeneous vector fill,
        # 128-byte cache-line isolated & single-load rest gate + register-cached fp_cur, TSan-clean
        # lock-free empty-runqueue ##thread-yield! with polite backoff, and constant-order SRFI-230 leaf lowering
        cbmc_w15 = CBMC_WAVE15_PATH.read_text()
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w15)
            self.assertIn(macro, blueprint)

        kernel_dir = ROOT / "vendor/gambit/lib/_kernel"
        kernel_scm = (ROOT / "vendor/gambit/lib/_kernel.scm").read_text() + (
            "".join(p.read_text() for p in sorted(kernel_dir.rglob("*.scm")))
            if kernel_dir.is_dir() else ""
        )
        kernel_c = (ROOT / "vendor/gambit/lib/_kernel.c").read_text()
        for sym in ("___init_f64_fill", "___init_f32_fill", "___rest_hooks_gate_closed()"):
            self.assertIn(sym, kernel_scm)
            self.assertIn(sym, kernel_c)
        self.assertIn("___rest_hooks_gate_cacheline_guard_", rc_alloc)
        aligned_alloc = (ROOT / "vendor/gambit/lib/_mem/aligned-allocation.inc").read_text()
        self.assertIn("still_slab_locks_", aligned_alloc)
        for sym in ("___rest_hooks_gate_closed_inline", "___rest_fast_grant_fits_gated_inline"):
            self.assertIn(sym, life_h)
        self.assertIn("___gc_atomic_slot_store_release", rp_h)
        thread_dir = ROOT / "vendor/gambit/lib/_thread"
        thread_hdr = (ROOT / "vendor/gambit/lib/_thread#.scm").read_text() + (
            "".join(
                p.read_text()
                for p in sorted(thread_dir.rglob("*.scm"))
                if "hdr-" in str(p.relative_to(thread_dir))
            )
            if thread_dir.is_dir() else ""
        )
        thread_scm = (ROOT / "vendor/gambit/lib/_thread.scm").read_text() + (
            "".join(p.read_text() for p in sorted(thread_dir.rglob("*.scm")))
            if thread_dir.is_dir() else ""
        )
        self.assertIn("macro-btq-leftmost-atomic-ref", thread_hdr)
        self.assertIn("___gc_atomic_slot_store_release", thread_hdr)
        self.assertIn("macro-btq-leftmost-atomic-ref", thread_scm)
        self.assertIn("___CPU_RELAX()", thread_scm)
        for sym in (
            "macro-dispatch-load-order",
            "macro-dispatch-store-order",
            "macro-dispatch-rmw-order",
            "macro-with-vector-index",
            "macro-raw-slot-store-void!",
            "macro-raw-flag-tas!",
        ):
            self.assertIn(sym, srfi230_src)

        w15 = receipt["verificationResults"]["wave15VectorFillRestGateLockFreeYieldAndSrfi230Leaf"]
        self.assertEqual(w15["cbmcWave15PsoSafe"]["status"], "VERIFICATION_SUCCESSFUL")
        self.assertEqual(w15["cbmcWave15PsoSafe"]["totalChecks"], 107)
        self.assertEqual(w15["cbmcWave15PsoSafe"]["failedChecks"], 0)
        self.assertEqual(w15["cbmcWave15PsoMutants"]["killed"], 5)
        self.assertEqual(w15["runtimeTsanQualification"]["passed"], 20)
        self.assertEqual(w15["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w15["runtimeAsanUbsanQualification"]["passed"], 20)
        self.assertEqual(w15["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w15["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w15["unifiedMulticoreMatrixAndStress"]["passed"], 144)

        # Wave 16 8-thread CBMC PSO weak-memory mutants + 3-state OS-futex alloc_mem_lock,
        # 94.7% smaller ___H___kernel stack frame with ___rest_key_scratch & overflow-free rest grant,
        # and zero-frame tail-check leaf concurrent.scm
        cbmc_w16 = CBMC_WAVE16_PATH.read_text()
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w16)
            self.assertIn(macro, blueprint)

        for sym in ("alloc_mem_futex_state_", "rest_key_scratch_", "rest_key_scratch_cap_"):
            self.assertIn(sym, ms_h)
        for sym in ("___gc_futex_wake_one_u32", "___gc_futex_mutex_lock", "___gc_futex_mutex_unlock", "___REST_KEY_SMALL_CAP", "___rest_key_scratch"):
            self.assertIn(sym, life_h)
        self.assertIn("___gc_futex_mutex_lock", cfg_src)
        self.assertIn("___rest_key_scratch", rc_alloc)
        self.assertTrue("key_vals_small" in kernel_scm or "rest_key_inline_" in kernel_scm)
        self.assertTrue("key_vals_small" in kernel_c or "rest_key_inline_" in kernel_c)
        self.assertIn("___rest_key_scratch", kernel_scm)
        self.assertIn("___rest_key_scratch", kernel_c)
        for sym in ("%lfq-enq-slow!", "%lfq-deq-retry!"):
            self.assertIn(sym, conc_src)

        w16 = receipt["verificationResults"]["wave16FutexAllocLockSmallKernelFrameAndLeafConcurrent"]
        self.assertEqual(w16["cbmcWave16PsoSafe"]["status"], "VERIFICATION_SUCCESSFUL")
        self.assertEqual(w16["cbmcWave16PsoSafe"]["threads"], 8)
        self.assertEqual(w16["cbmcWave16PsoSafe"]["totalChecks"], 28)
        self.assertEqual(w16["cbmcWave16PsoSafe"]["failedChecks"], 0)
        self.assertEqual(w16["cbmcWave16PsoMutants"]["killed"], 5)
        self.assertEqual(w16["runtimeTsanQualification"]["passed"], 22)
        self.assertEqual(w16["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w16["runtimeAsanUbsanQualification"]["passed"], 22)
        self.assertEqual(w16["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w16["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w16["unifiedMulticoreMatrixAndStress"]["passed"], 148)

        # Wave 17 8-thread CBMC PSO weak-memory mutants + OS-futex sync_part condvar & decoupled
        # sync_bar_lock, 4-barrier Minor GC fusion, zero-frame 3-arg leaf ws-deque & concurrent-table,
        # universal Acquire-TTAS CAS, atomic ___UNCHECKEDSTRUCTUREREF, and atomic major_remote_inbox.count
        cbmc_w17 = CBMC_WAVE17_PATH.read_text()
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w17)
            self.assertIn(macro, blueprint)

        for sym in (
            "___gc_futex_cond_wait",
            "___gc_futex_cond_bump_locked",
            "___gc_futex_cond_wake_all_unlocked",
            "sync_part_lock_u32",
            "sync_part_cv_seq_u32",
            "sync_bar_lock_u32",
        ):
            self.assertIn(sym, life_h)
        for sym in ("SYNC_PART_LOCK", "SYNC_PART_WAIT", "SYNC_BAR_LOCK"):
            self.assertIn(sym, setup_src)
        self.assertIn("%ct-ref-slow", conc_src)
        self.assertIn(
            "#define ___UNCHECKEDSTRUCTUREREF(x,i,type,proc)___WORD_LOAD_RELAXED(___FXINDX_WORD(___BODY_AS(x,___tSTRUCTURE),i))",
            gvm_ops,
        )
        self.assertIn("___WORD_STORE_RELEASE(&ib->count", cm_src)

        w17 = receipt["verificationResults"]["wave17FutexCondFusedMinorBarriersLeafStealAndTtasCas"]
        self.assertEqual(w17["cbmcWave17PsoSafe"]["status"], "VERIFICATION_SUCCESSFUL")
        self.assertEqual(w17["cbmcWave17PsoSafe"]["threads"], 8)
        self.assertEqual(w17["cbmcWave17PsoSafe"]["totalChecks"], 64)
        self.assertEqual(w17["cbmcWave17PsoSafe"]["failedChecks"], 0)
        self.assertEqual(w17["cbmcWave17PsoMutants"]["killed"], 5)
        self.assertEqual(w17["runtimeTsanQualification"]["passed"], 24)
        self.assertEqual(w17["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w17["runtimeAsanUbsanQualification"]["passed"], 24)
        self.assertEqual(w17["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w17["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w17["unifiedMulticoreMatrixAndStress"]["passed"], 152)

        # Wave 18 8-thread CBMC PSO weak-memory mutants + cold-path slot-keyed CAS backoff,
        # adaptive hybrid CAS/FAA zero-overshoot MPMC queue, zero-spill COW table updates,
        # active-frame-validated fast O(M + n) Major & selective-evac GC admission, and sync/FFI spin tuning
        cbmc_w18 = CBMC_WAVE18_PATH.read_text()
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w18)
            self.assertIn(macro, blueprint)

        self.assertIn("___gc_cas_contention_backoff", rp_h)
        self.assertIn("___gc_cas_contention_backoff", gvm_ops)
        for sym in ("%ct-vec-copy-all!", "(t0 - h0) <= 2"):
            self.assertIn(sym, conc_src)
        for sym in (
            "Full/Major GC fast O(M + n)",
            "decode_source_stack_frame(top, logical_past - top, &ra, carry, &d)",
            "need_upper <= the_msections->nb_sections",
        ):
            self.assertIn(sym, cp_src)
        self.assertIn("SYNC_GET_MSG_SPIN_TIMEOUT", setup_src)
        self.assertIn("spins < 1024u", setup_src)

        w18 = receipt["verificationResults"]["wave18HybridMpmcFastMajorGcBackoffAndBarrierSpin"]
        self.assertEqual(w18["cbmcWave18PsoSafe"]["status"], "VERIFICATION_SUCCESSFUL")
        self.assertEqual(w18["cbmcWave18PsoSafe"]["threads"], 8)
        self.assertEqual(w18["cbmcWave18PsoSafe"]["totalChecks"], 35)
        self.assertEqual(w18["cbmcWave18PsoSafe"]["failedChecks"], 0)
        self.assertEqual(w18["cbmcWave18PsoMutants"]["killed"], 5)
        self.assertEqual(w18["runtimeTsanQualification"]["passed"], 26)
        self.assertEqual(w18["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w18["runtimeAsanUbsanQualification"]["passed"], 26)
        self.assertEqual(w18["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w18["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w18["unifiedMulticoreMatrixAndStress"]["passed"], 156)

        # Wave 19 8-thread CBMC PSO weak-memory mutants + single-object 128-byte padded
        # SRFI-230 atomics, forced-inline atomic-slot helpers, exact young-object write-barrier
        # range filter, lock-free blocking-FFI idle-path gate, bounded peer-thief CAS retry,
        # and shutdown/parallel-GC hardening
        cbmc_w19 = CBMC_WAVE19_PATH.read_text()
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w19)
            self.assertIn(macro, blueprint)

        still_sweep_src = (ROOT / "vendor/gambit/lib/_mem/still-sweep.inc").read_text()
        copy_res_src = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        os_io_src = (ROOT / "vendor/gambit/lib/os_io.c").read_text() + "\n" + "\n".join(
            p.read_text() for p in sorted((ROOT / "vendor/gambit/lib/_os_io").glob("*.inc"))
        )

        self.assertIn("___ATOMIC_SLOT_ALWAYS_INLINE", rp_h)
        for sym in ("wb_young_lo_", "wb_young_span_"):
            self.assertIn(sym, ms_h)
            self.assertIn(sym, rp_h)
        self.assertIn("sync_ffi_gate_u32", life_h)
        for sym in ("sync_ffi_gate_try_enter", "sync_ffi_gate_lock_and_drain", "___leave_blocking_ffi_nodrain"):
            self.assertIn(sym, setup_src)
        for sym in ("macro-raw-struct-fx-load", "macro-raw-struct-slot-cas!", "macro-raw-struct-fx-cas!"):
            self.assertIn(sym, srfi230_src)
        self.assertIn("___leave_blocking_ffi_nodrain", still_sweep_src)
        self.assertIn("if(!vm || !vm->lifecycle)return 1;", still_sweep_src)
        self.assertIn("___WORD_LOAD_RELAXED(&body[___STILL_DIRTY - ___STILL_BODY])", copy_res_src)
        self.assertIn("parked_close", os_io_src)

        w19 = receipt["verificationResults"]["wave19PaddedSrfi230YoungWbLockfreeFfiAndSteal"]
        self.assertEqual(w19["cbmcWave19PsoSafe"]["status"], "VERIFICATION_SUCCESSFUL")
        self.assertEqual(w19["cbmcWave19PsoSafe"]["threads"], 8)
        self.assertEqual(w19["cbmcWave19PsoSafe"]["totalChecks"], 23)
        self.assertEqual(w19["cbmcWave19PsoSafe"]["failedChecks"], 0)
        self.assertEqual(w19["cbmcWave19PsoMutants"]["killed"], 5)
        self.assertEqual(w19["runtimeTsanQualification"]["passed"], 28)
        self.assertEqual(w19["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w19["runtimeAsanUbsanQualification"]["passed"], 28)
        self.assertEqual(w19["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w19["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w19["unifiedMulticoreMatrixAndStress"]["passed"], 160)

        # Wave 20 8-thread CBMC PSO weak-memory mutants + rest/keyword-rest local nursery
        # compaction, hybrid spin+OS-futex ticketlocks, single-override primitive fast-skip,
        # and blocking-FFI post-spin lock-free gate retry
        cbmc_w20 = CBMC_WAVE20_PATH.read_text()
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w20)
            self.assertIn(macro, blueprint)

        act_h = (ROOT / "vendor/gambit/include/_gambit/activity_log.h.in").read_text()
        np_h = (ROOT / "vendor/gambit/include/_gambit/native_platform.h.in").read_text()
        de_h = (ROOT / "vendor/gambit/include/_gambit/declarations_end.h.in").read_text()
        gs_h = (ROOT / "vendor/gambit/include/_gambit/global_state.h.in").read_text()
        setup_h = (ROOT / "vendor/gambit/lib/setup.h").read_text()
        gb_inc = (ROOT / "vendor/gambit/lib/_mem/global-bindings.inc").read_text()
        ml_inc = (ROOT / "vendor/gambit/lib/_mem/memory-lifecycle.inc").read_text()
        ln_inc = (ROOT / "vendor/gambit/lib/_mem/local-nursery.inc").read_text()
        kernel_dir = ROOT / "vendor/gambit/lib/_kernel"
        kernel_scm = (ROOT / "vendor/gambit/lib/_kernel.scm").read_text() + (
            "".join(p.read_text() for p in sorted(kernel_dir.rglob("*.scm")))
            if kernel_dir.is_dir() else ""
        )

        for sym in ("___WORD_LOAD_SEQ_CST", "___WORD_FETCH_ADD_SEQ_CST"):
            self.assertIn(sym, act_h)
            self.assertIn(sym, gvm_ops)
        for sym in ("___gc_primlock_wait_slow", "___gc_primlock_wake_all"):
            self.assertIn(sym, gs_h)
            self.assertIn(sym, rp_h)
            self.assertIn(sym, gvm_ops)
            self.assertIn(sym, setup_h)
            self.assertIn(sym, setup_src)
        self.assertIn("gc_primlock_sleepers", setup_src)
        for txt in (np_h, de_h, gb_inc, ml_inc):
            self.assertIn("prim_override_sole_glo", txt)
        self.assertIn("___rest_try_local_nursery_gc", life_h)
        self.assertIn("___rest_try_local_nursery_gc", ln_inc)
        self.assertIn("try_local_movable_nursery_gc_ext", ln_inc)
        self.assertIn("___END_OF_CONT_MARKER", ln_inc)
        self.assertIn("___rest_try_local_nursery_gc", kernel_scm)

        w20 = receipt["verificationResults"]["wave20RestLocalNurseryFutexTicketlockPrimSoleAndFfiRetry"]
        self.assertEqual(w20["cbmcWave20PsoSafe"]["status"], "VERIFICATION_SUCCESSFUL")
        self.assertEqual(w20["cbmcWave20PsoSafe"]["threads"], 8)
        self.assertEqual(w20["cbmcWave20PsoSafe"]["totalChecks"], 21)
        self.assertEqual(w20["cbmcWave20PsoSafe"]["failedChecks"], 0)
        self.assertEqual(w20["cbmcWave20PsoMutants"]["killed"], 5)
        self.assertEqual(w20["runtimeTsanQualification"]["passed"], 30)
        self.assertEqual(w20["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w20["runtimeAsanUbsanQualification"]["passed"], 30)
        self.assertEqual(w20["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w20["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w20["unifiedMulticoreMatrixAndStress"]["passed"], 164)

        # Wave 21 8-thread CBMC PSO weak-memory mutants + lock-free publish-once mailbox,
        # epoch-keyed SATB young/bounds filter + 64-way dedup, adaptive wide-SMP barrier spin,
        # and Chase-Lev contention backoff + progressive empty-runqueue ##thread-yield!
        cbmc_w21 = CBMC_WAVE21_PATH.read_text()
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w21)
            self.assertIn(macro, blueprint)

        for sym in ("macro-thread-mailbox-atomic-ref", "macro-thread-mailbox-atomic-set!"):
            self.assertIn(sym, thread_hdr)
            self.assertIn(sym, thread_scm)
        for sym in ("___GC_SATB_SEEN_CAP", "satb_seen_epoch_"):
            self.assertIn(sym, ms_h)
            self.assertIn(sym, ml_inc)
            self.assertIn(sym, cm_src)
        self.assertIn("satb_seen_epoch_", gen_src)
        self.assertIn("satb_seen_epoch_", ln_inc)
        for sym in ("SYNC_GET_MSG_SPIN_TIMEOUT_DEDICATED", "SYNC_GET_MSG_SPIN_TIMEOUT_OVERSUB"):
            self.assertIn(sym, setup_src)
        for txt in (gs_h, rp_h, setup_h, setup_src, thread_scm):
            self.assertIn("___gc_yield_os_hint", txt)
        self.assertTrue(
            "___gc_cas_contention_backoff(___ps, tp, 0)" in conc_src
            or "___gc_cas_contention_backoff(___ps, tp, 1)" in conc_src
        )

        w21 = receipt["verificationResults"]["wave21MailboxPublishSatbDedupAdaptiveBarrierAndSteal"]
        self.assertEqual(w21["cbmcWave21PsoSafe"]["status"], "VERIFICATION_SUCCESSFUL")
        self.assertEqual(w21["cbmcWave21PsoSafe"]["threads"], 8)
        self.assertEqual(w21["cbmcWave21PsoSafe"]["totalChecks"], 35)
        self.assertEqual(w21["cbmcWave21PsoSafe"]["failedChecks"], 0)
        self.assertEqual(w21["cbmcWave21PsoMutants"]["killed"], 5)
        self.assertEqual(w21["runtimeTsanQualification"]["passed"], 32)
        self.assertEqual(w21["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w21["runtimeAsanUbsanQualification"]["passed"], 32)
        self.assertEqual(w21["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w21["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w21["unifiedMulticoreMatrixAndStress"]["passed"], 168)

        # Wave 22 zero-hardcode unbounded-N Lean 4 proof + dynamic-thread CBMC PSO sweep
        # + batched Minor-GC mature shading, zero-emutls pstate CAS backoff, hardware-adaptive
        # oversubscription budgets, direct-publish lf-queue, LSE fetch-or scan_state, and DRF fixes
        lean_w22 = LEAN_WAVE22_PATH.read_text()
        self.assertIsNone(re.search(r"\bsorry\b", lean_w22))
        for thm in (
            "batched_minor_shade_spill_conserves_total_grey",
            "batched_minor_shade_local_push_conserves",
            "hardware_adaptive_budgets_positive_and_bounded",
            "hardware_adaptive_monotone_in_nproc",
            "hardware_adaptive_monotone_in_hw",
            "lfqPerm256_in_bounds",
            "lfqPerm256_involutive",
            "lfqPerm256_injective",
            "lfq_distinct_tickets_disjoint_slots",
            "scan_fetch_or_2bit_exact",
            "scan_fetch_or_preserves_sibling_bit",
        ):
            self.assertRegex(lean_w22, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w22 = CBMC_WAVE22_PATH.read_text()
        for sym in ("MODEL_MAX_WORKERS", "MODEL_PROTOCOL", "__CPROVER_ASYNC_W"):
            self.assertIn(sym, cbmc_w22)
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w22)
            self.assertIn(macro, blueprint)

        obj_scan_src = (ROOT / "vendor/gambit/lib/_mem/object-scanning.inc").read_text()
        mem_c_src = (ROOT / "vendor/gambit/lib/mem.c").read_text()

        self.assertIn("___WORD_FETCH_OR_ACQ_REL", act_h)
        self.assertIn("___WORD_FETCH_OR_ACQ_REL", copy_res_src)
        for sym in (
            "cas_backoff_slot_",
            "cas_backoff_streak_",
            "cas_backoff_rng_",
            "empty_yield_streak_",
            "yield_os_hint_threshold_",
            "host_cpu_count_",
            "major_mark_lock_pad_pre_",
        ):
            self.assertIn(sym, ms_h)
        for sym in ("cas_backoff_slot_", "cas_backoff_streak_", "cas_backoff_rng_"):
            self.assertIn(sym, rp_h)
        self.assertIn("empty_yield_streak_", thread_scm)
        self.assertIn("yield_os_hint_threshold_", thread_scm)
        for sym in ("SYNC_IS_OVERSUBSCRIBED", "SYNC_NOOP_BARRIER_SPIN_FOR", "___cpu_count"):
            self.assertIn(sym, setup_src)
        for sym in ("major_shade_mature_movable_ps", "major_shade_mature_still_ps"):
            self.assertIn(sym, mem_c_src)
            self.assertIn(sym, cm_src)
            self.assertIn(sym, copy_res_src)
        self.assertIn("___GC_MAJOR_ACTION_START", cr_round)
        self.assertIn("___WORD_STORE_RELAXED(&mbits[w]", cm_src)
        self.assertIn("___WORD_STORE_RELAXED(&___PORT_CHAR_RLO_FIELD(port)", gvm_ops)
        self.assertIn("___WORD_STORE_RELAXED(&___PORT_CHAR_WHI_FIELD(port)", gvm_ops)
        self.assertIn("___WORD_FETCH_OR_RELEASE", copy_res_src)
        self.assertIn("GC_SCAN_DONE", obj_scan_src)

        w22 = receipt["verificationResults"]["wave22BatchedMinorShadePstateBackoffLfqLseScanAndZeroHardcode"]
        self.assertEqual(w22["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w22["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w22["lean4UnboundedNProof"]["theoremsProved"], 11)
        self.assertEqual(w22["cbmcWave22ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w22["cbmcWave22ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w22["cbmcWave22ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w22["cbmcWave22PsoMutants"]["killed"], 5)
        self.assertEqual(w22["runtimeTsanQualification"]["passed"], 34)
        self.assertEqual(w22["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w22["runtimeAsanUbsanQualification"]["passed"], 34)
        self.assertEqual(w22["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w22["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w22["unifiedMulticoreMatrixAndStress"]["passed"], 172)

        # Wave 23 zero-hardcode unbounded-N Lean 4 proof + dynamic-thread CBMC PSO sweep
        # + Mitzenmacher P2C SMP thread placement, non-idling cross-core ##thread-yield-steal!,
        # single-vector 304-word movable lf-queue + batch APIs, Chase-Lev empty-recheck,
        # and 2-way mature-skip + 2-slot prefetch in mark_array
        lean_w23 = LEAN_WAVE23_PATH.read_text()
        self.assertIsNone(re.search(r"\bsorry\b", lean_w23))
        for thm in (
            "p2c_target_in_bounds",
            "p2c_prefers_empty_first",
            "p2c_prefers_empty_second",
            "p2c_cand1_distinct_from_self",
            "cross_proc_dekker_no_lost_wake",
            "decAt_sum",
            "incAt_sum",
            "steal_yield_conserves_total_runnable",
            "getAt_decAt_self",
            "getAt_incAt_other",
            "steal_yield_reduces_victim_backlog",
            "lfq_single_vec_slot_disjoint_from_ctrl",
            "lfq_single_vec_slot_injective",
            "lfq_single_vec_movable_bound",
            "two_way_mature_skip_sound",
        ):
            self.assertRegex(lean_w23, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w23 = CBMC_WAVE23_PATH.read_text()
        for sym in ("MODEL_MAX_WORKERS", "MODEL_PROTOCOL", "__CPROVER_ASYNC_W"):
            self.assertIn(sym, cbmc_w23)
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w23)
            self.assertIn(macro, blueprint)

        conc_sld = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.sld").read_text()
        conc_hdr = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent#.scm").read_text()

        self.assertIn("spawn_cursor_", ms_h)
        self.assertIn("spawn_cursor_", ml_inc)
        self.assertIn("spawn_cursor_", thread_scm)
        for sym in ("add-balanced-p2c!", "##thread-yield-steal!"):
            self.assertIn(sym, thread_scm)
        for sym in ("lf-queue-enqueue-batch!", "lf-queue-try-dequeue-batch!"):
            self.assertIn(sym, conc_src)
            self.assertIn(sym, conc_sld)
            self.assertIn(sym, conc_hdr)
        self.assertTrue(
            "mskip_base2" in copy_res_src
            or "mature_skip_bases_" in copy_res_src
            or "mature_radix_lookup_ro" in copy_res_src
        )
        self.assertTrue(
            "mskip_sec2" in copy_res_src
            or "mature_skip_secs_" in copy_res_src
            or "mature_radix_lookup_ro" in copy_res_src
        )
        self.assertIn("__builtin_prefetch", copy_res_src)

        w23 = receipt["verificationResults"]["wave23P2cSchedStealYieldSingleVecMpmcAndMarkPrefetch"]
        self.assertEqual(w23["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w23["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w23["lean4UnboundedNProof"]["theoremsProved"], 15)
        self.assertEqual(w23["cbmcWave23ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w23["cbmcWave23ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w23["cbmcWave23ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w23["cbmcWave23PsoMutants"]["killed"], 5)
        self.assertEqual(w23["runtimeTsanQualification"]["passed"], 36)
        self.assertEqual(w23["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w23["runtimeAsanUbsanQualification"]["passed"], 36)
        self.assertEqual(w23["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w23["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w23["unifiedMulticoreMatrixAndStress"]["passed"], 176)

        # Wave 24 zero-hardcode unbounded-N Lean 4 proof + dynamic-thread CBMC PSO sweep
        # + fresh-section movable nursery escape reset with exact local_still_escaped_ split,
        # wait-free zero-hardcode runq_nonempty_mask_ / runq_nonempty_hi_ bitmask scheduler,
        # inline leaf ##current-time-point & zero-allocation 61-bit fixnum ##current-time-nanoseconds,
        # and value-aware ___gc_write_barrier_slow_val in lf-queue %lfq-enq-fast!
        lean_w24 = LEAN_WAVE24_PATH.read_text()
        self.assertIsNone(re.search(r"\bsorry\b", lean_w24))
        for thm in (
            "fresh_section_reset_restores_escape_invariant",
            "wb_cannot_bypass_while_unescaped",
            "wb_slow_escape_preserves_inv",
            "local_movable_compaction_sound_when_still_escaped",
            "local_young_still_gc_requires_both_clean",
            "nonleaf_young_still_alloc_preserves_isolation",
            "runq_mask_set_makes_bit_one",
            "runq_mask_set_preserves_other_bits",
            "runq_mask_clear_makes_bit_zero",
            "runq_mask_clear_preserves_other_bits",
            "runq_rotated_pick_distinct_and_in_bounds",
            "runq_hi_counter_unbounded_exact",
            "ns_mask_fits_61bit_fixnum",
            "lfq_val_wb_sound",
        ):
            self.assertRegex(lean_w24, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w24 = CBMC_WAVE24_PATH.read_text()
        for sym in ("MODEL_MAX_WORKERS", "MODEL_PROTOCOL", "__CPROVER_ASYNC_W"):
            self.assertIn(sym, cbmc_w24)
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w24)
            self.assertIn(macro, blueprint)

        alloc_lim_src = (ROOT / "vendor/gambit/lib/_mem/allocation-limits.inc").read_text()
        heap_sec_src = (ROOT / "vendor/gambit/lib/_mem/heap-sections.inc").read_text()
        loc_nurs_src = (ROOT / "vendor/gambit/lib/_mem/local-nursery.inc").read_text()
        obj_alloc_src = (ROOT / "vendor/gambit/lib/_mem/object-allocation.inc").read_text()
        os_time_c = "\n".join(
            [(ROOT / "vendor/gambit/lib/os_time.c").read_text()]
            + [p.read_text() for p in sorted((ROOT / "vendor/gambit/lib/_os_time").glob("*.inc"))]
        )
        os_time_h = (ROOT / "vendor/gambit/lib/os_time.h").read_text()
        setup_c = (ROOT / "vendor/gambit/lib/setup.c").read_text() + "\n" + "\n".join(
            p.read_text() for p in sorted((ROOT / "vendor/gambit/lib/_setup").glob("*.inc"))
        )

        for sym in ("local_still_escaped_", "runq_nonempty_mask_", "runq_nonempty_hi_"):
            self.assertIn(sym, ms_h)
            self.assertIn(sym, ml_inc)
        self.assertTrue(
            "local_still_escaped_" in alloc_lim_src or "local_still_escaped_" in heap_sec_src
        )
        self.assertIn("trace_young_still", loc_nurs_src)
        self.assertIn("local_still_escaped_", obj_alloc_src)
        for sym in (
            "macro-processor-runq-insert!",
            "macro-processor-runq-remove!",
            "runq_nonempty_mask_",
            "runq_nonempty_hi_",
            "##current-time-nanoseconds",
            "___time_get_current_time_seconds",
            "___time_get_monotonic_ns",
        ):
            self.assertIn(sym, thread_scm)
        for sym in ("___time_get_current_time_seconds", "___time_get_monotonic_ns"):
            self.assertIn(sym, os_time_h)
            self.assertIn(sym, os_time_c)
            self.assertIn(sym, setup_c)
        self.assertTrue(
            "___gc_write_barrier_slow_val" in conc_src
            or ("___GC_WRITE_BARRIER" in conc_src and "%lfq-enq-wb-slow!" in conc_src)
        )

        w24 = receipt["verificationResults"]["wave24FreshNurseryBitmaskStealClockAndLfqWb"]
        self.assertEqual(w24["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w24["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w24["lean4UnboundedNProof"]["theoremsProved"], 14)
        self.assertEqual(w24["cbmcWave24ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w24["cbmcWave24ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w24["cbmcWave24ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w24["cbmcWave24PsoMutants"]["killed"], 5)
        self.assertEqual(w24["runtimeTsanQualification"]["passed"], 38)
        self.assertEqual(w24["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w24["runtimeAsanUbsanQualification"]["passed"], 38)
        self.assertEqual(w24["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w24["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w24["unifiedMulticoreMatrixAndStress"]["passed"], 180)

        # Wave 25 zero-hardcode unbounded-N Lean 4 proof + dynamic-thread CBMC PSO sweep
        # + 448-slot movable single-vector lf-queue with cached consumer svec[1] tail bound,
        # amortized-fence half-batch ws-deque-try-steal-batch! + zero-redundant-load CAS retry,
        # bounded primlock_gc_deferred_ trigger, and lazy self-cleaning runq_bit_active_ bitmask
        lean_w25 = LEAN_WAVE25_PATH.read_text()
        self.assertIsNone(re.search(r"\bsorry\b", lean_w25))
        for thm in (
            "lfq_seg448_movable_fit",
            "lfq_perm448_in_bounds",
            "lfq_perm448_left_inv",
            "lfq_perm448_right_inv",
            "lfq_perm448_injective",
            "lfq_perm448_window16_cache_line_disjoint",
            "cached_tail_update_preserves_inv",
            "cached_tail_deep_regime_sound",
            "cached_tail_refresh_no_false_empty",
            "half_steal_target_bounds",
            "chase_lev_step_mutual_exclusion",
            "batch_steal_prefix_distinct_and_bounded",
            "steal_cas_prev_shortcircuit_sound",
            "primlock_forbids_stw_gc",
            "outer_primunlock_arms_stack_trip",
            "nested_primunlock_stays_locked",
            "poll_flushes_deferred_primlock_gc",
            "stw_clears_all_deferred_flags",
            "countActiveHi_update_hi",
            "countActiveHi_update_lo",
            "countActiveHi_pos_of_witness",
            "lazy_hot_remove_preserves_inv",
            "lazy_insert_preserves_inv",
            "lazy_clear_if_empty_preserves_inv",
            "lazy_insert_already_active_zero_rmw",
            "lazy_mask_zero_implies_all_empty",
        ):
            self.assertRegex(lean_w25, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w25 = CBMC_WAVE25_PATH.read_text()
        for sym in ("MODEL_MAX_WORKERS", "MODEL_PROTOCOL", "__CPROVER_ASYNC_W"):
            self.assertIn(sym, cbmc_w25)
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w25)
            self.assertIn(macro, blueprint)

        modgen_h = (ROOT / "vendor/gambit/include/_gambit/module_generation.h.in").read_text()
        gvm_ops_h = (ROOT / "vendor/gambit/include/_gambit/gvm_operations.h.in").read_text()
        coll_round_inc = (ROOT / "vendor/gambit/lib/_mem/collection-round.inc").read_text()
        kernel_dir = ROOT / "vendor/gambit/lib/_kernel"
        kernel_scm = (ROOT / "vendor/gambit/lib/_kernel.scm").read_text() + (
            "".join(p.read_text() for p in sorted(kernel_dir.rglob("*.scm")))
            if kernel_dir.is_dir() else ""
        )
        conc_sld = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.sld").read_text()
        conc_hdr = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent#.scm").read_text()

        for sym in ("primlock_gc_deferred_", "runq_bit_active_"):
            self.assertIn(sym, ms_h)
            self.assertIn(sym, ml_inc)
        self.assertIn("primlock_gc_deferred_", modgen_h)
        self.assertIn("primlock_gc_deferred_", gvm_ops_h)
        self.assertIn("primlock_gc_deferred_", alloc_lim_src)
        self.assertIn("primlock_gc_deferred_", coll_round_inc)
        self.assertIn("primlock_gc_deferred_", kernel_scm)
        for sym in ("runq_bit_active_", "macro-processor-runq-clear-if-empty!"):
            self.assertIn(sym, thread_scm)
        for sym in ("ws-deque-try-steal-batch!", "ct_p", "496"):
            self.assertIn(sym, conc_src)
        self.assertIn("ws-deque-try-steal-batch!", conc_sld)
        self.assertIn("ws-deque-try-steal-batch!", conc_hdr)

        w25 = receipt["verificationResults"]["wave25CachedTailLfqBatchStealPrimlockGcAndLazyMask"]
        self.assertEqual(w25["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w25["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w25["lean4UnboundedNProof"]["theoremsProved"], 26)
        self.assertEqual(w25["cbmcWave25ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w25["cbmcWave25ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w25["cbmcWave25ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w25["cbmcWave25PsoMutants"]["killed"], 5)
        self.assertEqual(w25["runtimeTsanQualification"]["passed"], 40)
        self.assertEqual(w25["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w25["runtimeAsanUbsanQualification"]["passed"], 40)
        self.assertEqual(w25["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w25["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w25["unifiedMulticoreMatrixAndStress"]["passed"], 184)

        # Wave 26 zero-hardcode unbounded-N Lean 4 proof + dynamic-thread CBMC PSO sweep
        # + deep-only hysteresis cached_tail & CL2-skip empty probe in 448-slot lf-queue,
        # processor-local rest_key_inline_[32] kernel frame diet + unspilled fp_tmp +
        # contiguous rest_fast pair tail, cache-line-silent TTAS-escalated CAS backoff,
        # and zero-isb contention-escalated bounded Chase-Lev ws-deque steal
        lean_w26 = LEAN_WAVE26_PATH.read_text()
        self.assertIsNone(re.search(r"\bsorry\b", lean_w26))
        for thm in (
            "lfq_hyst_write_preserves_lower_bound",
            "lfq_hyst_shallow_zero_cl0_writes",
            "lfq_hyst_deep_amortizes_cl1_skip",
            "lfq_cl2_skip_empty_soundness",
            "lfq_hyst_monotonic",
            "rest_key_inline_disjoint_across_processors",
            "rest_key_inline_fallback_complete",
            "rest_kernel_frame_diet_savings",
            "rest_fast_contiguous_pairs_exact_layout",
            "rest_fast_contiguous_bounds",
            "rest_stack_break_fp_tmp_equivalence",
            "backoff_zero_slot_reads_in_spin",
            "backoff_soft_cold_bounded",
            "backoff_soft_hot_bounded",
            "backoff_hard_streak_bounded",
            "backoff_hard_nspins_bounded",
            "backoff_aimd_decay_bounds",
            "ws_steal_empty_zero_relax",
            "ws_steal_attempt_bound",
            "ws_steal_mutual_exclusion",
            "ws_owner_pop_disjoint_from_steal",
        ):
            self.assertRegex(lean_w26, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w26 = CBMC_WAVE26_PATH.read_text()
        for sym in ("MODEL_MAX_WORKERS", "MODEL_PROTOCOL", "__CPROVER_ASYNC_W"):
            self.assertIn(sym, cbmc_w26)
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w26)
            self.assertIn(macro, blueprint)

        self.assertIn("rest_key_inline_", ms_h)
        self.assertIn("rest_key_inline_", ml_inc)
        self.assertIn("rest_key_inline_", kernel_scm)
        self.assertIn("fp_tmp", kernel_scm)
        self.assertIn("pair_hd", kernel_scm)
        self.assertIn("soft_st", rp_h)
        self.assertTrue(
            "t_live - h0 > 4" in conc_src
            or "t_live - h0 >= 16" in conc_src
            or "___conc_lfq_ct_refresh_needed(" in conc_src
        )
        self.assertIn("cas_backoff_streak_ >>= 1", conc_src)

        w26 = receipt["verificationResults"]["wave26HysteresisLfqFrameDietSilentBackoffAndSteal"]
        self.assertEqual(w26["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w26["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w26["lean4UnboundedNProof"]["theoremsProved"], 21)
        self.assertEqual(w26["cbmcWave26ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w26["cbmcWave26ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w26["cbmcWave26ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w26["cbmcWave26PsoMutants"]["killed"], 5)
        self.assertEqual(w26["runtimeTsanQualification"]["passed"], 42)
        self.assertEqual(w26["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w26["runtimeAsanUbsanQualification"]["passed"], 42)
        self.assertEqual(w26["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w26["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w26["unifiedMulticoreMatrixAndStress"]["passed"], 188)

        # Wave 27 zero-hardcode unbounded-N Lean 4 proof + dynamic-thread CBMC PSO sweep
        # + work-aware ##thread-yield! & host_cpu_count_ init preservation, cold-error-outlined
        # zero-frame leaf (srfi 230) & (gambit concurrent), Dekker-tainted per-VM prim_clean_bits
        # & zero-ldapr ___binding_prm_load, and zero-spill small-arity handler_get_key_rest
        lean_w27 = LEAN_WAVE27_PATH.read_text()
        self.assertIsNone(re.search(r"\bsorry\b", lean_w27))
        for thm in (
            "host_cpu_count_preserved_after_mem_setup",
            "yield_thr_pos_and_bounded",
            "yield_thr_monotone_oversub",
            "yield_work_progress_resets_streak",
            "yield_spin_strictly_advances_or_hints",
            "yield_first_poll_checks_runq_mask",
            "yield_relax_schedule_bounded",
            "srfi230_order_code_valid_range",
            "srfi230_load_store_subset_rmw",
            "outlined_values_ok_exact_and_zero_empty_alloc",
            "prim_clean_init_inv",
            "prim_clean_read_refines_ordinary",
            "prim_clean_store_preserves_inv",
            "prim_clean_store_other_clears_and_taints",
            "prim_clean_taint_is_sticky",
            "prim_clean_non_prim_zero_rmw",
            "prim_clean_rebind_preserves_inv",
            "prim_clean_dekker_concurrent_sound",
            "prim_clean_multi_vm_isolated",
            "key_rest_small_stack_slots_no_overflow",
            "key_rest_small_total_words_bounded",
        ):
            self.assertRegex(lean_w27, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w27 = CBMC_WAVE27_PATH.read_text()
        for sym in ("MODEL_MAX_WORKERS", "MODEL_PROTOCOL", "__CPROVER_ASYNC_W"):
            self.assertIn(sym, cbmc_w27)
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w27)
            self.assertIn(macro, blueprint)

        np_h = (ROOT / "vendor/gambit/include/_gambit/native_platform.h.in").read_text()
        de_h = (ROOT / "vendor/gambit/include/_gambit/declarations_end.h.in").read_text()
        gb_inc = (ROOT / "vendor/gambit/lib/_mem/global-bindings.inc").read_text()
        srfi230_src = (ROOT / "vendor/gambit/lib/srfi/230/230.scm").read_text()

        self.assertIn("last_empty_yield_hp_", ms_h)
        self.assertIn("last_empty_yield_hp_", ml_inc)
        self.assertIn("last_empty_yield_hp_", thread_scm)
        self.assertIn("host_cpu_count_ < 2", ml_inc)
        self.assertIn("prim_clean_bits", np_h)
        self.assertIn("prim_tainted_bits", np_h)
        self.assertIn("prim_clean_bits", de_h)
        self.assertIn("prim_clean_bits", gb_inc)
        self.assertIn("prim_tainted_bits", gb_inc)
        self.assertIn("(not interrupts-enabled)", srfi230_src)
        self.assertIn("%values-ok", conc_src)
        self.assertIn("dsssl_flag", kernel_scm)

        w27 = receipt["verificationResults"]["wave27WorkAwareYieldLeafAtomicsPrimCleanGloAndKeyRest"]
        self.assertEqual(w27["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w27["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w27["lean4UnboundedNProof"]["theoremsProved"], 21)
        self.assertEqual(w27["cbmcWave27ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w27["cbmcWave27ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w27["cbmcWave27ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w27["cbmcWave27PsoMutants"]["killed"], 5)
        self.assertEqual(w27["runtimeTsanQualification"]["passed"], 44)
        self.assertEqual(w27["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w27["runtimeAsanUbsanQualification"]["passed"], 44)
        self.assertEqual(w27["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w27["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w27["unifiedMulticoreMatrixAndStress"]["passed"], 192)

        # Wave 28 zero-hardcode unbounded-N Lean 4 proof + dynamic-thread CBMC PSO sweep
        # + wait-free zero-hardcode GC chunk-stealing bitmask (scan_chunk_nonempty_mask_/hi_),
        # persistent 4-way mature-skip ring cache + hoisted single_worker + 3-slot prefetch,
        # lean loop-free outlined-slow-path lf-queue + relaxed-spin single-acquire,
        # and zero-poll ws-deque-try-pop! + adaptive depth-aware Chase-Lev steal
        lean_w28 = LEAN_WAVE28_PATH.read_text()
        self.assertIsNone(re.search(r"\bsorry\b", lean_w28))
        for thm in (
            "gc_chunk_mask_init_inv",
            "gc_chunk_mask_empty_implies_all_zero",
            "gc_chunk_mask_lo_set_preserves_bit",
            "gc_chunk_mask_lo_clear_only_on_zero",
            "gc_chunk_mask_hi_preserved_on_lo_update",
            "gc_idle_spin_cap_bounds",
            "mature_skip_stale_epoch_never_hits",
            "mature_skip_insert_preserves_soundness",
            "mature_skip_hit_implies_valid_mature_base",
            "mature_skip_cursor_always_in_bounds",
            "mark_array_prefetch_3_in_bounds",
            "mark_array_prefetch_1_in_bounds",
            "single_worker_hoist_equiv",
            "lfq_phys_slot_in_bounds",
            "lfq_phys_slot_injective",
            "lfq_enq_t447_uses_fast_path_zero_loss",
            "lfq_enq_t448_triggers_slow_advance",
            "lfq_relaxed_spin_preserves_payload_on_acquire",
            "lfq_deq_deferred_h447_next_consumer_advances",
            "ws_steal_adaptive_attempts_bounded",
            "ws_steal_thin_victim_exits_fast",
            "ws_steal_disjoint_from_owner_pop",
        ):
            self.assertRegex(lean_w28, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w28 = CBMC_WAVE28_PATH.read_text()
        for sym in ("MODEL_MAX_WORKERS", "MODEL_PROTOCOL", "__CPROVER_ASYNC_W"):
            self.assertIn(sym, cbmc_w28)
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w28)
            self.assertIn(macro, blueprint)

        obj_scan_src = (ROOT / "vendor/gambit/lib/_mem/object-scanning.inc").read_text()
        for sym in ("scan_chunk_nonempty_mask_", "scan_chunk_nonempty_hi_"):
            self.assertIn(sym, coll_h)
            self.assertIn(sym, hs_src)
            self.assertIn(sym, coll_round_inc)
        self.assertIn("___gc_ctz_uword", coll_round_inc)
        for sym in ("mature_skip_secs_", "mature_skip_bases_", "mature_skip_cursor_"):
            self.assertIn(sym, coll_h)
            self.assertIn(sym, hs_src)
        for sym in ("load_copy_source_header_fast", "change_object_scan_state_at_ex", "publish_object_scan_ex"):
            self.assertIn(sym, cr_src)
        self.assertIn("change_object_scan_state_at_ex", obj_scan_src)
        for sym in ("%lfq-deq-slow!", "(b - pt) <= 1"):
            self.assertIn(sym, conc_src)

        w28 = receipt["verificationResults"]["wave28GcChunkBitmaskMatureCacheLeanLfqAndAdaptiveSteal"]
        self.assertEqual(w28["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w28["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w28["lean4UnboundedNProof"]["theoremsProved"], 22)
        self.assertEqual(w28["cbmcWave28ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w28["cbmcWave28ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w28["cbmcWave28ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w28["cbmcWave28PsoMutants"]["killed"], 5)
        self.assertEqual(w28["runtimeTsanQualification"]["passed"], 46)
        self.assertEqual(w28["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w28["runtimeAsanUbsanQualification"]["passed"], 46)
        self.assertEqual(w28["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w28["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w28["unifiedMulticoreMatrixAndStress"]["passed"], 196)

        # Wave 29 zero-hardcode unbounded-N Lean 4 proof + dynamic-thread CBMC PSO sweep
        # + O(1) radix mature-skip & direct-arena scan publication + 4-way DM WB section cache,
        # 4-tier adaptive idle-yield relax ramp & paired ldar Chase-Lev steal,
        # fused fixnum COW concurrent-table-set! & single-acquire lf-queue-try-dequeue!,
        # and register-resident handler_get_key_rest admission + 2x-unrolled rest pairs
        lean_w29 = LEAN_WAVE29_PATH.read_text()
        self.assertIsNone(re.search(r"\bsorry\b", lean_w29))
        for thm in (
            "radix_mature_skip_sound_non_evac",
            "radix_mature_skip_never_skips_evacuating",
            "radix_mature_skip_shades_when_major_marking",
            "radix_mature_skip_disabled_on_major_gc",
            "direct_arena_scan_cell_exact",
            "direct_arena_publish_monotonic_bit_or",
            "wb_dm4_cache_epoch_valid_exact",
            "wb_dm4_distinct_adjacent_sections_no_evict",
            "wb_dm4_epoch_bump_invalidates_all_slots",
            "yield_threshold_topology_bounds",
            "yield_relax_ramp_monotone_and_bounded",
            "yield_v2_spin_budget_strictly_lower",
            "yield_streak_bounded_liveness",
            "chase_lev_seq_cst_loads_dekker_exclusion",
            "chase_lev_empty_peek_zero_fence_sound",
            "ct_fused_probe_encode_disjoint",
            "ct_fused_probe_insert_recovers_new_len",
            "ct_fused_nursery_wb_bypass_sound",
            "ct_fused_update_preserves_size_insert_increments",
            "lfq_single_acquire_fast_path_establishes_hb",
            "lfq_race_fallback_spin_then_acquire_linearizable",
            "key_rest_small_arity_sum_no_overflow",
            "key_rest_cold_overflow_equivalence",
            "rest_unroll2_preserves_exact_list_order",
            "rest_unroll2_exact_heap_grant_bound",
            "rest_unroll2_preserves_length",
        ):
            self.assertRegex(lean_w29, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w29 = CBMC_WAVE29_PATH.read_text()
        for sym in ("MODEL_MAX_WORKERS", "MODEL_PROTOCOL", "__CPROVER_ASYNC_W"):
            self.assertIn(sym, cbmc_w29)
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w29)
            self.assertIn(macro, blueprint)

        sc_src = (ROOT / "vendor/gambit/lib/_mem/section-claim.inc").read_text()
        gen_src = (ROOT / "vendor/gambit/lib/_mem/generational.inc").read_text()
        for sym in ("wb_sec_ptr_", "wb_sec_lo_"):
            self.assertIn(sym, ms_h)
            self.assertIn(sym, gen_src)
        self.assertIn("mature_radix_lookup_ro", sc_src)
        self.assertIn("mature_radix_lookup_ro", cr_src)
        self.assertIn("publish_arena_object_scan_ex", cr_src)
        # Wave 29 introduced tiered relax ladder; Wave 33 v2 caps tier 3 at 4; Wave 45 lifted into conc_primitives.h
        conc_prim_h = read_conc_primitives_tree()
        for sym in ("< 8u", "< 24u"):
            self.assertIn(sym, thread_scm + "\n" + conc_prim_h)
        for sym in (
            "%ct-set-slow!",
            "%ct-fixnum-probe-len",
            "%ct-fixnum-fill-cas!",
        ):
            self.assertIn(sym, conc_src)
        self.assertTrue(
            "___atomic_word_load(tp, 4)" in conc_src or "___atomic_word_load(tp, 1)" in conc_src
        )
        self.assertTrue(
            "___atomic_word_load(bp, 4)" in conc_src or "___atomic_word_load(bp, 1)" in conc_src
        )
        for sym in ("slow_staged", "slow_slots"):
            self.assertIn(sym, kernel_scm)
        self.assertTrue("while (i >= 2)" in kernel_scm or "___rest_build_pairs_fast" in kernel_scm)

        w29 = receipt["verificationResults"]["wave29RadixMarkDirectScanAdaptiveYieldFusedCtAndUnrolledRest"]
        self.assertEqual(w29["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w29["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w29["lean4UnboundedNProof"]["theoremsProved"], 26)
        self.assertEqual(w29["cbmcWave29ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w29["cbmcWave29ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w29["cbmcWave29ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w29["cbmcWave29PsoMutants"]["killed"], 5)
        self.assertEqual(w29["runtimeTsanQualification"]["passed"], 48)
        self.assertEqual(w29["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w29["runtimeAsanUbsanQualification"]["passed"], 48)
        self.assertEqual(w29["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w29["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w29["unifiedMulticoreMatrixAndStress"]["passed"], 200)

        # Wave 30 zero-hardcode unbounded-N Lean 4 proof + dynamic-thread CBMC PSO sweep
        # + 1-register mature front-cache & single-compare leaf scan_ex,
        # outlined lean ##thread-yield! (oversubscription fix) & atomic SATB ___CURRENTTHREADSET,
        # zero-dmb C23 SC Chase-Lev & outlined cold concurrent.scm helpers,
        # and zero-save fast-bump vector allocation + bit-exact zero-check
        lean_w30 = LEAN_WAVE30_PATH.read_text()
        self.assertIsNone(re.search(r"\bsorry\b", lean_w30))
        for thm in (
            "hybrid_radix_front_hit_sound",
            "hybrid_radix_evacuating_never_cached",
            "hybrid_radix_epoch_bump_invalidates_front",
            "census_minor_mature_skip_preserves_young_claims",
            "leaf_subtype_ge_foreign_exact",
            "scan_ex_hoisted_equiv",
            "yield_oversub_thr32_triggers_os_hint_at_32",
            "yield_dedup_ramp_equiv_wave29",
            "yield_dedup_total_spin_263",
            "yield_outlined_local_switch_preserves_runq_liveness",
            "yield_hi_overflow_unbounded_coverage",
            "chase_lev_stlr_ldar_dekker_exclusion",
            "chase_lev_batch_stlr_ldar_disjoint",
            "lfq_outlined_await_preserves_ticket_conservation",
            "lfq_outlined_await_cancel_or_deliver",
            "ct_outlined_nonnursery_preserves_wb_soundness",
            "fast_bump_no_gc_preserves_unsaved_fill",
            "slow_alloc_saves_and_restores_fill",
            "small_vec_inline_fill_equiv_memset",
            "small_vec_threshold_128_exact",
            "ieee754_f64_pos_zero_bits_exact",
            "ieee754_f64_neg_zero_preserved",
            "ieee754_f32_pos_zero_bits_exact",
            "ieee754_f32_neg_zero_preserved",
        ):
            self.assertRegex(lean_w30, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w30 = CBMC_WAVE30_PATH.read_text()
        for sym in ("MODEL_MAX_WORKERS", "MODEL_PROTOCOL", "__CPROVER_ASYNC_W"):
            self.assertIn(sym, cbmc_w30)
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w30)
            self.assertIn(macro, blueprint)

        cdecls_scm = (ROOT / "vendor/gambit/lib/_kernel/c-decls.scm").read_text()
        alloc_scm = (ROOT / "vendor/gambit/lib/_kernel/alloc-c.scm").read_text() + "".join(
            p.read_text() for p in sorted((ROOT / "vendor/gambit/lib/_kernel/alloc-c").glob("*.scm"))
        )
        gvm_ops_h = (ROOT / "vendor/gambit/include/_gambit/gvm_operations.h.in").read_text()
        for sym in ("locate_object_scan_cell_ex", "mskip_lo"):
            self.assertIn(sym, cr_src)
        self.assertTrue("init_mskip_lo" in cr_src or "mark_resolve_mature_miss_cold" in cr_src)
        for sym in ("subtype >= ___sFOREIGN", "scan_ex", "locate_object_scan_cell_ex"):
            self.assertIn(sym, obj_scan_src)
        for sym in ("##thread-yield-local-switch!", "##thread-yield-steal-hi!"):
            self.assertIn(sym, thread_scm)
        for sym in ("___CURRENTTHREADSET", "___gc_satb_barrier_val", "___WORD_STORE_RELAXED(___ct_s, ___ct_v)"):
            self.assertIn(sym, gvm_ops_h)
        for sym in (
            "ct_fixnum_fill_nonnursery",
        ):
            self.assertIn(sym, conc_src)
        self.assertTrue(
            "___atomic_word_store(bp, ___FIX(b), 4)" in conc_src
            or "___atomic_word_store(bp, b_raw, 4)" in conc_src
        )
        self.assertTrue(
            "lfq_deq_await_slot_slow" in conc_src
            or (
                (
                    "while (val == ___UNB2 && wspins < 16);" in conc_src
                    or "while (val == ___UNB2 && wspins < lag_lim);" in conc_src
                    or "while (___conc_lfq_lag_spin_leaf_continue(" in conc_src
                )
                and "%conc-satb-shade-ok!" in conc_src
            )
        )
        for sym in ("___ALLOC_SCMOBJ_INLINE_SAVE1", "___f64_is_pos_zero", "___f32_is_pos_zero"):
            self.assertIn(sym, cdecls_scm)
        self.assertIn("___ALLOC_SCMOBJ_INLINE_SAVE1", alloc_scm)

        w30 = receipt["verificationResults"]["wave30HybridFrontCacheLeanYieldZeroDmbAndFastAlloc"]
        self.assertEqual(w30["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w30["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w30["lean4UnboundedNProof"]["theoremsProved"], 24)
        self.assertEqual(w30["cbmcWave30ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w30["cbmcWave30ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w30["cbmcWave30ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w30["cbmcWave30PsoMutants"]["killed"], 5)
        self.assertEqual(w30["runtimeTsanQualification"]["passed"], 50)
        self.assertEqual(w30["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w30["runtimeAsanUbsanQualification"]["passed"], 50)
        self.assertEqual(w30["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w30["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w30["unifiedMulticoreMatrixAndStress"]["passed"], 204)

        # Wave 31 zero-hardcode unbounded-N Lean 4 proof + dynamic-thread CBMC PSO sweep
        # + O(raw_spans) frame-validated raw_marks fast parallel GC admission,
        # deferred-load storm-aware Chase-Lev steal & outlined ws_steal_retry_slow,
        # zero-spill store-before-SATB lf-queue/ws-pop & unsigned %next-pow2 UBSan fix,
        # and lean ___gc_write_barrier_slow_val
        lean_w31 = LEAN_WAVE31_PATH.read_text()
        self.assertIsNone(re.search(r"\bsorry\b", lean_w31))
        for thm in (
            "raw_marks_fast_admit_implies_decoded_and_live",
            "raw_marks_corrupt_frame_forces_census_fallback",
            "raw_marks_unlive_or_overflow_forces_census",
            "raw_mark_invalid_sticky",
            "raw_dest_words_exact_sum_bound",
            "fast_admit_frames_count_positive",
            "ws_steal_empty_peek_skips_slots",
            "ws_steal_storm_exits_immediately",
            "ws_steal_thin_or_empty_exits_immediately",
            "ws_steal_retry_implies_single_peer_and_deep",
            "ws_steal_total_attempts_bounded",
            "ws_steal_or_exact_semantics",
            "ws_steal_aimd_decay_decreasing",
            "lfq_store_before_satb_exact_equiv",
            "lfq_store_before_satb_shades_live_ref",
            "lfq_store_before_satb_skips_immediate",
            "lfq_slot_ptr_dead_before_satb_call",
            "wb_dead_escape_guard_exact_equiv",
            "wb_already_escaped_is_noop",
            "wb_perm_target_immediate_return",
            "wb_static_dirty_guard_exact",
            "wb_young_still_escape_monotone",
            "wb_mature_card_mark_sets_both_escape_flags",
        ):
            self.assertRegex(lean_w31, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w31 = CBMC_WAVE31_PATH.read_text()
        for sym in ("MODEL_MAX_WORKERS", "MODEL_PROTOCOL", "__CPROVER_ASYNC_W"):
            self.assertIn(sym, cbmc_w31)
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w31)
            self.assertIn(macro, blueprint)

        for sym in (
            "validate_raw_break_chain",
            "validate_section_raw_marks_fast",
            "c->frames = fast_frames;",
        ):
            self.assertIn(sym, cp_src)
        for sym in (
            "ws_steal_retry_slow",
            "___CAST(___UWORD, ___MAX_FIX) >> 1",
        ):
            self.assertIn(sym, conc_src)
        self.assertTrue(
            ("(pt - t) == 1" in conc_src and "(pt - t) > 1" in conc_src)
            or ("(pt < b && (b - pt) > 1)" in conc_src and "if (pt >= b || (b - pt) <= 1)" in conc_src)
            or ("prev_t < b_raw && (b_raw - prev_t) > ___FIX(1)" in conc_src and "if (pt >= b || (b - pt) <= 1)" in conc_src)
            or ("(prev_t - t_raw) == ___FIX(1)" in conc_src and "(pt - t) > 1" in conc_src)
            or ("___conc_ws_steal_retry_eligible(prev_t, t_raw, b_raw, ___FIX(1))" in conc_src and "(pt - t) > 1" in conc_src)
            or ("___conc_ws_steal_retry_depth_ok(" in conc_src and "(pt - t) > 1" in conc_src)
            or ("___conc_ws_steal_retry_depth_tiered(" in conc_src and "___conc_ws_steal_retry_continue(" in conc_src)
            or ("___conc_ws_steal_retry_depth_tiered(" in conc_src and "___conc_ws_steal_retry_raw_continue(" in conc_src)
            or ("___conc_ws_steal_raw_retry_single(" in conc_src and "___conc_ws_steal_retry_raw_continue(" in conc_src)
        )
        self.assertTrue(
            "if (htyp == ___PERM)\n    return;" in gen_src
            or (
                "if (htyp == ___PERM)" in gen_src
                and "___conc_wb_perm_cache_admissible(" in gen_src
            )
        )
        for sym in (
            "___ps->mem.local_young_escaped_ == 0 ||",
            "___EXPECT_FALSE(vm->mem.nb_msections_static_ > 0)",
        ):
            self.assertIn(sym, gen_src)

        w31 = receipt["verificationResults"]["wave31ValidatedRawMarksStormStealZeroSpillLfqAndLeanWb"]
        self.assertEqual(w31["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w31["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w31["lean4UnboundedNProof"]["theoremsProved"], 23)
        self.assertEqual(w31["cbmcWave31ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w31["cbmcWave31ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w31["cbmcWave31ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w31["cbmcWave31PsoMutants"]["killed"], 5)
        self.assertEqual(w31["runtimeTsanQualification"]["passed"], 52)
        self.assertEqual(w31["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w31["runtimeAsanUbsanQualification"]["passed"], 52)
        self.assertEqual(w31["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w31["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w31["unifiedMulticoreMatrixAndStress"]["passed"], 208)

        # Wave 32 zero-hardcode unbounded-N Lean 4 proof + dynamic-thread CBMC PSO sweep
        # + active-young warm minor reclaim, multi-worker Major GC spare+2w headroom,
        # zero-spill CAS-before-WB lf-queue & single-pass nursery %make-lf-qseg,
        # collapsed fast_m_span + L1D prefetch mark_array, zero-sdiv base-10 fixnum->string,
        # and lossless 17-module lib/_num/*.scm modularization
        lean_w32 = LEAN_WAVE32_PATH.read_text()
        self.assertIsNone(re.search(r"\bsorry\b", lean_w32))
        for thm in (
            "minor_active_warm_budget_nonneg",
            "minor_active_within_budget_skips_madvise",
            "minor_active_above_budget_reclaims",
            "minor_max_heap_never_skips_reclaim",
            "major_gc_always_reclaims_all_drained_hard",
            "major_headroom_admit_requires_min_words",
            "major_headroom_strictly_extends_pool_bound",
            "major_headroom_max_new_mmap_bounded",
            "major_headroom_zero_mmap_when_spares_cover",
            "major_headroom_max_heap_forces_census",
            "lfq_enq_cas_before_wb_sound_under_no_int",
            "lfq_enq_cas_before_wb_skips_cancelled_slot",
            "lfq_enq_cas_before_wb_no_satb_needed",
            "lfq_enq_slot_ptr_not_live_across_cas",
            "lfq_seg_single_pass_exact_word_count",
            "lfq_seg_single_pass_disjoint_ctrl_and_payload",
            "fast_m_span_equiv_three_way_guard",
            "fast_m_span_zero_during_major_marking",
            "fast_m_span_front_cache_sound_non_evac",
            "min_fix_unsigned_abs_no_overflow",
            "div100_step_reconstructs_value",
            "div100_digit_pair_table_in_bounds",
            "fixnum_str_len_bounded_for_64bit",
            "fixnum_str_nursery_fallback_preserves_exact_value",
        ):
            self.assertRegex(lean_w32, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w32 = CBMC_WAVE32_PATH.read_text()
        for sym in ("MODEL_MAX_WORKERS", "MODEL_PROTOCOL", "__CPROVER_ASYNC_W"):
            self.assertIn(sym, cbmc_w32)
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w32)
            self.assertIn(macro, blueprint)

        mov_sec_src = (ROOT / "vendor/gambit/lib/_mem/movable-sections.inc").read_text()
        copy_res_src = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        num_orch_src = (ROOT / "vendor/gambit/lib/_num.scm").read_text()
        num_cdecls_src = (ROOT / "vendor/gambit/lib/_num/c-decls.scm").read_text()
        num_str_src = read_scm_with_fragments("vendor/gambit/lib/_num/string-conversion.scm")
        lib_mk_src = (ROOT / "vendor/gambit/lib/makefile.in").read_text()

        self.assertIn("active_warm_keep", mov_sec_src)
        self.assertTrue(
            "pool_budget += 2 * w;" in cp_src
            or "pool_budget += 3 * w;" in cp_src
        )
        self.assertTrue(
            "const ___UWORD fast_m_span = (is_minor && !major_marking) ? m_span : 0;" in copy_res_src
            or "work->round_fast_m_span_ = (is_minor && !major_marking) ? m_span : 0;" in copy_res_src
        )
        self.assertTrue(
            "__builtin_prefetch(___BODY0(pf_obj) - 1, 0, 3);" in copy_res_src
            or "___conc_mark_dual_prefetch_kind_mru2(" in copy_res_src
        )
        self.assertIn("___VECTOR_FROM_START(p)", conc_src)
        self.assertTrue(
            "___num_dec_pairs" in num_cdecls_src
            or "___conc_dec_pairs_table" in read_conc_primitives_tree()
        )
        self.assertIn("___num_format_fixnum_dec", num_cdecls_src)
        self.assertIn("macro-fixnum->string-base10-fast", num_str_src)
        self.assertIn('(##include "_num/string-conversion.scm")', num_orch_src)
        self.assertIn("NUM_SOURCES =", lib_mk_src)

        w32 = receipt["verificationResults"]["wave32WarmMinorReclaimMajorHeadroomZeroSpillEnqAndFastNumStr"]
        self.assertEqual(w32["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w32["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w32["lean4UnboundedNProof"]["theoremsProved"], 24)
        self.assertEqual(w32["cbmcWave32ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w32["cbmcWave32ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w32["cbmcWave32ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w32["cbmcWave32PsoMutants"]["killed"], 5)
        self.assertEqual(w32["runtimeTsanQualification"]["passed"], 54)
        self.assertEqual(w32["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w32["runtimeAsanUbsanQualification"]["passed"], 54)
        self.assertEqual(w32["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w32["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w32["unifiedMulticoreMatrixAndStress"]["passed"], 212)

        # Wave 33: batched skip-imm/___PERM + dirty-only global root scan,
        # dynamic dedicated (128) vs oversubscribed (32) empty-yield cadence with
        # capped 3-tier relax ladder (max 4, sum31=71, sum127=455), zero-load
        # SRFI-230 absent-order + sealed-type single-pointer fast path, and
        # pointer-hoisted post-increment base-10 fixnum->string char copy
        lean_w33 = LEAN_WAVE33_PATH.read_text()
        self.assertIsNone(re.search(r"\bsorry\b", lean_w33))
        for thm in (
            "global_cell_skip_imm_and_perm_exact",
            "global_cell_writeback_dirty_only_exact",
            "global_cell_movable_or_forw_never_skipped",
            "global_unset_prim_clear_idempotent",
            "global_batch_capacity_bounds_page",
            "global_no_worker_preserves_check",
            "yield_thr_dedicated_is_128",
            "yield_thr_oversub_is_32",
            "yield_oversub_sum_relax_preserved_71",
            "yield_dedicated_relax_monotone",
            "yield_dedicated_os_hint_bounded_period",
            "yield_steal_mask_poll_every_8",
            "srfi230_sealed_type_fast_check_equiv",
            "srfi230_absent_order_maps_to_seq_cst",
            "srfi230_valid_load_orders_exact",
            "srfi230_valid_store_orders_exact",
            "srfi230_valid_rmw_orders_exact",
            "srfi230_absent_unforgeable_never_invalid",
            "num_fmt_pos_strictly_lt_24",
            "num_do_while_copy_count_exact",
            "num_do_while_copy_matches_indexed",
            "num_trailing_word_zeroed_before_copy",
            "num_copy_word_span_within_total_words",
            "num_nursery_bump_no_fudge_entry",
        ):
            self.assertRegex(lean_w33, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w33 = CBMC_WAVE33_PATH.read_text()
        for sym in ("MODEL_MAX_WORKERS", "MODEL_PROTOCOL", "__CPROVER_ASYNC_W"):
            self.assertIn(sym, cbmc_w33)
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w33)
            self.assertIn(macro, blueprint)

        root_orig_src = (ROOT / "vendor/gambit/lib/_mem/root-origins.inc").read_text()
        setup_c_src = (ROOT / "vendor/gambit/lib/setup.c").read_text() + "\n" + "\n".join(
            p.read_text() for p in sorted((ROOT / "vendor/gambit/lib/_setup").glob("*.inc"))
        )
        mem_life_src = (ROOT / "vendor/gambit/lib/_mem/memory-lifecycle.inc").read_text()
        smp_thr_src = read_scm_with_fragments("vendor/gambit/lib/_thread/smp-thread-ops.scm")
        srfi230_src = (ROOT / "vendor/gambit/lib/srfi/230/230.scm").read_text()

        self.assertIn("flush_global_cell_batch", root_orig_src)
        self.assertTrue(
            "? 128 : 32" in setup_c_src
            or "? 256 : 32" in setup_c_src
            or "? 256u : 32u" in setup_c_src
        )
        self.assertTrue(
            "yield_os_hint_threshold_ = 128;" in mem_life_src
            or "yield_os_hint_threshold_ = 256;" in mem_life_src
            or "___conc_pack_dual_thr(256u, 256u)" in mem_life_src
        )
        self.assertTrue(
            "(___s < 8u) ? 1 : (___s < 24u) ? 2 : 4;" in smp_thr_src
            or "(___s < 8u) ? 1 : (___s < 24u) ? 2 : (___s < 48u) ? 4 : (___s < 80u) ? 8 : 16;" in smp_thr_src
            or ("___conc_yield_decide" in smp_thr_src and "if (streak < 8u) return 1u;" in conc_prim_h)
        )
        self.assertIn("macro-atomic-fxbox-fast?", srfi230_src)
        self.assertIn("(macro-absent-obj)", srfi230_src)
        self.assertTrue(
            "const unsigned char *src" in num_cdecls_src
            or ("___conc_format_u64_dec_u32" in num_cdecls_src and "___conc_u64_digits10" in num_cdecls_src)
        )

        w33 = receipt["verificationResults"]["wave33BatchedGlobalRootDedicatedYieldSrfi230FastAndHoistedNumStr"]
        self.assertEqual(w33["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w33["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w33["lean4UnboundedNProof"]["theoremsProved"], 24)
        self.assertEqual(w33["cbmcWave33ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w33["cbmcWave33ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w33["cbmcWave33ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w33["cbmcWave33PsoMutants"]["killed"], 5)
        self.assertEqual(w33["runtimeTsanQualification"]["passed"], 56)
        self.assertEqual(w33["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w33["runtimeAsanUbsanQualification"]["passed"], 56)
        self.assertEqual(w33["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w33["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w33["unifiedMulticoreMatrixAndStress"]["passed"], 216)

        # Wave 34: worker-cached GC round context + inline zero-prologue mark_array pre-filter,
        # zero-field movable leaf & inlined chunk scanner, lock-bracketed chunk FIFO (-67% dmb)
        # + livelock-free work_gen wakeup, single-pass always_inline keyword parser + aligned
        # 2-pair unrolled rest builder, and lossless 9-module lib/_io/*.scm modularization
        lean_w34 = LEAN_WAVE34_PATH.read_text()
        self.assertIsNone(re.search(r"\bsorry\b", lean_w34))
        for thm in (
            "fast_m_span_zero_during_major_marking",
            "fast_m_span_zero_during_major_gc",
            "fast_skip_disabled_during_major_marking",
            "inline_skip_preserves_slot_value",
            "young_evac_forw_never_inline_skipped",
            "trim_lead_preserves_mark_slice",
            "trim_lead_empty_iff_all_skippable",
            "all_skippable_mark_is_identity",
            "trim_trail_empty_iff_all_skippable",
            "zero_field_leaf_has_zero_remaining",
            "zero_field_leaf_direct_done_eq_two_step",
            "worker_round_cache_exact",
            "pack_unpack_roundtrip",
            "gen_advance_preserves_active",
            "active_dec_preserves_gen",
            "lock_bracketed_fifo_establishes_hb",
            "work_gen_advance_monotonic_for_all_N",
            "work_gen_wait_no_spurious_reentry_on_stale_mask",
            "work_gen_no_lost_wakeup_order",
            "terminated_state_zero_resurrection",
            "guarded_wake_preserves_bound",
            "last_worker_terminates_round",
            "kdp_match_implies_is_keyword",
            "bind_forward_aux_seen_true",
            "single_pass_forward_binding_exact",
            "keyword_dispatch_unbounded_arity_exact",
            "single_pass_prefix_pairs_exact",
            "single_pass_fnk_exact",
            "single_pass_unknown_key_exact",
            "unrolled_pair_builder_exact_words",
            "aligned_pair_endpoint_exact",
            "modular_concat_preserves_length",
            "io_nine_module_partition_sum",
        ):
            self.assertRegex(lean_w34, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w34 = CBMC_WAVE34_PATH.read_text()
        for sym in ("MODEL_MAX_WORKERS", "MODEL_PROTOCOL", "__CPROVER_ASYNC_PUB", "__CPROVER_ASYNC_IDL"):
            self.assertIn(sym, cbmc_w34)
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w34)
            self.assertIn(macro, blueprint)

        collector_h_src = (ROOT / "vendor/gambit/lib/collector.h").read_text()
        obj_scan_src = (ROOT / "vendor/gambit/lib/_mem/object-scanning.inc").read_text()
        coll_round_src = (ROOT / "vendor/gambit/lib/_mem/collection-round.inc").read_text()
        kernel_cdecls_src = (ROOT / "vendor/gambit/lib/_kernel/c-decls.scm").read_text()
        kernel_handlers_src = read_scm_with_fragments("vendor/gambit/lib/_kernel/handlers.scm")
        io_orch_src = (ROOT / "vendor/gambit/lib/_io.scm").read_text()

        self.assertIn("round_fast_m_span_", collector_h_src)
        self.assertIn("init_worker_round_cache", copy_res_src)
        self.assertIn("mark_array_slow", copy_res_src)
        self.assertIn("scan_movable_chunk_obj", obj_scan_src)
        self.assertIn("init_worker_round_cache(work)", coll_round_src)
        self.assertIn("___parse_key_args_fast", kernel_cdecls_src)
        self.assertIn("___parse_key_args_slow", kernel_cdecls_src)
        self.assertIn("___rest_build_pairs_fast", kernel_cdecls_src)
        self.assertIn("___parse_key_args_fast", kernel_handlers_src)
        self.assertIn("___rest_build_pairs_fast", kernel_handlers_src)
        self.assertIn("IO_SOURCES =", lib_mk_src)
        for io_mod in (
            "exceptions-env.scm",
            "psettings.scm",
            "device-ports.scm",
            "vector-ports.scm",
            "generic-ports.scm",
            "tty-process-net.scm",
            "dir-event-open.scm",
            "writer.scm",
            "reader.scm",
        ):
            self.assertIn(f'(##include "_io/{io_mod}")', io_orch_src)
            self.assertTrue((ROOT / "vendor/gambit/lib/_io" / io_mod).is_file())

        w34 = receipt["verificationResults"]["wave34ScanFastChunkFifoSinglePassKeyAndIoMod"]
        self.assertEqual(w34["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w34["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w34["lean4UnboundedNProof"]["theoremsProved"], 33)
        self.assertEqual(w34["cbmcWave34ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w34["cbmcWave34ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w34["cbmcWave34ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w34["cbmcWave34PsoMutants"]["killed"], 5)
        self.assertEqual(w34["losslessIoModularization"]["smpExactCDiffLines"], 0)
        self.assertEqual(w34["losslessIoModularization"]["nonSmpExactCDiffLines"], 0)
        self.assertEqual(w34["runtimeTsanQualification"]["passed"], 58)
        self.assertEqual(w34["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w34["runtimeAsanUbsanQualification"]["passed"], 58)
        self.assertEqual(w34["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w34["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w34["unifiedMulticoreMatrixAndStress"]["passed"], 220)
        self.assertEqual(w34["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)

        # Wave 35: worker-cached copy reservation + cold outlining (-54.6% mark_array_slow),
        # direct-hit elems[0] + single-pass local-nursery COW concurrent-table-set! (-48.1%),
        # outlined ##thread-yield-steal! (-56.0%) + zero-spill rest fast-path,
        # and lossless 8-module lib/_eval/*.scm modularization
        lean_w35 = LEAN_WAVE35_PATH.read_text()
        self.assertIsNone(re.search(r"\bsorry\b", lean_w35))
        for thm in (
            "cached_epoch_matches_live",
            "cached_single_matches_live",
            "cached_census_dest_matches_live",
            "uninitialized_cache_falls_back_to_live",
            "copy_charge_exceeds_frozen_census_fails_closed",
            "copy_charge_within_census_admitted",
            "small_copy_straight_line_exact",
            "copy_refill_demand_positive",
            "direct_hit_lookup_equiv_ref",
            "direct_hit_find_idx_equiv_ref",
            "cow_set_lookup_hit",
            "cow_set_preserves_other_keys",
            "cow_set_length_update",
            "cow_set_length_insert",
            "nursery_bump_disjoint_and_within_limit",
            "unbounded_bucket_dispatch_exact",
            "count_delta_zero_on_update",
            "count_delta_zero_on_cas_fail",
            "count_delta_one_on_insert_win",
            "failed_cas_hp_strictly_monotonic",
            "steal_miss_releases_all_locks",
            "steal_hit_outlined_releases_all_locks",
            "steal_scan_hops_bounded",
            "rest_fast_path_independent_of_slow_locals",
            "modular_concat_preserves_length",
            "eval_eight_module_partition_sum",
        ):
            self.assertRegex(lean_w35, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w35 = CBMC_WAVE35_PATH.read_text()
        for sym in ("MODEL_MAX_WORKERS", "MODEL_PROTOCOL", "__CPROVER_ASYNC_W"):
            self.assertIn(sym, cbmc_w35)
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w35)
            self.assertIn(macro, blueprint)

        eval_orch_src = (ROOT / "vendor/gambit/lib/_eval.scm").read_text()
        self.assertIn("round_census_dest_words_", collector_h_src)
        for sym in (
            "gc_copy_fatal_cold",
            "reserve_copy_refill_slow",
            "commit_copy_census_exceeded_cold",
            "mark_still_obj_slow",
            "wait_forw_in_progress_slow",
        ):
            self.assertIn(sym, copy_res_src)
        self.assertIn("%ct-fixnum-set-fast!", conc_src)
        self.assertTrue(
            "___conc_ct_set_fast_eligible(" in conc_src
            or "___conc_ct_set_fast_bytes_ok(" in conc_src
        )
        self.assertTrue(
            ", 64)" in conc_src
            or "(uint64_t)(64u * ___WS)" in conc_src
        )
        self.assertIn("##thread-yield-steal-local-switch!", smp_thr_src)
        self.assertIn("##thread-yield-steal-switch!", smp_thr_src)
        self.assertIn("EVAL_SOURCES =", lib_mk_src)
        for eval_mod in (
            "code-source.scm",
            "cte.scm",
            "utilities.scm",
            "context-top.scm",
            "comp-aux.scm",
            "cprc-core.scm",
            "cprc-procs.scm",
            "interaction-env.scm",
        ):
            self.assertIn(f'(##include "_eval/{eval_mod}")', eval_orch_src)
            self.assertTrue((ROOT / "vendor/gambit/lib/_eval" / eval_mod).is_file())

        w35 = receipt["verificationResults"]["wave35CopyCacheNurseryCowTableOutlinedStealAndEvalMod"]
        self.assertEqual(w35["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w35["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w35["lean4UnboundedNProof"]["theoremsProved"], 26)
        self.assertEqual(w35["cbmcWave35ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w35["cbmcWave35ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w35["cbmcWave35ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w35["cbmcWave35PsoMutants"]["killed"], 5)
        self.assertEqual(w35["losslessEvalModularization"]["smpExactCDiffLines"], 0)
        self.assertEqual(w35["losslessEvalModularization"]["nonSmpExactCDiffLines"], 0)
        self.assertEqual(w35["runtimeTsanQualification"]["passed"], 60)
        self.assertEqual(w35["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w35["runtimeAsanUbsanQualification"]["passed"], 60)
        self.assertEqual(w35["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w35["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w35["unifiedMulticoreMatrixAndStress"]["passed"], 224)
        self.assertEqual(w35["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)

        # Wave 36: zero-frame tail-call leaf SATB barriers (-31.6% SATB / -59.4% val),
        # mature->mature header-address WB bypass, empty/singleton fast-path define-rbtree,
        # sealed-type single-pointer gambit/concurrent + zero-shift empty peek,
        # zero-frame 16x-unrolled length, upstream os_io.c C23 UB fix,
        # and lossless 7-module lib/_repl/*.scm modularization
        lean_w36 = LEAN_WAVE36_PATH.read_text()
        self.assertIsNone(re.search(r"\bsorry\b", lean_w36))
        for thm in (
            "satb_leaf_tail_call_exact_equiv",
            "satb_local_nursery_skipped",
            "satb_cached_young_skipped",
            "satb_seen_hit_same_epoch_noop",
            "satb_epoch_mismatch_resets_and_logs",
            "satb_range_hoisted_filter_exact",
            "hdr_addr_in_half_for_zero_word_obj",
            "wb_mature_fast_bypass_exact",
            "wb_mature_fast_bypass_zero_static_immediate",
            "rbtree_empty_insert_exact_state",
            "rbtree_empty_insert_sentinel_writes_reduced",
            "rbtree_singleton_remove_exact_state",
            "rbtree_singleton_remove_sentinel_writes_reduced",
            "rbtree_dirty_only_sentinel_parent_exact",
            "rbtree_dirty_only_root_blacken_exact",
            "rbtree_fixup_skip_sentinel_blacken_exact",
            "conc_sealed_type_fast_check_equiv",
            "tagged_fixnum_lt_equiv",
            "chunk_length_inner_invariant",
            "chunk_length_inner_acc_mono",
            "chunk_length_inner_shrinks_or_done",
            "chunk_length_go_exact",
            "chunk_length_16_exact",
            "chunk_length_bounded_poll_interval",
            "modular_concat_preserves_length",
            "repl_seven_module_partition_sum",
        ):
            self.assertRegex(lean_w36, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w36 = CBMC_WAVE36_PATH.read_text()
        for sym in ("MODEL_MAX_WORKERS", "MODEL_PROTOCOL", "__CPROVER_ASYNC_W"):
            self.assertIn(sym, cbmc_w36)
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w36)
            self.assertIn(macro, blueprint)

        for sym in (
            "___SATB_COLD_NOINLINE",
            "gc_satb_flush_slow",
            "gc_satb_reset_seen_and_record_cold",
            "gc_satb_barrier_val_leaf",
        ):
            self.assertIn(sym, cm_src)
        self.assertIn("vhdr - sec_lo < half_bytes", gen_src)
        self.assertIn("Empty-tree fast path", thread_hdr)
        for sym in (
            "macro-lf-stack-fast?",
            "macro-lf-queue-fast?",
            "macro-ws-deque-fast?",
            "macro-concurrent-table-fast?",
        ):
            self.assertIn(sym, conc_src)
        list_scm_src = (ROOT / "vendor/gambit/lib/gambit/list/list.scm").read_text() + "".join(
            p.read_text()
            for p in sorted((ROOT / "vendor/gambit/lib/gambit/list/parts").glob("*.scm"))
        )
        self.assertIn("macro-length-unroll-prim", list_scm_src)
        self.assertIn("macro-length-unroll-checked", list_scm_src)
        self.assertIn("if (cbuf_avail <= 0)", os_io_src)
        repl_orch_src = (ROOT / "vendor/gambit/lib/_repl.scm").read_text()
        self.assertIn("REPL_SOURCES =", lib_mk_src)
        for repl_mod in (
            "decompile.scm",
            "inspection.scm",
            "commands.scm",
            "trace-step.scm",
            "channels.scm",
            "loop-core.scm",
            "tools-server.scm",
        ):
            self.assertIn(f'(##include "_repl/{repl_mod}")', repl_orch_src)
            self.assertTrue((ROOT / "vendor/gambit/lib/_repl" / repl_mod).is_file())

        w36 = receipt["verificationResults"]["wave36LeafSatbFastRbtreeSealedConcAndReplMod"]
        self.assertEqual(w36["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w36["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w36["lean4UnboundedNProof"]["theoremsProved"], 26)
        self.assertEqual(w36["cbmcWave36ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w36["cbmcWave36ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w36["cbmcWave36ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w36["cbmcWave36PsoMutants"]["killed"], 5)
        self.assertEqual(w36["losslessReplModularization"]["smpExactCDiffLines"], 0)
        self.assertEqual(w36["losslessReplModularization"]["nonSmpExactCDiffLines"], 0)
        self.assertEqual(w36["runtimeTsanQualification"]["passed"], 62)
        self.assertEqual(w36["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w36["runtimeAsanUbsanQualification"]["passed"], 62)
        self.assertEqual(w36["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w36["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w36["unifiedMulticoreMatrixAndStress"]["passed"], 228)
        self.assertEqual(w36["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)

        # Wave 37: Stage Review (Waves 22-36), global VM-wide cached-context host exit
        # (_Generic ___W_CTX), zero-bounce end_heap_chunk + single-worker lockless chunk FIFO,
        # inline ___PERM/___FORW mark_array pre-filter, call-site immediate-slot SATB filter,
        # and lossless 7-module lib/_system/*.scm modularization
        self.assertTrue(STAGE_REVIEW_W22_36_PATH.is_file())
        self.assertIn("stage-review-wave22-36.org", blueprint)
        lean_w37 = LEAN_WAVE37_PATH.read_text()
        self.assertIsNone(re.search(r"\bsorry\b", lean_w37))
        for thm in (
            "host_exit_cached_exact_state_equiv",
            "host_exit_cached_reload_reduction",
            "host_exit_cached_strictly_fewer_loads",
            "generic_wctx_standalone_fallback",
            "generic_wctx_scoped_matches_ps_context",
            "write_regs_range_preserves_pc_hp_fp",
            "write_regs_range_sets_low_regs",
            "write_regs_range_preserves_high_regs",
            "single_worker_push_exact_equiv",
            "single_worker_pop_exact_equiv",
            "fifo_push_preserves_inv",
            "fifo_pop_preserves_inv",
            "all_active_end_heap_chunk_zero_rmw",
            "idle_present_end_heap_chunk_bumps_gen",
            "idle_waiter_woken_on_chunk_publish",
            "final_active_worker_unconditionally_wakes_waiters",
            "active_producer_drains_before_termination",
            "fast_inline_slot_matches_slow",
            "mark_array_prefilter_exact_equiv",
            "mark_array_prefilter_all_fast_zero_slow_calls",
            "forw_in_progress_not_inline_fast",
            "movable_and_still_not_inline_fast",
            "satb_callsite_filter_exact_log_equiv",
            "satb_callsite_inactive_zero_calls",
            "satb_callsite_imm_zero_indirect_calls",
            "satb_callsite_heap_logs_exact_addr",
            "system_module_count_exact",
            "system_module_lines_sum_exact",
            "system_module_all_nonempty",
            "system_modular_concat_lossless",
        ):
            self.assertRegex(lean_w37, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w37 = CBMC_WAVE37_PATH.read_text()
        for sym in ("MODEL_MAX_WORKERS", "MODEL_PROTOCOL", "__CPROVER_ASYNC_1"):
            self.assertIn(sym, cbmc_w37)
        for macro in ("MUTANT_1", "MUTANT_2", "MUTANT_3", "MUTANT_4", "MUTANT_5"):
            self.assertIn(macro, cbmc_w37)
            self.assertIn(macro, blueprint)

        stack_ops_hdr = (ROOT / "vendor/gambit/include/_gambit/stack_operations.h.in").read_text()
        gvm_regs_hdr = (ROOT / "vendor/gambit/include/_gambit/gvm_registers.h.in").read_text()
        mem_state_hdr = (ROOT / "vendor/gambit/include/_gambit/memory_state.h.in").read_text()
        gvm_ops_hdr = (ROOT / "vendor/gambit/include/_gambit/gvm_operations.h.in").read_text()
        collector_hdr = (ROOT / "vendor/gambit/lib/collector.h").read_text()
        heap_sec_src = (ROOT / "vendor/gambit/lib/_mem/heap-sections.inc").read_text()
        copy_res_src = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()

        for sym in ("___HAVE_C11_WCTX", "___W_CTX", "___WITH_WCTX"):
            self.assertIn(sym, stack_ops_hdr)
        self.assertIn("___W_CTX->r[0]=___r0;", gvm_regs_hdr)
        self.assertIn("___WITH_WCTX(___ST_R1_TO_R4)", gvm_regs_hdr)
        self.assertIn("___EXT(___gc_satb_barrier_val)(___gwb_p, ___gwb_old)", mem_state_hdr)
        self.assertIn("___EXT(___gc_satb_barrier_val)(___ps, ___ct_old)", gvm_ops_hdr)
        self.assertIn("round_worker_count_", collector_hdr)
        self.assertIn("work->round_worker_count_", heap_sec_src)
        self.assertIn("head != ___GC_FWD_IN_PROGRESS", copy_res_src)

        sys_orch_src = (ROOT / "vendor/gambit/lib/_system.scm").read_text()
        self.assertIn("SYSTEM_SOURCES =", lib_mk_src)
        for sys_mod in (
            "types-quasiquote.scm",
            "equality.scm",
            "hashing.scm",
            "tables.scm",
            "serial.scm",
            "serialize.scm",
            "deserialize.scm",
        ):
            self.assertIn(f'(##include "_system/{sys_mod}")', sys_orch_src)
            self.assertTrue((ROOT / "vendor/gambit/lib/_system" / sys_mod).is_file())

        w37 = receipt["verificationResults"]["wave37CachedCtxExitZeroBounceChunkInlineSatbAndSystemMod"]
        self.assertEqual(w37["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w37["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w37["lean4UnboundedNProof"]["theoremsProved"], 30)
        self.assertEqual(w37["cbmcWave37ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w37["cbmcWave37ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w37["cbmcWave37ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w37["cbmcWave37PsoMutants"]["killed"], 5)
        self.assertEqual(w37["losslessSystemModularization"]["smpExactCDiffLines"], 0)
        self.assertEqual(w37["losslessSystemModularization"]["nonSmpExactCDiffLines"], 0)
        self.assertEqual(w37["runtimeTsanQualification"]["passed"], 64)
        self.assertEqual(w37["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w37["runtimeAsanUbsanQualification"]["passed"], 64)
        self.assertEqual(w37["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w37["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w37["unifiedMulticoreMatrixAndStress"]["passed"], 232)
        self.assertEqual(w37["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)

        obj_scan_src = (ROOT / "vendor/gambit/lib/_mem/object-scanning.inc").read_text()
        copy_plan_src = (ROOT / "vendor/gambit/lib/_mem/copy-planning.inc").read_text()
        copy_res_src = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        cap_res_src = (ROOT / "vendor/gambit/lib/_mem/capacity-resize.inc").read_text()
        thread_ops_src = read_scm_with_fragments("vendor/gambit/lib/_thread/smp-thread-ops.scm")
        setup_c_src = (ROOT / "vendor/gambit/lib/setup.c").read_text() + "\n" + "\n".join(
            p.read_text() for p in sorted((ROOT / "vendor/gambit/lib/_setup").glob("*.inc"))
        )
        conc_scm_src = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        self.assertIn("___WORD_FETCH_OR_ACQ_REL(&scan_bits[w]", obj_scan_src)
        self.assertTrue(
            "mature_radix_lookup_ro(vm, hdr_addr)" in copy_plan_src
            or "mature_radix_lookup_ro(work->vm, hdr_addr)" in copy_plan_src
        )
        self.assertTrue(
            "(___s < 80u) ? 8 : 16" in thread_ops_src
            or ("___conc_yield_decide" in thread_ops_src and "if (streak < 80u) return 8u;" in conc_prim_h)
            or ("___conc_yield_decide" in thread_ops_src and "if (streak < 24u) return 2u;\n  return 4u;" in conc_prim_h)
        )
        self.assertTrue("? 256 : 32" in setup_c_src or "? 256u : 32u" in setup_c_src)
        self.assertTrue(
            "for (retry = 0; retry < 3; retry++)" in conc_scm_src
            or "for (retry = 0; retry < max_retries; retry++)" in conc_scm_src
            or "while (rem-- > 0)" in conc_scm_src
        )

        nonstd_orch_src = (ROOT / "vendor/gambit/lib/_nonstd.scm").read_text()
        self.assertIn("NONSTD_SOURCES =", lib_mk_src)
        for nonstd_mod in (
            "exceptions-and-checks.scm",
            "syntax-and-errors.scm",
            "control-and-macros.scm",
            "records-and-types.scm",
            "runtime-utilities.scm",
            "file-and-os-info.scm",
            "pathnames.scm",
            "filesystem.scm",
            "six-and-codec.scm",
        ):
            self.assertIn(f'(##include "_nonstd/{nonstd_mod}")', nonstd_orch_src)
            self.assertTrue((ROOT / "vendor/gambit/lib/_nonstd" / nonstd_mod).is_file())

        w38 = receipt["verificationResults"]["wave38BatchScanCensusYieldAndNonstdMod"]
        lean_w38 = (ROOT / w38["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w38, re.M))
        for thm in (
            "fetchOr_comm",
            "batchDone_preserves_foreign_slot",
            "batchFastOk_post_all_done",
            "single_ldsetal_mutual_exclusion",
            "unpublished_rejects_batchFastOk",
            "fastCensusSkip_radix_sound",
            "fastCensusSkip_evacuating_never_skips",
            "yieldOsHintThreshold_bounds",
            "yieldStep_hits_os_hint_at_threshold",
            "wsShouldRetry_false_on_last_item",
            "wave38_combined_invariant",
        ):
            self.assertRegex(lean_w38, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)
        cbmc_w38 = (ROOT / w38["cbmcWave38ZeroHardcodeDynamicPso"]["model"]).read_text()
        for sym in ("MODEL_MAX_WORKERS", "PROFILE", "MUTANT", "__CPROVER_ASYNC_1"):
            self.assertIn(sym, cbmc_w38)
        self.assertEqual(w38["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w38["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w38["lean4UnboundedNProof"]["theoremsProved"], 42)
        self.assertEqual(w38["cbmcWave38ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w38["cbmcWave38ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w38["cbmcWave38ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w38["cbmcWave38PsoMutants"]["killed"], 5)
        self.assertEqual(w38["losslessNonstdModularization"]["smpExactCDiffLines"], 0)
        self.assertEqual(w38["losslessNonstdModularization"]["nonSmpExactCDiffLines"], 0)
        self.assertEqual(w38["runtimeTsanQualification"]["passed"], 66)
        self.assertEqual(w38["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w38["runtimeAsanUbsanQualification"]["passed"], 66)
        self.assertEqual(w38["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w38["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w38["unifiedMulticoreMatrixAndStress"]["passed"], 236)
        self.assertEqual(w38["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)

        # Wave 39: Chunk-wide hoisted pre-filter + batched mark_cells_slow,
        # parametric multi-worker Major GC fast admission & smart spare retention,
        # contention-aware Chase-Lev retry + coalesced MPMC ct_p, and lossless
        # 9-fragment lib/_setup/*.inc modularization (0-byte setup.o disasm diff).
        self.assertIn("mark_cells_slow", copy_res_src)
        self.assertTrue(
            "pending_cells[64]" in obj_scan_src
            or "pending_cells[___CONC_SCAN_PENDING_CAP]" in obj_scan_src
        )
        self.assertIn("pct_headroom", copy_plan_src)
        self.assertIn("nb_msections_mature_ >= 4", copy_plan_src)
        self.assertIn("explicit_contract", cap_res_src)
        self.assertTrue(
            "cas_backoff_streak_ >= 8u" in conc_scm_src
            or "cas_backoff_streak_ >= 6u" in conc_scm_src
            or "___conc_ws_retry_max_attempts(" in conc_scm_src
        )
        self.assertTrue(
            "t_live > t0 + 4 && t_live - h0 > 4" in conc_scm_src
            or "t_live >= t0 + 16 && t_live - h0 >= 16" in conc_scm_src
            or "___conc_lfq_ct_refresh_needed(" in conc_scm_src
        )

        setup_orch_src = (ROOT / "vendor/gambit/lib/setup.c").read_text()
        self.assertIn("SETUP_SOURCES =", lib_mk_src)
        for setup_frag in (
            "interrupts.inc",
            "sync-ops.inc",
            "vm-resize.inc",
            "module-setup.inc",
            "char-ops.inc",
            "num-ops.inc",
            "c-call-handler.inc",
            "runtime-options.inc",
            "program-setup.inc",
        ):
            self.assertIn(f'#include "_setup/{setup_frag}"', setup_orch_src)
            self.assertTrue((ROOT / "vendor/gambit/lib/_setup" / setup_frag).is_file())

        w39 = receipt["verificationResults"]["wave39BatchCellsMajorAdmissionAndSetupMod"]
        lean_w39 = (ROOT / w39["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w39, re.M))
        for thm in (
            "p1_slot_action_equivalence",
            "p1_chunk_completion_exact_coverage",
            "p1_flushed_equals_slow_count",
            "p2_legacy_budget_always_rejects_full_major",
            "p2_wave39_budget_admits_full_major",
            "p2_small_heap_preserves_adaptive_shrinking",
            "p2_explicit_gc_always_purges_spares",
            "p3_ws_no_duplicate_steal",
            "p3_ws_relaxed_empty_check_sound",
            "p3_lfq_ct_suppresses_redundant_store",
            "p4_setup_partition_exact",
            "p4_cumulative_modularized_lines",
        ):
            self.assertRegex(lean_w39, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)
        cbmc_w39 = (ROOT / w39["cbmcWave39ZeroHardcodeDynamicPso"]["model"]).read_text()
        for sym in (
            "MODEL_MAX_WORKERS",
            "MODEL_PHASE",
            "MUTANT_SKIP_FINAL_FLUSH",
            "MUTANT_DROP_RELEASE_FORW",
            "MUTANT_BYPASS_MAX_HEAP_GUARD",
            "MUTANT_KEEP_SPARE_ON_EXPLICIT_CONTRACT",
            "MUTANT_STEAL_WITHOUT_CAS",
            "__CPROVER_ASYNC_1",
        ):
            self.assertIn(sym, cbmc_w39)
        self.assertEqual(w39["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w39["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w39["lean4UnboundedNProof"]["theoremsProved"], 43)
        self.assertEqual(w39["cbmcWave39ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w39["cbmcWave39ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w39["cbmcWave39ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w39["cbmcWave39PsoMutants"]["killed"], 5)
        self.assertEqual(w39["losslessSetupModularization"]["setupObjDisasmDiffBytes"], 0)
        self.assertEqual(w39["losslessSetupModularization"]["cumulativeModularizedRuntimeLines"], 58621)
        self.assertEqual(w39["runtimeTsanQualification"]["passed"], 68)
        self.assertEqual(w39["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w39["runtimeAsanUbsanQualification"]["passed"], 68)
        self.assertEqual(w39["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w39["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w39["unifiedMulticoreMatrixAndStress"]["passed"], 240)
        self.assertEqual(w39["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)

        # Wave 40: Single-wake GC chunk publish + TTAS chunk FIFO + direct-arena
        # 0->1 + hoisted local_copied_words, single-pass contiguous dirty-card
        # run coalescing, reachable Chase-Lev >= 6u retry + CL2 svec[33] ct_p,
        # exact young_still_objs_ != 0 escape latch + local compaction in
        # ___heap_continue_on_free_section + os_io.c atomic port-slot stores,
        # and lossless 8-fragment lib/_c_intf/*.inc modularization (0-byte diff).
        coll_rnd_src = (ROOT / "vendor/gambit/lib/_mem/collection-round.inc").read_text()
        os_io_src = (ROOT / "vendor/gambit/lib/os_io.c").read_text() + "\n" + "\n".join(
            p.read_text() for p in sorted((ROOT / "vendor/gambit/lib/_os_io").glob("*.inc"))
        )
        self.assertIn("___gc_futex_wake_one_u32(&g->scan_state[tw])", heap_sec_src)
        self.assertIn("while (___WORD_LOAD_RELAXED(&owner->chunk_gate_) != 0)", heap_sec_src)
        self.assertIn("if (heap_msection != 0 && ___ps->mem.young_still_objs_ != 0)", heap_sec_src)
        self.assertIn("int eff_cap = ((cur & 0xFFFu) <= 1u) ? 256 : base_spin_cap;", coll_rnd_src)
        self.assertIn("commit_copy_ex", copy_res_src)
        self.assertIn("local_copied_words", copy_res_src)
        self.assertIn("while (idx + 1 < ncards && cards[idx + 1] == c_end + 1)", gen_src)
        self.assertIn("else if (slo == run_hi)", gen_src)
        self.assertIn("&& try_local_movable_nursery_gc(___ps))", alloc_lim_src)
        self.assertIn("___WORD_STORE_RELAXED(&___PORT_CHAR_WLO_FIELD(port)", os_io_src)
        self.assertIn("___WORD_STORE_RELAXED(&___PORT_CHAR_RHI_FIELD(port)", os_io_src)
        self.assertTrue(
            "cas_backoff_streak_ >= 6u" in conc_scm_src
            or "___conc_ws_retry_max_attempts(" in conc_scm_src
        )
        self.assertIn("&svec[33]", conc_scm_src)
        self.assertTrue(
            "t_live >= t0 + 16 && t_live - h0 >= 16" in conc_scm_src
            or "___conc_lfq_ct_refresh_needed(" in conc_scm_src
        )

        c_intf_orch_src = (ROOT / "vendor/gambit/lib/c_intf.c").read_text()
        self.assertIn("C_INTF_SOURCES =", lib_mk_src)
        for c_intf_frag in (
            "int64-arith.inc",
            "char-encoding.inc",
            "scm-to-c-scalars.inc",
            "scm-to-c-foreign.inc",
            "scm-to-c-strings.inc",
            "c-to-scm-scalars.inc",
            "c-to-scm-foreign.inc",
            "c-to-scm-strings.inc",
        ):
            self.assertIn(f'#include "_c_intf/{c_intf_frag}"', c_intf_orch_src)
            self.assertTrue((ROOT / "vendor/gambit/lib/_c_intf" / c_intf_frag).is_file())

        w40 = receipt["verificationResults"]["wave40GcWakeCardBatchStealAndCIntfMod"]
        lean_w40 = (ROOT / w40["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w40, re.M))
        for thm in (
            "p1_gc_scan_init_inv",
            "p1_wake_one_preserves_inv",
            "p1_final_active_wake_all_terminates_cleanly",
            "p1_eff_spin_cap_bounds",
            "p1_eff_spin_cap_tail_always_256",
            "p1_arena_chunk_publish_in_bounds",
            "p1_hoisted_copied_words_exact_conservation",
            "p2_coalesce_adjacent_interval_exact",
            "p2_coalesce_card_runs_never_increases_calls",
            "p2_coalesce_card_runs_exact_coverage",
            "p3_steal_streak_reaches_throttle_threshold",
            "p3_ws_no_duplicate_steal",
            "p3_lfq_cl2_ct_p_disjoint_from_cl0_and_cl1",
            "p3_lfq_ct_p_coalesce16_preserves_lower_bound",
            "p4_c_intf_partition_exact",
            "p4_cumulative_modularized_lines",
            "p5_set_heap_msection_preserves_soundness",
            "p5_empty_young_still_switch_avoids_false_latch",
            "p5_post_switch_wb_store_restores_latch",
            "p5_local_still_sweep_never_uaf",
            "wave40_combined_invariant",
        ):
            self.assertRegex(lean_w40, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)
        cbmc_w40 = (ROOT / w40["cbmcWave40ZeroHardcodeDynamicPso"]["model"]).read_text()
        for sym in (
            "MODEL_MAX_WORKERS",
            "MODEL_PHASE",
            "MUTANT_DROP_FINAL_WAKE_ALL",
            "MUTANT_SKIP_CARD_FINAL_FLUSH",
            "MUTANT_DROP_HOISTED_COPIED_FLUSH",
            "MUTANT_SKIP_YOUNG_STILL_SWITCH_LATCH",
            "MUTANT_STEAL_SKIP_DEKKER_LOAD",
            "MUTANT_CT_P_OVERESTIMATE_TAIL",
            "__CPROVER_ASYNC_1",
        ):
            self.assertIn(sym, cbmc_w40)
        self.assertEqual(w40["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w40["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w40["lean4UnboundedNProof"]["theoremsProved"], 54)
        self.assertEqual(w40["cbmcWave40ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w40["cbmcWave40ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w40["cbmcWave40ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w40["cbmcWave40PsoMutants"]["killed"], 6)
        self.assertEqual(w40["losslessCIntfModularization"]["cIntfObjDisasmDiffBytes"], 0)
        self.assertEqual(w40["losslessCIntfModularization"]["cumulativeModularizedRuntimeLines"], 65243)
        self.assertEqual(w40["runtimeTsanQualification"]["passed"], 70)
        self.assertEqual(w40["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w40["runtimeAsanUbsanQualification"]["passed"], 70)
        self.assertEqual(w40["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w40["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w40["unifiedMulticoreMatrixAndStress"]["passed"], 244)
        self.assertEqual(w40["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)

        # Wave 41: Per-half physical page residency (pages_dirty_mask) +
        # nursery-aligned warm_keep + parametric clamp(4*P,8,64) spare pool,
        # 128B cache-line barrier isolation + zero-RMW Dekker SYNC_SEND_MSG,
        # closed-tail single-transaction FAA MPMC lf-queue (ct_p == 448),
        # and lossless 10-fragment lib/_os_tty/*.inc modularization (0-byte diff).
        mem_state_src = (ROOT / "vendor/gambit/include/_gambit/memory_state.h.in").read_text()
        lifecycle_h_src = (ROOT / "vendor/gambit/lib/lifecycle.h").read_text()
        sync_ops_src = (ROOT / "vendor/gambit/lib/_setup/sync-ops.inc").read_text()
        mov_sec_src = (ROOT / "vendor/gambit/lib/_mem/movable-sections.inc").read_text()
        self.assertIn("___VOLATILE unsigned char pages_dirty_mask;", mem_state_src)
        self.assertIn("msection_mark_half_dirty", mov_sec_src)
        self.assertIn("msection_note_claim_dirty", mov_sec_src)
        self.assertIn("#define ___GC_MSECTION_SPARE_MAX 64", mov_sec_src)
        self.assertIn("gc_smp_active_young_sections(", mov_sec_src)
        self.assertIn("char sync_bar_gen_pad0[128];", lifecycle_h_src)
        self.assertIn("char fast_bar_split_pad[128];", lifecycle_h_src)
        self.assertIn("__atomic_store_n(&ps->field, (val), __ATOMIC_SEQ_CST)", sync_ops_src)
        self.assertIn("__atomic_load_n(wt_p, __ATOMIC_SEQ_CST)", sync_ops_src)
        self.assertTrue(
            "if (t == 448)" in conc_scm_src
            or "___conc_lfq_enq_ticket_is_seal_edge(" in conc_scm_src
            or "___conc_lfq_enq_ticket_raw_seal_edge(" in conc_scm_src
            or "___conc_lfq_enq_closed_ticket_is_first(" in conc_scm_src
            or "___conc_lfq_enq_closed_ticket_is_first_raw(" in conc_scm_src
        )
        self.assertTrue(
            "if (t0_raw >= ___FIX(448))" in conc_scm_src
            or "___conc_lfq_ct_raw_state(" in conc_scm_src
        )

        os_tty_orch_src = (ROOT / "vendor/gambit/lib/os_tty.c").read_text()
        self.assertIn("OS_TTY_SOURCES =", lib_mk_src)
        for os_tty_frag in (
            "extensible-string.inc",
            "device-raw-io.inc",
            "lineeditor-input-decoder.inc",
            "lineeditor-history.inc",
            "lineeditor-terminal-output.inc",
            "lineeditor-cursor-io.inc",
            "lineeditor-editing.inc",
            "lineeditor-completion-events.inc",
            "device-lifecycle.inc",
            "module-setup.inc",
        ):
            self.assertIn(f'#include "_os_tty/{os_tty_frag}"', os_tty_orch_src)
            self.assertTrue((ROOT / "vendor/gambit/lib/_os_tty" / os_tty_frag).is_file())

        w41 = receipt["verificationResults"]["wave41PageResidencyDekkerBarrierClosedTailLfqAndOsTtyMod"]
        lean_w41 = (ROOT / w41["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w41, re.M))
        for thm in (
            "freshSection_sound",
            "activate_sound",
            "softReclaim_sound",
            "softReclaim_skips_only_when_clean",
            "softReclaim_preserves_hardBit",
            "hardReclaim_sound",
            "hardReclaim_leaves_zero_residency",
            "applyPageTrace_sound",
            "wiping_mask_on_spare_pop_unsound",
            "warmKeep_major_zero",
            "warmKeep_bounded_heap_zero",
            "warmKeep_covers_active_nursery",
            "sparePoolCap_explicit_contract_zero",
            "sparePoolCap_bounds",
            "sparePoolCap_parametric_growth",
            "dekker_no_lost_wakeup",
            "send_zero_rmw_when_no_waiters",
            "dekker_seq_bump_breaks_futex_sleep",
            "barrier_cache_line_disjoint",
            "closed_tail_implies_all_tickets_issued",
            "consumer_closed_tail_faa_never_overreads",
            "producer_close_latch_enables_fast_path",
            "consumer_refresh_latches_closed_tail",
            "lfqPhysSlot_bounds",
            "lfqPhysSlot_injective",
            "osTty_fragment_count",
            "osTty_total_lines_conserved",
            "cumulative_modularized_lines_wave41",
        ):
            self.assertRegex(lean_w41, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)
        cbmc_w41 = (ROOT / w41["cbmcWave41ZeroHardcodeDynamicPso"]["model"]).read_text()
        for sym in (
            "MODEL_MAX_WORKERS",
            "MODEL_PHASE",
            "MUTANT_WIPE_DIRTY_MASK_ON_SPARE_POP",
            "MUTANT_HARD_RECLAIM_SKIPPED_AFTER_SOFT",
            "MUTANT_DEKKER_DROP_SEQ_CST_SEND",
            "MUTANT_DEKKER_SKIP_SEQ_BUMP",
            "MUTANT_BARRIER_DROP_WAITER_WAKE",
            "MUTANT_LFQ_EARLY_CLOSED_TAIL_LATCH",
            "__CPROVER_ASYNC_1",
        ):
            self.assertIn(sym, cbmc_w41)
            if sym.startswith("MUTANT_"):
                self.assertIn(sym, blueprint)
        self.assertEqual(w41["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w41["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w41["lean4UnboundedNProof"]["theoremsProved"], 32)
        self.assertEqual(w41["lean4UnboundedNProof"]["cumulativeLean4Files"], 23)
        self.assertEqual(w41["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 570)
        self.assertEqual(w41["cbmcWave41ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w41["cbmcWave41ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w41["cbmcWave41ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w41["cbmcWave41PsoMutants"]["killed"], 6)
        self.assertEqual(w41["losslessOsTtyModularization"]["osTtyObjDisasmDiffBytes"], 0)
        self.assertEqual(w41["losslessOsTtyModularization"]["cumulativeModularizedRuntimeLines"], 74150)
        self.assertEqual(w41["runtimeTsanQualification"]["passed"], 72)
        self.assertEqual(w41["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w41["runtimeAsanUbsanQualification"]["passed"], 72)
        self.assertEqual(w41["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w41["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w41["unifiedMulticoreMatrixAndStress"]["passed"], 248)
        self.assertEqual(w41["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)

        # Wave 42: Fused register-resident in-arena copy + outlined copy_movable_slow,
        # exhaustive 32-subtype scan_mature_object_fast, certified 45-host procedure-host
        # (gambit concurrent) + nursery %try-values-ok + zero-shift fixnum tickets,
        # and lossless 12-fragment lib/_os_io/*.inc modularization (0-byte diff).
        copy_res_src = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        obj_scan_src = (ROOT / "vendor/gambit/lib/_mem/object-scanning.inc").read_text()
        gen_src = (ROOT / "vendor/gambit/lib/_mem/generational.inc").read_text()
        self.assertIn("___gc_arena_fast_state", copy_res_src)
        self.assertIn("copy_movable_slow", copy_res_src)
        self.assertIn("___GC_FUSED_ARENA_COPY", copy_res_src)
        self.assertIn("___sVECTOR == 0 && ___sBOXVALUES == 5 && ___sJAZZ == 7", obj_scan_src)
        self.assertIn("scan_mature_object_fast", gen_src)
        self.assertIn("procedure-host)", conc_scm_src)
        self.assertIn("%try-values-ok", conc_scm_src)
        self.assertIn("___BEGIN_ALLOC_VALUES(2UL)", conc_scm_src)
        self.assertTrue(
            "t_raw < b_raw" in conc_scm_src
            or "___conc_ws_steal_bounds_state(" in conc_scm_src
            or "___conc_ws_steal_raw_deep(" in conc_scm_src
        )

        os_io_orch_src = (ROOT / "vendor/gambit/lib/os_io.c").read_text()
        self.assertIn("OS_IO_SOURCES =", lib_mk_src)
        for os_io_frag in (
            "device-groups.inc",
            "nonblocking-pumps.inc",
            "generic-devices.inc",
            "timer-and-byte-streams.inc",
            "serial-and-pipe-streams.inc",
            "process-and-tls.inc",
            "tcp-and-udp.inc",
            "dir-evqueue-and-files.inc",
            "process-spawn.inc",
            "device-open-core.inc",
            "device-open-net-dir.inc",
            "device-select-and-setup.inc",
        ):
            self.assertIn(f'#include "_os_io/{os_io_frag}"', os_io_orch_src)
            self.assertTrue((ROOT / "vendor/gambit/lib/_os_io" / os_io_frag).is_file())

        w42 = receipt["verificationResults"]["wave42FusedCopyMatureScanMultiHostConcAndOsIoMod"]
        lean_w42 = (ROOT / w42["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w42, re.M))
        for thm in (
            "fused_source_bounds_equiv",
            "fused_step_refines_ref_safe",
            "fused_step_traps_identically_on_census_overflow",
            "fused_batch_refines_ref_aux",
            "fused_batch_exact_refinement",
            "scan_mature_fast_exact_equiv",
            "scan_mature_partition_complete",
            "fx_lt_iff",
            "fx_ge_iff",
            "fx_add_one",
            "fx_sub_gt_one_iff",
            "try_values_ok_safe_and_exact",
            "os_io_12_fragment_line_conservation",
        ):
            self.assertRegex(lean_w42, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)
        cbmc_w42 = (ROOT / w42["cbmcWave42ZeroHardcodeDynamicPso"]["model"]).read_text()
        for sym in (
            "MODEL_MAX_WORKERS",
            "MODEL_PHASE",
            "MUTANT_SKIP_CURSOR_FLUSH_ON_EXIT",
            "MUTANT_SKIP_CENSUS_DEST_CHECK",
            "MUTANT_MATURE_SCAN_MISS_BOXVALUES",
            "MUTANT_NURSERY_VALUES_NO_LIMIT_CHECK",
            "MUTANT_WS_OWNER_DROP_DEKKER_FENCE",
            "MUTANT_LFQ_ZERO_SHIFT_WRONG_STEP",
            "__CPROVER_ASYNC_1",
        ):
            self.assertIn(sym, cbmc_w42)
            if sym.startswith("MUTANT_"):
                self.assertIn(sym, blueprint)
        self.assertEqual(w42["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w42["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w42["lean4UnboundedNProof"]["theoremsProved"], 13)
        self.assertEqual(w42["lean4UnboundedNProof"]["cumulativeLean4Files"], 24)
        self.assertEqual(w42["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 583)
        self.assertEqual(w42["cbmcWave42ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w42["cbmcWave42ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w42["cbmcWave42ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w42["cbmcWave42PsoMutants"]["killed"], 6)
        self.assertEqual(w42["losslessOsIoModularization"]["osIoObjDisasmDiffBytes"], 0)
        self.assertEqual(w42["losslessOsIoModularization"]["cumulativeModularizedRuntimeLines"], 88659)
        self.assertEqual(w42["arm64AndSanitizerAudits"]["installedConcurrentProcedureHosts"], 45)
        self.assertEqual(w42["arm64AndSanitizerAudits"]["installedConcurrentDmbIshCount"], 0)
        self.assertEqual(w42["runtimeTsanQualification"]["passed"], 74)
        self.assertEqual(w42["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w42["runtimeAsanUbsanQualification"]["passed"], 74)
        self.assertEqual(w42["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w42["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w42["unifiedMulticoreMatrixAndStress"]["passed"], 252)
        self.assertEqual(w42["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)

        # Wave 43: Zero-dereference 2-entry MRU + radix mature-skip & single-expansion
        # scan_complete_heap_chunk (-54.7% insns) + leaf-elided census_array,
        # mature-first zero-header-load write barrier, private-chunk zero-atomic
        # scan_bits publishing (ldset: 1 -> 0) + monotonic last_card elision +
        # epoch-safe 2-entry MRU, and lossless 0-byte-diff os_setup.c / os_files.c
        # modularization (cumulative 94,629 modularized runtime lines).
        self.assertIn("scan_word_batch_validate_partial", obj_scan_src)
        self.assertIn("mskip1", obj_scan_src)
        self.assertTrue("mature_radix_lookup_ro" in obj_scan_src or "mature_radix_lookup_bloom_ro" in obj_scan_src)
        self.assertIn("___sFOREIGN", copy_plan_src)
        self.assertIn("mskip1", copy_plan_src)
        self.assertIn("wb_find_mature_section", gen_src)
        self.assertIn("compute_private_scan_word_lo", copy_res_src)
        self.assertIn("private_scan_word_lo", copy_res_src)
        self.assertTrue(
            "publish_boundary_scan_ready_cold" in copy_res_src
            or ("___WORD_FETCH_OR_RELEASE_OR_PLAIN" in copy_res_src and "gc_copy_fatal_cold" in copy_res_src)
        )
        self.assertTrue(
            "afs.last_card" in copy_res_src
            or "___conc_afs_meta_last_card(afs.meta)" in copy_res_src
        )
        self.assertIn("mature_skip_bases_[1]", copy_res_src)

        os_setup_orch_src = (ROOT / "vendor/gambit/lib/os_setup.c").read_text()
        self.assertIn("OS_SETUP_SOURCES =", lib_mk_src)
        for os_setup_frag in (
            "posix-fd-and-stats.inc",
            "network-address-info.inc",
            "network-host-and-services.inc",
            "file-times-and-stat.inc",
            "user-group-and-pid.inc",
            "sys-info-and-module-setup.inc",
        ):
            self.assertIn(f'#include "_os_setup/{os_setup_frag}"', os_setup_orch_src)
            self.assertTrue((ROOT / "vendor/gambit/lib/_os_setup" / os_setup_frag).is_file())

        os_files_orch_src = (ROOT / "vendor/gambit/lib/os_files.c").read_text()
        self.assertIn("OS_FILES_SOURCES =", lib_mk_src)
        for os_files_frag in (
            "classic-macos-paths.inc",
            "long-path-and-windows.inc",
            "path-expansion-and-map.inc",
            "filesystem-ops.inc",
            "module-setup.inc",
        ):
            self.assertIn(f'#include "_os_files/{os_files_frag}"', os_files_orch_src)
            self.assertTrue((ROOT / "vendor/gambit/lib/_os_files" / os_files_frag).is_file())

        w43 = receipt["verificationResults"]["wave43ZeroDerefScanMatureFirstWbPrivateScanBitsAndOsMod"]
        lean_w43 = (ROOT / w43["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w43, re.M))
        for thm in (
            "p1_mru2_radix_exact_equiv",
            "p1_mru2_update_preserves_inv",
            "p1_unified_word_batch_exact",
            "p1_leaf_subtype_scan_noop",
            "p1_census_elide_leaf_exact_equiv",
            "p2_mature_disjoint_from_perm_and_still",
            "p2_mature_first_wb_exact_equiv",
            "p2_escaped_young_skips_val_classification",
            "p3_private_scan_word_lo_disjoint",
            "p3_private_word_no_concurrent_overlap",
            "p3_monotonic_card_start_elision",
            "p4_os_setup_and_os_files_total",
            "p4_cumulative_modularized_lines_wave43",
            "wave43_combined_invariant",
        ):
            self.assertRegex(lean_w43, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)
        cbmc_w43 = (ROOT / w43["cbmcWave43ZeroHardcodeDynamicPso"]["model"]).read_text()
        for sym in (
            "MODEL_MAX_WORKERS",
            "MODEL_PHASE",
            "MUTANT_DROP_CHUNK_RELEASE_FENCE",
            "MUTANT_STALE_LAST_CARD_ACROSS_REFILL",
            "MUTANT_SKIP_EVACUATING_MATURE_IN_MRU",
            "MUTANT_ELIDE_BOXVALUES_IN_CENSUS",
            "MUTANT_WB_SKIP_CARD_ON_MATURE_TO_YOUNG",
            "MUTANT_DROP_BOUNDARY_ATOMIC",
            "__CPROVER_ASYNC_1",
        ):
            self.assertIn(sym, cbmc_w43)
            if sym.startswith("MUTANT_"):
                self.assertIn(sym, blueprint)
        self.assertEqual(w43["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w43["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w43["lean4UnboundedNProof"]["theoremsProved"], 14)
        self.assertEqual(w43["lean4UnboundedNProof"]["cumulativeLean4Files"], 25)
        self.assertEqual(w43["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 597)
        self.assertEqual(w43["cbmcWave43ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w43["cbmcWave43ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w43["cbmcWave43ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w43["cbmcWave43PsoMutants"]["killed"], 6)
        self.assertEqual(w43["losslessOsSetupAndOsFilesModularization"]["osSetupObjDisasmDiffBytes"], 0)
        self.assertEqual(w43["losslessOsSetupAndOsFilesModularization"]["osFilesObjDisasmDiffBytes"], 0)
        self.assertEqual(w43["losslessOsSetupAndOsFilesModularization"]["cumulativeModularizedRuntimeLines"], 94629)
        self.assertEqual(w43["arm64AndSanitizerAudits"]["scanCompleteHeapChunkInsnsBefore"], 2096)
        self.assertEqual(w43["arm64AndSanitizerAudits"]["scanCompleteHeapChunkInsnsAfter"], 950)
        self.assertEqual(w43["arm64AndSanitizerAudits"]["markArraySlowHotLdsetAfter"], 0)
        self.assertEqual(w43["arm64AndSanitizerAudits"]["markCellsSlowHotLdsetAfter"], 0)
        self.assertEqual(w43["runtimeTsanQualification"]["passed"], 76)
        self.assertEqual(w43["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w43["runtimeAsanUbsanQualification"]["passed"], 76)
        self.assertEqual(w43["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w43["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w43["unifiedMulticoreMatrixAndStress"]["passed"], 256)
        self.assertEqual(w43["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)

        os_base_orch_src = (ROOT / "vendor/gambit/lib/os_base.c").read_text()
        self.assertIn("OS_BASE_SOURCES =", lib_mk_src)
        for os_base_frag in (
            "stdio-and-memory.inc",
            "program-startup.inc",
            "error-numbers.inc",
            "error-formatting.inc",
            "fp-intr-and-setup.inc",
        ):
            self.assertIn(f'#include "_os_base/{os_base_frag}"', os_base_orch_src)
            self.assertTrue((ROOT / "vendor/gambit/lib/_os_base" / os_base_frag).is_file())

        os_time_orch_src = (ROOT / "vendor/gambit/lib/os_time.c").read_text()
        self.assertIn("OS_TIME_SOURCES =", lib_mk_src)
        for os_time_frag in (
            "time-ops.inc",
            "time-setup-and-process.inc",
            "heartbeat-interrupt.inc",
            "module-setup.inc",
        ):
            self.assertIn(f'#include "_os_time/{os_time_frag}"', os_time_orch_src)
            self.assertTrue((ROOT / "vendor/gambit/lib/_os_time" / os_time_frag).is_file())

        main_orch_src = (ROOT / "vendor/gambit/lib/main.c").read_text()
        self.assertIn("MAIN_SOURCES =", lib_mk_src)
        for main_frag in (
            "option-helpers.inc",
            "main-entry.inc",
        ):
            self.assertIn(f'#include "_main/{main_frag}"', main_orch_src)
            self.assertTrue((ROOT / "vendor/gambit/lib/_main" / main_frag).is_file())

        w44 = receipt["verificationResults"]["wave44MajorAwareRemsetBatchConcMajorMruRemarkResizeAndOsMod"]
        self.assertTrue((ROOT / w44["stageReview2Doc"]).is_file())
        self.assertIn("stage-review-wave37-44-papers-and-leverage.org", blueprint)
        lean_w44 = (ROOT / w44["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w44, re.M))
        for thm in (
            "p1_bitmap_black_skip_equiv",
            "p1_monotonic_relaxed_bitmap_read_sound",
            "batchCollect_eq_filterMap",
            "p1_remset_batch_filter_exact_coverage",
            "p1_remset_leaf_subtype_noop",
            "p1_remset_census_bypass_exact",
            "p2_major_mru2_cached_base_exact",
            "p2_major_scan_subtype_partition_exact",
            "p2_major_scan_hoisted_range_filter_sound",
            "p2_remark_yield_preserves_quiescence_liveness",
            "p3_explicit_contract_always_drops_active_young_and_spares",
            "p3_auto_remark_preserves_active_young_and_avoids_thrash",
            "p3_bounded_heap_always_clamped_and_no_spare",
            "p4_os_base_os_time_main_line_conservation",
            "p4_cumulative_modularized_lines_wave44",
            "wave44_combined_invariant",
        ):
            self.assertRegex(lean_w44, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)
        cbmc_w44 = (ROOT / w44["cbmcWave44ZeroHardcodeDynamicPso"]["model"]).read_text()
        for sym in (
            "MODEL_MAX_WORKERS",
            "MODEL_PHASE",
            "MUTANT_SKIP_WHITE_MATURE_DURING_MAJOR",
            "MUTANT_DROP_REMSET_FINAL_FLUSH",
            "MUTANT_REMSET_SKIP_EVACUATING_MATURE",
            "MUTANT_MAJOR_SCAN_SKIP_STILL_WHEN_NONZERO",
            "MUTANT_REMARK_DEC_BEFORE_INBOX_PUSH",
            "MUTANT_KEEP_ACTIVE_YOUNG_ON_EXPLICIT_GC",
            "__CPROVER_ASYNC_1",
        ):
            self.assertIn(sym, cbmc_w44)
            if sym.startswith("MUTANT_"):
                self.assertIn(sym, blueprint)
        self.assertEqual(w44["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w44["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w44["lean4UnboundedNProof"]["theoremsProved"], 16)
        self.assertEqual(w44["lean4UnboundedNProof"]["cumulativeLean4Files"], 26)
        self.assertEqual(w44["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 613)
        self.assertEqual(w44["cbmcWave44ZeroHardcodeDynamicPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w44["cbmcWave44ZeroHardcodeDynamicPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w44["cbmcWave44ZeroHardcodeDynamicPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertEqual(w44["cbmcWave44PsoMutants"]["killed"], 6)
        self.assertEqual(w44["losslessOsBaseOsTimeMainModularization"]["osBaseObjDisasmDiffBytes"], 0)
        self.assertEqual(w44["losslessOsBaseOsTimeMainModularization"]["osTimeObjDisasmDiffBytes"], 0)
        self.assertEqual(w44["losslessOsBaseOsTimeMainModularization"]["mainObjDisasmDiffBytes"], 0)
        self.assertEqual(w44["losslessOsBaseOsTimeMainModularization"]["cumulativeModularizedRuntimeLines"], 99733)
        self.assertEqual(w44["arm64AndSanitizerAudits"]["majorScanObjectQInsnsBefore"], 633)
        self.assertEqual(w44["arm64AndSanitizerAudits"]["majorScanObjectQInsnsAfter"], 358)
        self.assertEqual(w44["arm64AndSanitizerAudits"]["memNanosleepRelocsAfter"], 0)
        self.assertEqual(w44["runtimeTsanQualification"]["passed"], 78)
        self.assertEqual(w44["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w44["runtimeAsanUbsanQualification"]["passed"], 78)
        self.assertEqual(w44["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w44["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w44["unifiedMulticoreMatrixAndStress"]["officialMulticorePassed"], 100)
        self.assertEqual(w44["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 100)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave45_multihost_conc_primitives_and_final_os_modularization(self):
        receipt = json.loads(RECEIPT_PATH.read_text())
        blueprint = BLUEPRINT_ORG_PATH.read_text()
        lib_mk_src = (ROOT / "vendor/gambit/lib/makefile.in").read_text()
        conc_hdr_src = read_conc_primitives_tree()
        lifecycle_src = (ROOT / "vendor/gambit/lib/lifecycle.h").read_text()
        std_scm_src = (ROOT / "vendor/gambit/lib/_std.scm").read_text()
        num_cdecl_src = (ROOT / "vendor/gambit/lib/_num/c-decls.scm").read_text()
        sys_tq_src = (ROOT / "vendor/gambit/lib/_system/types-quasiquote.scm").read_text()
        env_scm_src = (ROOT / "vendor/gambit/lib/gambit/env-vars/env-vars.scm").read_text()
        proc_scm_src = (ROOT / "vendor/gambit/lib/gambit/process/process.scm").read_text()
        thr_ops_src = read_scm_with_fragments("vendor/gambit/lib/_thread/smp-thread-ops.scm")
        os_shell_orch = (ROOT / "vendor/gambit/lib/os_shell.c").read_text()
        os_dyn_orch = (ROOT / "vendor/gambit/lib/os_dyn.c").read_text()
        os_thread_orch = (ROOT / "vendor/gambit/lib/os_thread.c").read_text()

        # P1: Certified multi-host procedure-host across _std, _num, _system, _nonstd, _thread
        for src in (std_scm_src, num_cdecl_src, sys_tq_src, env_scm_src, proc_scm_src, thr_ops_src):
            self.assertIn("procedure-host)", src)

        # P2: Shared production-C header lib/conc_primitives.h (or narrowed _conc/futex.h) wired into lifecycle.h & _thread
        self.assertIn("conc_primitives.h", lib_mk_src)
        self.assertTrue(
            '#include "conc_primitives.h"' in lifecycle_src
            or '#include "_conc/futex.h"' in lifecycle_src
        )
        self.assertIn("___conc_futex_mutex_lock", conc_hdr_src)
        self.assertIn("___conc_futex_cond_wait", conc_hdr_src)
        self.assertIn("___conc_yield_decide", conc_hdr_src)
        self.assertIn("___conc_yield_decide", thr_ops_src)

        # P4: Lossless modularization of os_shell.c, os_dyn.c, os_thread.c
        self.assertIn("OS_SHELL_SOURCES =", lib_mk_src)
        for frag in ("env-get.inc", "env-mutate.inc", "env-scheme.inc", "shell-command.inc", "module-lifecycle.inc"):
            self.assertIn(f'#include "_os_shell/{frag}"', os_shell_orch)
            self.assertTrue((ROOT / "vendor/gambit/lib/_os_shell" / frag).is_file())
        self.assertIn("OS_DYN_SOURCES =", lib_mk_src)
        for frag in ("module-loader.inc", "linker-api.inc", "c-closures.inc", "module-lifecycle.inc"):
            self.assertIn(f'#include "_os_dyn/{frag}"', os_dyn_orch)
            self.assertTrue((ROOT / "vendor/gambit/lib/_os_dyn" / frag).is_file())
        self.assertIn("OS_THREAD_SOURCES =", lib_mk_src)
        for frag in ("cpu-topology.inc", "thread-lifecycle.inc", "affinity-pstate.inc", "module-lifecycle.inc"):
            self.assertIn(f'#include "_os_thread/{frag}"', os_thread_orch)
            self.assertTrue((ROOT / "vendor/gambit/lib/_os_thread" / frag).is_file())

        w45 = receipt["verificationResults"]["wave45CoreMultiHostConcPrimitivesAndFinalOsModularization"]
        lean_w45 = (ROOT / w45["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w45, re.M))
        for thm in (
            "certified_unit_plans_procedures",
            "uncertified_raw_decl_stays_configured",
            "procedure_host_preserves_label_count",
            "core_four_modules_certified",
            "mutex_init_inv",
            "mutex_fast_lock_inv",
            "mutex_contended_lock_inv",
            "mutex_park_mark_contended",
            "mutex_unlock_preserves_inv",
            "mutex_mutual_exclusion",
            "cv_set_waiter_bit_props",
            "cv_bump_clears_bit_and_advances",
            "cv_zero_lost_wakeup",
            "yield_relax_bounded",
            "yield_relax_monotone",
            "yield_victim_valid_and_no_self_steal",
            "yield_hi_encoding_disjoint",
            "yield_streak_bounded_liveness",
        ):
            self.assertRegex(lean_w45, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w45 = (ROOT / w45["cbmcWave45DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_w45)
        for sym in (
            "MODEL_MAX_WORKERS",
            "MODEL_PHASE",
            "MUTANT_UNLOCK_NO_WAKE",
            "MUTANT_LOCK_NO_CONTEND",
            "MUTANT_CV_NO_WAITER_BIT",
            "MUTANT_CV_ODD_BUMP",
            "MUTANT_YIELD_SELF_BIT",
            "MUTANT_YIELD_SHIFT_UB",
        ):
            self.assertIn(sym, cbmc_w45)
            if sym.startswith("MUTANT_"):
                self.assertIn(sym, blueprint)

        self.assertEqual(w45["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w45["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w45["lean4UnboundedNProof"]["theoremsProved"], 18)
        self.assertEqual(w45["lean4UnboundedNProof"]["cumulativeLean4Files"], 27)
        self.assertEqual(w45["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 631)
        self.assertEqual(w45["cbmcWave45DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w45["cbmcWave45DirectIncludeProductionPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w45["cbmcWave45DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w45["cbmcWave45DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w45["cbmcWave45PsoMutants"]["killed"], 6)
        self.assertEqual(w45["losslessOsShellOsDynOsThreadModularization"]["osShellObjDisasmDiffBytes"], 0)
        self.assertEqual(w45["losslessOsShellOsDynOsThreadModularization"]["osDynObjDisasmDiffBytes"], 0)
        self.assertEqual(w45["losslessOsShellOsDynOsThreadModularization"]["osThreadObjDisasmDiffBytes"], 0)
        self.assertEqual(w45["losslessOsShellOsDynOsThreadModularization"]["cumulativeModularizedRuntimeLines"], 103001)
        self.assertEqual(w45["coreRuntimeMultiHostSplit"]["splitModulesProceduresTotal"], 2342)
        self.assertEqual(w45["coreRuntimeMultiHostSplit"]["lengthFrameBytesAfter"], 0)
        self.assertEqual(w45["coreRuntimeMultiHostSplit"]["moduloFrameBytesAfter"], 0)
        self.assertEqual(w45["runtimeTsanQualification"]["passed"], 80)
        self.assertEqual(w45["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w45["runtimeAsanUbsanQualification"]["passed"], 80)
        self.assertEqual(w45["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w45["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w45["unifiedMulticoreMatrixAndStress"]["officialMulticorePassed"], 100)
        self.assertEqual(w45["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 102)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave46_num_leaf_direct_dec_conc_and_actlog_modularization(self):
        receipt = json.loads(RECEIPT_PATH.read_text())
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org").read_text()

        conc_hdr_src = read_conc_primitives_tree()
        num_bitwise_dir = ROOT / "vendor/gambit/lib/_num/bitwise"
        num_bitwise_src = (ROOT / "vendor/gambit/lib/_num/bitwise.scm").read_text() + (
            "".join(p.read_text() for p in sorted(num_bitwise_dir.glob("*.scm")))
            if num_bitwise_dir.is_dir() else ""
        )
        num_str_src = read_scm_with_fragments("vendor/gambit/lib/_num/string-conversion.scm")
        num_cdecls_src = (ROOT / "vendor/gambit/lib/_num/c-decls.scm").read_text()
        actlog_orch = (ROOT / "vendor/gambit/lib/actlog.c").read_text()
        lib_mk_src = (ROOT / "vendor/gambit/lib/makefile.in").read_text()

        self.assertIn("* 50. Wave 46:", blueprint)
        self.assertIn("Root Cause 24 (Wave 46 — Completed)", progress)

        # P1 & P2: Shared conc_primitives.h O(1) digits10, direct-to-string, and SCQ helpers
        for sym in (
            "___conc_clz_u64",
            "___conc_i64_abs_u64",
            "___conc_u64_digits10",
            "___conc_format_u64_dec_u32",
            "___conc_format_u64_dec_u16",
            "___conc_format_u64_dec_u8",
            "___conc_lfq_phys_slot",
            "___conc_lfq_deq_decide",
        ):
            self.assertIn(sym, conc_hdr_src)

        self.assertTrue(
            '#include \\"conc_primitives.h\\"' in num_cdecls_src
            or '#include \\"_conc/std_num.h\\"' in num_cdecls_src
        )
        self.assertIn("___conc_u64_digits10", num_cdecls_src)
        self.assertIn("___num_format_fixnum_dec", num_cdecls_src)
        self.assertIn("___RESULT = ___ARG1;", num_cdecls_src)
        self.assertNotIn("char buf[24]", num_cdecls_src)
        self.assertIn("(define-prim (##number->string-public-slow n r)", num_str_src)
        self.assertIn("(if (##fixnum? res)", num_str_src)
        self.assertIn("(##fxarithmetic-shift-right x (##fx- y))", num_bitwise_src)
        self.assertIn("(##fxarithmetic-shift-left? x y)", num_bitwise_src)
        self.assertIn("(##fxbit-count x)", num_bitwise_src)
        self.assertIn("(##fxlength x)", num_bitwise_src)
        self.assertIn("(##fxfirst-set-bit x)", num_bitwise_src)

        # P4: Lossless modularization of final hand-written C runtime file actlog.c
        self.assertIn("ACTLOG_SOURCES =", lib_mk_src)
        self.assertTrue(
            "_num@obj@: _num.c mem.h conc_primitives.h" in lib_mk_src
            or "_num@obj@: _num.c mem.h _conc/prologue.h _conc/std_num.h" in lib_mk_src
        )
        for frag in ("lifecycle.inc", "recording.inc", "dump.inc"):
            self.assertIn(f'#include "_actlog/{frag}"', actlog_orch)
            self.assertTrue((ROOT / "vendor/gambit/lib/_actlog" / frag).is_file())

        # P3: Lean 4 unbounded-N proof + direct-include CBMC PSO verification
        w46 = receipt["verificationResults"]["wave46NumLeafDirectDecConcAndActlogModularization"]
        lean_w46 = (ROOT / w46["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w46, re.M))
        for thm in (
            "fixnum_abs_u64_exact",
            "fixnum_abs_u64_int64_min_safe",
            "u64_digits10_zero",
            "u64_digits10_exact_pow10",
            "u64_digits10_bounds",
            "direct_dec_len_conservation",
            "direct_dec_pair_step_exact",
            "direct_dec_string_words_bound",
            "arith_shift_right_fixnum_range",
            "arith_shift_right_saturate_exact",
            "bitwise_leaf_dispatch_exact",
            "number_to_string_public_outline_equiv",
            "lfq_phys_slot_range",
            "lfq_phys_slot_injective",
            "lfq_phys_slot_surjective",
            "lfq_phys_slot_stripe_separation",
            "lfq_deq_closed_latch_direct_faa",
            "lfq_deq_cache_update_monotone_bounded",
            "lfq_deq_shallow_vs_deep_partition",
            "actlog_modularization_complete_conservation",
        ):
            self.assertRegex(lean_w46, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w46 = (ROOT / w46["cbmcWave46DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_w46)
        for sym in ("N_THREADS", "PROP", "MUTANT_ID == 1", "MUTANT_ID == 2", "MUTANT_ID == 3", "MUTANT_ID == 4", "MUTANT_ID == 5", "MUTANT_ID == 6"):
            self.assertIn(sym, cbmc_w46)

        self.assertEqual(w46["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w46["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w46["lean4UnboundedNProof"]["theoremsProved"], 20)
        self.assertEqual(w46["lean4UnboundedNProof"]["cumulativeLean4Files"], 28)
        self.assertEqual(w46["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 651)
        self.assertEqual(w46["cbmcWave46DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w46["cbmcWave46DirectIncludeProductionPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w46["cbmcWave46DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w46["cbmcWave46DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w46["cbmcWave46DirectIncludeProductionPso"]["cumulativeCbmcModels"], 40)
        self.assertEqual(w46["cbmcWave46PsoMutants"]["killed"], 6)
        self.assertEqual(w46["numLeafAndDirectDecimalFormatting"]["arithmeticShiftGroupDemandEnterCount"], 0)
        self.assertEqual(w46["numLeafAndDirectDecimalFormatting"]["numberToStringGroupDemandEnterCount"], 0)
        self.assertEqual(w46["numLeafAndDirectDecimalFormatting"]["numberToStringFrameBytesAfter"], 0)
        self.assertEqual(w46["numLeafAndDirectDecimalFormatting"]["numberToStringSavedRegsAfter"], 0)
        self.assertEqual(w46["losslessActlogFinalCRuntimeModularization"]["actlogObjDisasmDiffBytes"], 0)
        self.assertEqual(w46["losslessActlogFinalCRuntimeModularization"]["actlogEnabledActivityLogDisasmDiffBytes"], 0)
        self.assertEqual(w46["losslessActlogFinalCRuntimeModularization"]["handWrittenCLibFilesModularized"], 14)
        self.assertEqual(w46["losslessActlogFinalCRuntimeModularization"]["handWrittenCLibFilesTotal"], 14)
        self.assertEqual(w46["losslessActlogFinalCRuntimeModularization"]["cumulativeModularizedRuntimeLines"], 103493)
        self.assertEqual(w46["runtimeAsanUbsanQualification"]["passed"], 82)
        self.assertEqual(w46["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w46["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w46["runtimeTsanQualification"]["passed"], 82)
        self.assertEqual(w46["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w46["unifiedMulticoreMatrixAndStress"]["officialMulticorePassed"], 100)
        self.assertEqual(w46["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 104)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave47_kernel_multihost_rest_key_conc_and_module_modularization(self) -> None:
        """Wave 47: 10/10 core multi-host _kernel (478 hosts + dedicated rest/key hosts),
        direct-include conc_primitives.h Section 5 (single-mod yield, key mask/hint, rest grant, BWoS),
        Lean 4 (20 thms / 671 cumulative), direct-include CBMC PSO (12/12 + 6/6 / 41 cumulative),
        and lossless 0-byte-diff final _module.scm modularization (10/10 core .scm + 14/14 C = 104,670 lines)."""
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org").read_text()

        tc1_dir = ROOT / "vendor/gambit/gsc/_t-c-1"
        tc1_src = (ROOT / "vendor/gambit/gsc/_t-c-1.scm").read_text() + (
            "".join(p.read_text() for p in sorted(tc1_dir.rglob("*.scm")))
            if tc1_dir.is_dir() else ""
        )
        conc_hdr_src = read_conc_primitives_tree()
        kernel_cdecls_src = (ROOT / "vendor/gambit/lib/_kernel/c-decls.scm").read_text()
        kernel_handlers_src = read_scm_with_fragments("vendor/gambit/lib/_kernel/handlers.scm")
        module_orch = (ROOT / "vendor/gambit/lib/_module.scm").read_text()
        lib_mk_src = (ROOT / "vendor/gambit/lib/makefile.in").read_text()

        self.assertIn("* 51. Wave 47:", blueprint)
        self.assertIn("Root Cause 25 (Wave 47 — Completed)", progress)

        # P1: gsc C_TAG_ procedure-host gate + _kernel procedure-host + dedicated rest/key hosts
        self.assertIn("(define (targ-c-tag-obj? x)", tc1_src)
        self.assertIn("(every? targ-c-tag-obj? c-objs)", tc1_src)
        self.assertTrue(
            '#include "conc_primitives.h"' in kernel_cdecls_src
            or '#include "_conc/kernel_rest.h"' in kernel_cdecls_src
        )
        self.assertIn("procedure-host)", kernel_cdecls_src)
        self.assertIn("___conc_key_all_mask", kernel_cdecls_src)
        self.assertIn("___conc_key_next_hint", kernel_cdecls_src)
        self.assertIn("___conc_ctz_u64", kernel_cdecls_src)
        for proc in (
            "(define-prim (##kernel-handler-get-rest)",
            "(define-prim (##kernel-handler-get-key)",
            "(define-prim (##kernel-handler-get-key-rest)",
        ):
            self.assertIn(proc, kernel_handlers_src)

        # P2: Shared conc_primitives.h Section 5 helpers + single-mod yield rotation
        for sym in (
            "___conc_key_all_mask",
            "___conc_key_next_hint",
            "___conc_rest_grant_words",
            "___conc_ws_steal_batch_count",
        ):
            self.assertIn(sym, conc_hdr_src)

        # P4: Lossless 0-byte-diff modularization of final core runtime module _module.scm
        self.assertIn("MODULE_SOURCES =", lib_mk_src)
        self.assertIn("_module.c: $(MODULE_SOURCES)", lib_mk_src)
        self.assertTrue(
            "c_intf.h conc_primitives.h" in lib_mk_src
            or "c_intf.h _conc/prologue.h _conc/kernel_rest.h" in lib_mk_src
        )
        for frag in (
            "modref-and-parse.scm",
            "search-and-build-path.scm",
            "compile-install-load.scm",
            "aliases-and-syntax.scm",
        ):
            self.assertIn(f'(##include "_module/{frag}")', module_orch)
            self.assertTrue((ROOT / "vendor/gambit/lib/_module" / frag).is_file())

        # P3: Lean 4 unbounded-N proof + direct-include CBMC PSO verification
        w47 = receipt["verificationResults"]["wave47KernelMultiHostRestKeyConcAndModuleModularization"]
        lean_w47 = (ROOT / w47["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w47, re.M))
        for thm in (
            "certified_kernel_with_ctag_plans_procedures",
            "uncertified_decl_stays_configured",
            "non_tag_cobj_stays_configured",
            "nonzero_cinit_stays_configured",
            "inlined_cproc_stays_configured",
            "all_ten_core_runtime_modules_multihost",
            "split_rest_key_handlers_preserves_role_bijection",
            "yield_single_mod_rotation_exact",
            "yield_single_mod_rotation_bounds",
            "key_all_mask_zero",
            "key_all_mask_64_no_ub",
            "key_all_mask_exact_range",
            "key_next_hint_bounds",
            "key_next_hint_cyclic",
            "rest_grant_words_monotone_and_exact",
            "ws_steal_batch_zero_when_empty",
            "ws_steal_batch_bounds_and_liveness",
            "ws_steal_batch_leaves_owner_work",
            "module_scm_modularization_complete_conservation",
            "all_core_runtime_modules_multihost_and_modularized",
        ):
            self.assertRegex(lean_w47, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w47 = (ROOT / w47["cbmcWave47DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_w47)
        for sym in (
            "N_THREADS",
            "PROP",
            "MUTANT_ID == 1",
            "MUTANT_ID == 2",
            "MUTANT_ID == 3",
            "MUTANT_ID == 4",
            "MUTANT_ID == 5",
            "MUTANT_ID == 6",
        ):
            self.assertIn(sym, cbmc_w47)

        self.assertEqual(w47["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w47["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w47["lean4UnboundedNProof"]["theoremsProved"], 20)
        self.assertEqual(w47["lean4UnboundedNProof"]["cumulativeLean4Files"], 29)
        self.assertEqual(w47["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 671)
        self.assertEqual(w47["cbmcWave47DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w47["cbmcWave47DirectIncludeProductionPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w47["cbmcWave47DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w47["cbmcWave47DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w47["cbmcWave47DirectIncludeProductionPso"]["cumulativeCbmcModels"], 41)
        self.assertEqual(w47["cbmcWave47PsoMutants"]["killed"], 6)
        self.assertEqual(w47["kernelMultiHostAndDedicatedHandlers"]["coreRuntimeModulesMultiHost"], 10)
        self.assertEqual(w47["kernelMultiHostAndDedicatedHandlers"]["coreRuntimeModulesTotal"], 10)
        self.assertEqual(w47["kernelMultiHostAndDedicatedHandlers"]["kernelPhysicalHostsCount"], 478)
        self.assertEqual(w47["kernelMultiHostAndDedicatedHandlers"]["kernelRoleLabelsBijectionCount"], 15)
        self.assertEqual(w47["kernelMultiHostAndDedicatedHandlers"]["threadYieldUdivBefore"], 2)
        self.assertEqual(w47["kernelMultiHostAndDedicatedHandlers"]["threadYieldUdivAfter"], 1)
        self.assertEqual(w47["losslessModuleScmFinalCoreModularization"]["moduleObjDisasmDiffBytes"], 0)
        self.assertEqual(w47["losslessModuleScmFinalCoreModularization"]["coreSchemeModulesModularized"], 10)
        self.assertEqual(w47["losslessModuleScmFinalCoreModularization"]["coreSchemeModulesTotal"], 10)
        self.assertEqual(w47["losslessModuleScmFinalCoreModularization"]["handWrittenCLibFilesModularized"], 14)
        self.assertEqual(w47["losslessModuleScmFinalCoreModularization"]["cumulativeModularizedRuntimeLines"], 104670)
        self.assertEqual(w47["runtimeAsanUbsanQualification"]["passed"], 84)
        self.assertEqual(w47["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w47["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w47["runtimeTsanQualification"]["passed"], 84)
        self.assertEqual(w47["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w47["unifiedMulticoreMatrixAndStress"]["officialMulticorePassed"], 100)
        self.assertEqual(w47["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 504)
        self.assertEqual(w47["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 106)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave48_zero_call_rest_key_fast_path_work_park_and_tc1_modularization(self) -> None:
        """Wave 48: zero-call fast/slow split for all 3 rest/key kernel hosts (-45% to -83.5% insns),
        pure zero-call ___rest_fast_grant_fits_pure, direct-include conc_primitives.h Section 5 pack/unpack
        + Section 6 single-word Dekker work-park controller, Lean 4 (20 thms / 691 cumulative),
        direct-include CBMC PSO (12/12 + 6/6 / 42 cumulative), and lossless 0-byte-diff first compiler
        module gsc/_t-c-1.scm modularization (3,203 lines -> 107,873 cumulative modularized lines)."""
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org").read_text()

        life_h_src = (ROOT / "vendor/gambit/lib/lifecycle.h").read_text()
        conc_hdr_src = read_conc_primitives_tree()
        kernel_cdecls_src = (ROOT / "vendor/gambit/lib/_kernel/c-decls.scm").read_text()
        kernel_handlers_src = read_scm_with_fragments("vendor/gambit/lib/_kernel/handlers.scm")
        tc1_orch = (ROOT / "vendor/gambit/gsc/_t-c-1.scm").read_text()
        gsc_mk_src = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()

        self.assertIn("* 52. Wave 48:", blueprint)
        self.assertIn("Root Cause 26 (Wave 48 — Completed)", progress)
        self.assertIn("Root Cause 27 (Wave 49", progress)

        # P1: pure zero-call grant + small key parser + 3 fast/slow rest/key hosts
        self.assertIn("___rest_fast_grant_fits_pure_inline", life_h_src)
        self.assertIn("#define ___rest_fast_grant_fits_pure(", life_h_src)
        self.assertIn("___parse_key_args_small", kernel_cdecls_src)
        for proc in (
            "(define-prim (##kernel-handler-get-rest-slow)",
            "(define-prim (##kernel-handler-get-key-slow)",
            "(define-prim (##kernel-handler-get-key-rest-slow)",
            "(define-prim (##kernel-handler-get-rest)",
            "(define-prim (##kernel-handler-get-key)",
            "(define-prim (##kernel-handler-get-key-rest)",
        ):
            self.assertIn(proc, kernel_handlers_src)
        self.assertIn("___rest_fast_grant_fits_pure", kernel_handlers_src)
        self.assertIn("___conc_rest_key_pack", kernel_handlers_src)
        self.assertIn("___conc_rest_key_unpack_req", kernel_handlers_src)
        self.assertIn("___conc_rest_key_unpack_dsssl", kernel_handlers_src)

        # P2: Shared conc_primitives.h Section 5 pack/unpack + Section 6 Dekker work-park controller
        for sym in (
            "___conc_rest_key_pack",
            "___conc_rest_key_unpack_req",
            "___conc_rest_key_unpack_dsssl",
            "___conc_work_notify_one",
            "___conc_work_notify_all",
            "___conc_work_park_prepare",
            "___conc_work_park_cancel",
            "___conc_work_park_commit",
        ):
            self.assertIn(sym, conc_hdr_src)

        # P4: Lossless 0-byte-diff first core compiler module gsc/_t-c-1.scm modularization
        self.assertIn("T_C_1_SOURCES =", gsc_mk_src)
        self.assertIn("_t-c-1.c: $(T_C_1_SOURCES)", gsc_mk_src)
        for frag in (
            "target-params.scm",
            "heap-objects.scm",
            "host-planner.scm",
            "dump-emit.scm",
            "c-code-writer.scm",
        ):
            self.assertIn(f'(##include "_t-c-1/{frag}")', tc1_orch)
            self.assertTrue((ROOT / "vendor/gambit/gsc/_t-c-1" / frag).is_file())

        # P3: Lean 4 unbounded-N proof + direct-include CBMC PSO verification
        w48 = receipt["verificationResults"]["wave48ZeroCallRestKeyFastPathWorkParkAndTc1Modularization"]
        lean_w48 = (ROOT / w48["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w48, re.M))
        for thm in (
            "split_rest_fast_slow_exact_equiv",
            "pure_grant_never_admits_open_hooks",
            "pure_grant_never_admits_observation_probe",
            "pure_grant_sound_heap_and_stack_bounds",
            "key_rest_small_stack_slots_within_pure_cap",
            "rest_key_pack_unpack_req_exact",
            "rest_key_pack_unpack_dsssl_exact",
            "rest_key_pack_injective",
            "rest_key_pack_12bit_range_no_overflow",
            "park_word_fields_exact",
            "notify_advances_epoch_preserves_parked",
            "notify_zero_syscall_when_no_parkers",
            "park_prepare_increments_parked_preserves_epoch",
            "park_cancel_restores_exact_word",
            "park_commit_decrements_parked_preserving_new_epoch",
            "dekker_work_park_zero_lost_wakeup",
            "parker_accounting_balanced",
            "gsc_tc1_modularization_line_conservation",
            "zero_call_fast_hosts_preserve_fifteen_kernel_roles",
            "wave48_combined_safety_and_conservation",
        ):
            self.assertRegex(lean_w48, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w48 = (ROOT / w48["cbmcWave48DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_w48)
        for sym in (
            "N_THREADS",
            "PROP",
            "MUTANT_ID == 1",
            "MUTANT_ID == 2",
            "MUTANT_ID == 3",
            "MUTANT_ID == 4",
            "MUTANT_ID == 5",
            "MUTANT_ID == 6",
        ):
            self.assertIn(sym, cbmc_w48)

        self.assertEqual(w48["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w48["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w48["lean4UnboundedNProof"]["theoremsProved"], 20)
        self.assertEqual(w48["lean4UnboundedNProof"]["cumulativeLean4Files"], 30)
        self.assertEqual(w48["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 691)
        self.assertEqual(w48["cbmcWave48DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w48["cbmcWave48DirectIncludeProductionPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w48["cbmcWave48DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w48["cbmcWave48DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w48["cbmcWave48DirectIncludeProductionPso"]["cumulativeCbmcModels"], 42)
        self.assertEqual(w48["cbmcWave48PsoMutants"]["killed"], 6)
        self.assertEqual(w48["zeroCallRestKeyFastHostsAndWorkPark"]["kernelPhysicalHostsCount"], 481)
        self.assertEqual(w48["zeroCallRestKeyFastHostsAndWorkPark"]["kernelRoleLabelsBijectionCount"], 15)
        self.assertEqual(w48["zeroCallRestKeyFastHostsAndWorkPark"]["handlerGetRestInsnsAfter"], 228)
        self.assertEqual(w48["zeroCallRestKeyFastHostsAndWorkPark"]["handlerGetKeyInsnsAfter"], 264)
        self.assertEqual(w48["zeroCallRestKeyFastHostsAndWorkPark"]["handlerGetKeyRestInsnsAfter"], 358)
        self.assertEqual(w48["zeroCallRestKeyFastHostsAndWorkPark"]["handlerGetRestFrameBytesAfter"], 160)
        self.assertEqual(w48["zeroCallRestKeyFastHostsAndWorkPark"]["handlerGetKeyFrameBytesAfter"], 160)
        self.assertEqual(w48["zeroCallRestKeyFastHostsAndWorkPark"]["handlerGetKeyRestFrameBytesAfter"], 192)
        self.assertEqual(w48["losslessGscTc1CompilerModularization"]["tc1ObjDisasmDiffBytes"], 0)
        self.assertEqual(w48["losslessGscTc1CompilerModularization"]["tc1ObjDisasmLinesVerified"], 101780)
        self.assertEqual(w48["losslessGscTc1CompilerModularization"]["cumulativeModularizedLines"], 107873)
        self.assertEqual(w48["runtimeAsanUbsanQualification"]["passed"], 86)
        self.assertEqual(w48["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w48["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w48["runtimeTsanQualification"]["passed"], 86)
        self.assertEqual(w48["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w48["unifiedMulticoreMatrixAndStress"]["officialMulticorePassed"], 100)
        self.assertEqual(w48["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 508)
        self.assertEqual(w48["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 108)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave49_gc_zero_spill_ldsetl_rcpc_steal_work_park_and_tc2_modularization(self) -> None:
        """Wave 49: GC hot-loop zero-spill cold-temp isolation + inline ldsetl boundary publication
        + tri-state major mature filter, capped-4 yield relax + RCpc ldapr Chase-Lev steal +
        multi-thief storm filter + production-wired GC-safe Dekker work-parker in (gambit concurrent),
        Lean 4 (20 thms / 711 cumulative), direct-include CBMC PSO (12/12 + 6/6 / 43 cumulative),
        and lossless 0-byte-diff second compiler module gsc/_t-c-2.scm modularization
        (4,955 lines -> 112,828 cumulative modularized lines)."""
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org").read_text()

        copy_res_src = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        obj_scan_src = (ROOT / "vendor/gambit/lib/_mem/object-scanning.inc").read_text()
        conc_hdr_src = read_conc_primitives_tree()
        conc_scm_src = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        conc_sld_src = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.sld").read_text()
        conc_inc_src = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent#.scm").read_text()
        tc2_orch = (ROOT / "vendor/gambit/gsc/_t-c-2.scm").read_text()
        gsc_mk_src = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()

        self.assertIn("* 53. Wave 49:", blueprint)
        self.assertIn("Root Cause 27 (Wave 49 — Completed)", progress)
        self.assertIn("Root Cause 28 (Wave 50", progress)

        # P1: GC inline ldsetl boundary publication + cold-temp isolation + tri-state major filter
        self.assertIn("___WORD_FETCH_OR_RELEASE_OR_PLAIN", copy_res_src)
        self.assertIn("gc_copy_fatal_cold", copy_res_src)
        self.assertNotIn("publish_boundary_scan_ready_cold", copy_res_src)
        self.assertIn("static inline ___gc_arena_fast_state load_arena_fast_state", copy_res_src)
        self.assertIn("static __attribute__((noinline)) int scan_major_mature_is_black_cold", obj_scan_src)
        self.assertNotIn("int *white_mature_out", obj_scan_src)

        # P2: Capped-4 yield relax + RCpc ldapr Chase-Lev steal + storm filter + Dekker work-parker API
        self.assertIn("if (streak < 8u) return 1u;", conc_hdr_src)
        self.assertIn("if (streak < 24u) return 2u;", conc_hdr_src)
        self.assertIn("return 4u;", conc_hdr_src)
        self.assertTrue(
            "(prev_t - t_raw) == ___FIX(1)" in conc_scm_src
            or "___conc_ws_steal_retry_eligible(prev_t, t_raw, b_raw, ___FIX(1))" in conc_scm_src
            or "___conc_ws_steal_retry_depth_ok(" in conc_scm_src
            or "___conc_ws_steal_retry_depth_tiered(" in conc_scm_src
            or "___conc_ws_steal_raw_retry_single(" in conc_scm_src
        )
        for api in (
            "make-work-parker",
            "work-parker?",
            "work-parker-epoch",
            "work-parker-notify-one!",
            "work-parker-notify-all!",
            "work-parker-park!",
        ):
            self.assertIn(api, conc_scm_src)
            self.assertIn(api, conc_sld_src)
            self.assertIn(api, conc_inc_src)
        self.assertIn("conc_wp_park_step", conc_scm_src)
        self.assertIn("%wp-park-step-raw!", conc_scm_src)

        # P4: Lossless 0-byte-diff second core compiler module gsc/_t-c-2.scm modularization
        self.assertIn("T_C_2_SOURCES =", gsc_mk_src)
        self.assertIn("_t-c-2.c: $(T_C_2_SOURCES)", gsc_mk_src)
        for frag in (
            "proc-scan.scm",
            "code-emit-state.scm",
            "gvm-lower.scm",
            "operands-and-fp-cache.scm",
            "prim-generators.scm",
            "inlinable-tables.scm",
        ):
            self.assertIn(f'(##include "_t-c-2/{frag}")', tc2_orch)
            self.assertTrue((ROOT / "vendor/gambit/gsc/_t-c-2" / frag).is_file())

        # P3: Lean 4 unbounded-N proof + direct-include CBMC PSO verification
        w49 = receipt["verificationResults"]["wave49GcZeroSpillLdsetlRcpcStealWorkParkAndTc2Modularization"]
        lean_w49 = (ROOT / w49["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w49, re.M))
        for thm in (
            "inline_ldsetl_exact_equiv_cold_helper",
            "inline_ldsetl_rejects_duplicate_init",
            "inline_ldsetl_sets_ready_and_preserves_disjoint_slots",
            "inline_ldsetl_preserves_ready_monotone",
            "tristate_major_mature_exact_equiv",
            "tristate_minor_gc_never_invoked_zero_stack_store",
            "tristate_white_mature_bypasses_hdr_filter",
            "cold_temp_isolation_exact_refinement",
            "yield_relax_cap4_bounds",
            "yield_relax_cap4_monotone",
            "yield_relax_cap4_wave45_backcompat",
            "yield_relax_cap4_exact_sums_and_reduction",
            "rcpc_chase_lev_last_item_mutual_exclusion",
            "rcpc_chase_lev_multi_item_disjoint",
            "ws_storm_filter_blocks_multi_thief_pileup",
            "ws_storm_filter_admits_single_peer_rich_deque",
            "pinned_work_parker_address_invariant_across_gc",
            "work_parker_epoch_wrap_preserves_parked",
            "gsc_tc2_modularization_line_conservation",
            "wave49_combined_safety_and_conservation",
        ):
            self.assertRegex(lean_w49, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w49 = (ROOT / w49["cbmcWave49DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_w49)
        for sym in (
            "N_THREADS",
            "PROP",
            "MUTANT_ID == 1",
            "MUTANT_ID == 2",
            "MUTANT_ID == 3",
            "MUTANT_ID == 4",
            "MUTANT_ID == 5",
            "MUTANT_ID == 6",
        ):
            self.assertIn(sym, cbmc_w49)

        self.assertEqual(w49["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w49["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w49["lean4UnboundedNProof"]["theoremsProved"], 20)
        self.assertEqual(w49["lean4UnboundedNProof"]["cumulativeLean4Files"], 31)
        self.assertEqual(w49["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 711)
        self.assertEqual(w49["cbmcWave49DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w49["cbmcWave49DirectIncludeProductionPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w49["cbmcWave49DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w49["cbmcWave49DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w49["cbmcWave49DirectIncludeProductionPso"]["cumulativeCbmcModels"], 43)
        self.assertEqual(w49["cbmcWave49PsoMutants"]["killed"], 6)
        self.assertEqual(w49["gcZeroSpillLdsetlAndRcpcWorkPark"]["memPublishColdRelocs"], 0)
        self.assertEqual(w49["gcZeroSpillLdsetlAndRcpcWorkPark"]["markArraySlowInsnsAfter"], 905)
        self.assertEqual(w49["gcZeroSpillLdsetlAndRcpcWorkPark"]["markCellsSlowInsnsAfter"], 872)
        self.assertEqual(w49["gcZeroSpillLdsetlAndRcpcWorkPark"]["scanCompleteChunkStrWzrSpAfter"], 0)
        self.assertEqual(w49["gcZeroSpillLdsetlAndRcpcWorkPark"]["concDmbIshCount"], 0)
        self.assertEqual(w49["gcZeroSpillLdsetlAndRcpcWorkPark"]["wsStealLdarCount"], 0)
        self.assertEqual(w49["gcZeroSpillLdsetlAndRcpcWorkPark"]["wsStealLdaprCount"], 2)
        self.assertEqual(w49["gcZeroSpillLdsetlAndRcpcWorkPark"]["wsStealCasalCount"], 1)
        self.assertEqual(w49["losslessGscTc2CompilerModularization"]["tc2ObjDisasmDiffBytes"], 0)
        self.assertEqual(w49["losslessGscTc2CompilerModularization"]["tc2ObjDisasmLinesVerified"], 197417)
        self.assertEqual(w49["losslessGscTc2CompilerModularization"]["cumulativeModularizedLines"], 112828)
        self.assertEqual(w49["runtimeAsanUbsanQualification"]["passed"], 88)
        self.assertEqual(w49["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w49["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w49["runtimeTsanQualification"]["passed"], 88)
        self.assertEqual(w49["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w49["unifiedMulticoreMatrixAndStress"]["officialMulticorePassed"], 100)
        self.assertEqual(w49["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 522)
        self.assertEqual(w49["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 110)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave50_zero_call_alloc_yield_census_and_prims_modularization(self) -> None:
        """Wave 50: Zero-call pure-leaf fast/slow outlining for all 13 core kernel allocators
        + 64B/iter NEON fill + pure-leaf ##current-vm-processor-count, zero-call pure-leaf
        ##thread-yield! + register-cached outlined-slow census_array + conc_primitives.h Section 7,
        TSan-caught blocking-FFI c-lambda GC-stack fix in concurrent.scm, Lean 4 (20 thms / 731
        cumulative), direct-include CBMC PSO (12/12 + 6/6 / 44 cumulative), and lossless 0-byte-diff
        #1 remaining Gambit monolith gsc/_prims.scm (6,986 lines -> 119,814 cumulative)."""
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org").read_text()

        kernel_cdecls = (ROOT / "vendor/gambit/lib/_kernel/c-decls.scm").read_text()
        kernel_alloc = (ROOT / "vendor/gambit/lib/_kernel/alloc-c.scm").read_text() + "".join(
            p.read_text() for p in sorted((ROOT / "vendor/gambit/lib/_kernel/alloc-c").glob("*.scm"))
        )
        kernel_gcvm = (ROOT / "vendor/gambit/lib/_kernel/gc-and-vm.scm").read_text()
        thread_ops = read_scm_with_fragments("vendor/gambit/lib/_thread/smp-thread-ops.scm")
        copy_plan = (ROOT / "vendor/gambit/lib/_mem/copy-planning.inc").read_text()
        conc_hdr = read_conc_primitives_tree()
        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        prims_orch = (ROOT / "vendor/gambit/gsc/_prims.scm").read_text()
        gsc_mk = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()

        self.assertIn("* 54. Wave 50:", blueprint)
        self.assertIn("Root Cause 28 (Wave 50 — Completed)", progress)
        self.assertIn("Root Cause 29 (Wave 51", progress)

        # P1: Zero-call pure-leaf core kernel allocators + NEON fill + pure-leaf ##current-vm-processor-count
        for sym in (
            "___init_u64_fill",
            "___init_u32_fill",
            "___init_u16_fill",
            "___init_u8_fill",
            "___init_word_fill",
            "___init_char_fill",
            "___ALLOC_SCMOBJ_FAST_ONLY",
        ):
            self.assertIn(sym, kernel_cdecls)
        for slow_proc in (
            "##make-vector-slow",
            "##make-string-slow",
            "##make-u8vector-slow",
            "##make-f64vector-slow",
            "##make-values-slow",
        ):
            self.assertIn(slow_proc, kernel_alloc)
        self.assertIn("(define-prim (##current-vm-processor-count)", kernel_gcvm)

        # P2: conc_primitives.h Section 7 + pure-leaf ##thread-yield! + outlined census_array + c-lambda fix
        for sym in (
            "___conc_alloc_fast_words",
            "___conc_census_single_word_mask",
            "___conc_census_single_word_pat",
            "___conc_census_checked_add_u64",
        ):
            self.assertIn(sym, conc_hdr)
        self.assertIn("##thread-yield-os-hint!", thread_ops)
        self.assertIn("census_claim_section_miss_cold", copy_plan)
        self.assertIn("census_claim_multiword_cold", copy_plan)
        self.assertIn("(c-lambda (scheme-object int int) int", conc_scm)

        # P4: Lossless 0-byte-diff #1 remaining Gambit monolith gsc/_prims.scm modularization
        self.assertIn("PRIMS_SOURCES =", gsc_mk)
        self.assertIn("_prims.c: $(PRIMS_SOURCES)", gsc_mk)
        for frag in (
            "prim-table.scm",
            "specializers.scm",
            "expanders-core-and-lists.scm",
            "expanders-numeric.scm",
            "expanders-chars-and-vectors.scm",
            "expanders-struct-io-misc.scm",
            "simplifiers.scm",
        ):
            self.assertIn(f'(##include "_prims/{frag}")', prims_orch)
            self.assertTrue((ROOT / "vendor/gambit/gsc/_prims" / frag).is_file())

        # P3: Lean 4 unbounded-N proof + direct-include CBMC PSO verification
        w50 = receipt["verificationResults"]["wave50ZeroCallAllocYieldCensusAndPrimsModularization"]
        lean_w50 = (ROOT / w50["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w50, re.M))
        for thm in (
            "alloc_fast_rejects_negative",
            "alloc_fast_rejects_dev_restore_probe",
            "alloc_fast_rejects_heap_limit_hit",
            "alloc_fast_admitted_words_in_movable_bounds",
            "alloc_fast_f64_256_admitted_exact",
            "alloc_fast_still_512_routed_to_slow",
            "alloc_fast_zero_elem_admitted",
            "neon_fill_covers_exact_elements",
            "yield_dispatch_tags_pairwise_disjoint",
            "yield_direct_np_equiv_prim",
            "yield_os_hint_cadence_rare",
            "census_duplicate_head_idempotent",
            "census_interior_collision_sets_failed",
            "census_valid_claim_preserves_disjoint_slots",
            "census_register_batch_flush_exact",
            "census_counter_step_monotone",
            "checked_add_sound_and_bounded",
            "census_cached_section_never_non_evac_mature",
            "gsc_prims_modularization_line_conservation",
            "wave50_combined_safety_and_conservation",
        ):
            self.assertRegex(lean_w50, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w50 = (ROOT / w50["cbmcWave50DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_w50)
        for sym in (
            "N_THREADS",
            "PROP",
            "MUTANT_ID == 1",
            "MUTANT_ID == 2",
            "MUTANT_ID == 3",
            "MUTANT_ID == 4",
            "MUTANT_ID == 5",
            "MUTANT_ID == 6",
        ):
            self.assertIn(sym, cbmc_w50)

        self.assertEqual(w50["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w50["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w50["lean4UnboundedNProof"]["theoremsProved"], 20)
        self.assertEqual(w50["lean4UnboundedNProof"]["cumulativeLean4Files"], 32)
        self.assertEqual(w50["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 731)
        self.assertEqual(w50["cbmcWave50DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w50["cbmcWave50DirectIncludeProductionPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w50["cbmcWave50DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w50["cbmcWave50DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w50["cbmcWave50DirectIncludeProductionPso"]["cumulativeCbmcModels"], 44)
        self.assertEqual(w50["cbmcWave50PsoMutants"]["killed"], 6)
        self.assertEqual(w50["zeroCallAllocYieldCensusAndBlockingFfiFix"]["kernelPhysicalHostsCount"], 494)
        self.assertEqual(w50["zeroCallAllocYieldCensusAndBlockingFfiFix"]["makeF64VectorInsnsAfter"], 123)
        self.assertEqual(w50["zeroCallAllocYieldCensusAndBlockingFfiFix"]["makeF64VectorBlCallsAfter"], 0)
        self.assertEqual(w50["zeroCallAllocYieldCensusAndBlockingFfiFix"]["makeF64VectorFrameBytesAfter"], 16)
        self.assertEqual(w50["zeroCallAllocYieldCensusAndBlockingFfiFix"]["currentVmProcCountInsnsAfter"], 39)
        self.assertEqual(w50["zeroCallAllocYieldCensusAndBlockingFfiFix"]["threadYieldInsnsAfter"], 220)
        self.assertEqual(w50["zeroCallAllocYieldCensusAndBlockingFfiFix"]["threadYieldBlCallsAfter"], 0)
        self.assertEqual(w50["zeroCallAllocYieldCensusAndBlockingFfiFix"]["censusArrayInsnsAfter"], 436)
        self.assertEqual(w50["zeroCallAllocYieldCensusAndBlockingFfiFix"]["blockingFfiCLambdaFixStressPasses"], 90)
        self.assertEqual(w50["losslessGscPrimsCompilerModularization"]["primsObjDisasmDiffBytes"], 0)
        self.assertEqual(w50["losslessGscPrimsCompilerModularization"]["primsObjDisasmLinesVerified"], 167534)
        self.assertEqual(w50["losslessGscPrimsCompilerModularization"]["cumulativeModularizedLines"], 119814)
        self.assertEqual(w50["runtimeAsanUbsanQualification"]["passed"], 90)
        self.assertEqual(w50["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w50["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w50["runtimeTsanQualification"]["passed"], 90)
        self.assertEqual(w50["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w50["unifiedMulticoreMatrixAndStress"]["officialMulticorePassed"], 100)
        self.assertEqual(w50["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 536)
        self.assertEqual(w50["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 112)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave51_zero_call_conc_rbtree_bitwise_and_front_modularization(self) -> None:
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org").read_text()

        conc_hdr = read_conc_primitives_tree()
        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        rbtree_scm = read_scm_with_fragments("vendor/gambit/lib/_thread/hdr-smp-queues.scm")
        bitwise_dir = ROOT / "vendor/gambit/lib/_num/bitwise"
        bitwise_scm = (ROOT / "vendor/gambit/lib/_num/bitwise.scm").read_text() + (
            "".join(p.read_text() for p in sorted(bitwise_dir.glob("*.scm")))
            if bitwise_dir.is_dir() else ""
        )
        front_orch = (ROOT / "vendor/gambit/gsc/_front.scm").read_text()
        gsc_mk = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()

        self.assertIn("* 55. Wave 51:", blueprint)
        self.assertIn("Root Cause 29 (Wave 51 — Completed)", progress)
        self.assertIn("Root Cause 30 (Wave 52", progress)

        # P1: conc_primitives.h Section 8 + zero-call pure-leaf (gambit concurrent) + zero ___ps->temp*
        for sym in (
            "___conc_wb_slow_needed",
            "___conc_satb_shade_needed",
            "___conc_ws_steal_retry_eligible",
            "___conc_rbtree_fast_kind",
            "___conc_fx_ash_right",
        ):
            self.assertIn(sym, conc_hdr)
        self.assertTrue(
            '#include \\"../../conc_primitives.h\\"' in conc_scm
            or '#include \\"../../_conc/concurrent_ds.h\\"' in conc_scm
        )
        for helper in (
            "(define (%conc-satb-shade-ok!",
            "(define (%conc-satb-shade-or!",
            "(define (%lfq-enq-wb-slow!",
            "(define (%ws-push-slow!",
            "(define (%ws-steal-retry-raw!",
            "(define (%ws-steal-retry-ok!",
            "(define (%ws-steal-retry-or!",
        ):
            self.assertIn(helper, conc_scm)
        self.assertNotIn("___ps->temp", conc_scm)

        # P2: Split empty/singleton RBTree fast hosts + zero-call arithmetic-shift/bitwise-not
        self.assertIn("-general", rbtree_scm)
        self.assertIn("##arithmetic-shift-public-slow", bitwise_scm)
        self.assertIn("##bitwise-not-public-slow", bitwise_scm)

        # P4: Lossless 0-byte-diff gsc/_front.scm modularization (4,386 lines exact)
        self.assertIn("FRONT_SOURCES =", gsc_mk)
        self.assertIn("_front.c: $(FRONT_SOURCES)", gsc_mk)
        frag_lines = 0
        for frag in (
            "options-and-driver.scm",
            "program-and-emit.scm",
            "context-and-liveness.scm",
            "gen-expr-and-cond.scm",
            "join-and-branch.scm",
            "gen-call-let-fut.scm",
        ):
            self.assertIn(f'(##include "_front/{frag}")', front_orch)
            fp = ROOT / "vendor/gambit/gsc/_front" / frag
            self.assertTrue(fp.is_file())
            frag_lines += len(fp.read_text().splitlines())
        orch_non_inc = len(
            [ln for ln in front_orch.splitlines() if '(##include "_front/' not in ln]
        )
        self.assertEqual(orch_non_inc + frag_lines, 4386)

        # P3: Lean 4 unbounded-N proof + direct-include CBMC PSO verification
        w51 = receipt["verificationResults"]["wave51ZeroCallConcRbtreeBitwiseAndFrontModularization"]
        lean_w51 = (ROOT / w51["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w51, re.M))
        for thm in (
            "lfq_phys_slot_in_bounds",
            "lfq_phys_slot_injective",
            "lfq_phys_slot_consecutive_distinct_stripe",
            "lfq_enq_deferred_wb_exact_equiv",
            "lfq_enq_nursery_never_triggers_slow_wb",
            "lfq_deq_and_pop_deferred_satb_exact_equiv",
            "ws_push_fixnum_no_satb_always_fast",
            "ws_push_satb_old_alloc_forces_slow",
            "ws_steal_outlined_retry_rejects_storm_and_thin",
            "ws_steal_outlined_retry_admits_single_peer_deep",
            "rbtree_empty_insert_black_root_and_extrema",
            "rbtree_singleton_remove_resets_empty",
            "rbtree_fast_kind_classifies_empty_and_singleton",
            "rbtree_nonempty_non_singleton_routes_general",
            "ash_fixnum_zero_identity",
            "ash_fixnum_right_underflow_nonneg",
            "ash_fixnum_right_underflow_neg",
            "bitwise_not_involutive",
            "gsc_front_modularization_line_conservation",
            "wave51_combined_safety_and_conservation",
        ):
            self.assertRegex(lean_w51, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w51 = (ROOT / w51["cbmcWave51DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_w51)
        for sym in (
            "N_THREADS",
            "PROP",
            "MUTANT_ID == 1",
            "MUTANT_ID == 2",
            "MUTANT_ID == 3",
            "MUTANT_ID != 4",
            "MUTANT_ID == 5",
            "MUTANT_ID == 6",
        ):
            self.assertIn(sym, cbmc_w51)

        self.assertEqual(w51["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w51["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w51["lean4UnboundedNProof"]["theoremsProved"], 20)
        self.assertEqual(w51["lean4UnboundedNProof"]["cumulativeLean4Files"], 33)
        self.assertEqual(w51["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 751)
        self.assertEqual(w51["cbmcWave51DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w51["cbmcWave51DirectIncludeProductionPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w51["cbmcWave51DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w51["cbmcWave51DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w51["cbmcWave51DirectIncludeProductionPso"]["cumulativeCbmcModels"], 45)
        self.assertEqual(w51["cbmcWave51PsoMutants"]["killed"], 6)
        self.assertEqual(w51["zeroCallConcRbtreeAndBitwise"]["hotConcurrentOpsZeroCallCount"], 8)
        self.assertEqual(w51["zeroCallConcRbtreeAndBitwise"]["lfqEnqFrameBytesAfter"], 16)
        self.assertEqual(w51["zeroCallConcRbtreeAndBitwise"]["lfqDeqFrameBytesAfter"], 16)
        self.assertEqual(w51["zeroCallConcRbtreeAndBitwise"]["lfqDeqOrFrameBytesAfter"], 16)
        self.assertEqual(w51["zeroCallConcRbtreeAndBitwise"]["wsPushFrameBytesAfter"], 32)
        self.assertEqual(w51["zeroCallConcRbtreeAndBitwise"]["wsStealFrameBytesAfter"], 16)
        self.assertEqual(w51["zeroCallConcRbtreeAndBitwise"]["concDmbIshCount"], 0)
        self.assertEqual(w51["zeroCallConcRbtreeAndBitwise"]["concPsTempRefs"], 0)
        self.assertEqual(w51["zeroCallConcRbtreeAndBitwise"]["arithmeticShiftInsnsAfter"], 127)
        self.assertEqual(w51["zeroCallConcRbtreeAndBitwise"]["arithmeticShiftFrameBytesAfter"], 0)
        self.assertEqual(w51["zeroCallConcRbtreeAndBitwise"]["bitwiseNotInsnsAfter"], 60)
        self.assertEqual(w51["zeroCallConcRbtreeAndBitwise"]["bitwiseNotFrameBytesAfter"], 0)
        self.assertEqual(w51["zeroCallConcRbtreeAndBitwise"]["btqInsertInsnsAfter"], 363)
        self.assertEqual(w51["zeroCallConcRbtreeAndBitwise"]["btqInsertFpSavesAfter"], 0)
        self.assertEqual(w51["zeroCallConcRbtreeAndBitwise"]["btqRemoveInsnsAfter"], 327)
        self.assertEqual(w51["zeroCallConcRbtreeAndBitwise"]["toqInsertInsnsAfter"], 354)
        self.assertEqual(w51["zeroCallConcRbtreeAndBitwise"]["toqInsertFpSavesAfter"], 0)
        self.assertEqual(w51["zeroCallConcRbtreeAndBitwise"]["toqRemoveInsnsAfter"], 340)
        self.assertEqual(w51["losslessGscFrontCompilerModularization"]["frontObjDisasmDiffBytes"], 0)
        self.assertEqual(w51["losslessGscFrontCompilerModularization"]["frontObjDisasmLinesVerified"], 141196)
        self.assertEqual(w51["losslessGscFrontCompilerModularization"]["cumulativeModularizedLines"], 124200)
        self.assertEqual(w51["runtimeAsanUbsanQualification"]["passed"], 92)
        self.assertEqual(w51["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w51["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w51["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w51["runtimeTsanQualification"]["passed"], 92)
        self.assertEqual(w51["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertTrue(w51["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w51["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w51["unifiedMulticoreMatrixAndStress"]["officialMulticorePassed"], 100)
        self.assertEqual(w51["unifiedMulticoreMatrixAndStress"]["adversarialPassed"], 188)
        self.assertEqual(w51["unifiedMulticoreMatrixAndStress"]["stressPassed"], 250)
        self.assertEqual(w51["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 550)
        self.assertEqual(w51["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 114)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave52_zero_call_table_vec_mailbox_and_ptree2_modularization(self) -> None:
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org").read_text()

        conc_hdr = read_conc_primitives_tree()
        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        std_hdr = (ROOT / "vendor/gambit/lib/_std#.scm").read_text()
        thr_obj = read_scm_with_fragments("vendor/gambit/lib/_thread/hdr-smp-objects.scm")
        thr_mtx = (ROOT / "vendor/gambit/lib/_thread/smp-mutex.scm").read_text() + "".join(
            p.read_text() for p in sorted((ROOT / "vendor/gambit/lib/_thread/smp-mutex").glob("*.scm"))
        )
        thr_mb = (ROOT / "vendor/gambit/lib/_thread/smp-mailbox.scm").read_text()
        ptree2_orch = (ROOT / "vendor/gambit/gsc/_ptree2.scm").read_text()
        gsc_mk = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()

        self.assertIn("* 56. Wave 52:", blueprint)
        self.assertIn("Root Cause 30 (Wave 52 — Completed)", progress)
        self.assertIn("Root Cause 31 (Wave 53", progress)

        # P1: conc_primitives.h Section 9 + zero-call pure-leaf concurrent-table-set! + %ct-set-wb-slow!
        for sym in (
            "___conc_ct_set_fast_eligible",
            "___conc_vec_make_fast_valid",
            "___conc_mutex_public_fast_route",
            "___conc_mailbox_unlock_kind",
        ):
            self.assertIn(sym, conc_hdr)
        self.assertTrue(
            "___conc_ct_set_fast_eligible(" in conc_scm
            or "___conc_ct_set_fast_bytes_ok(" in conc_scm
        )
        self.assertIn("(define (%ct-set-wb-slow!", conc_scm)
        self.assertNotIn("___ps->temp", conc_scm)

        # P2A: Lean public make-*vector / make-string constructors (all 12)
        self.assertIn("prim-make-vect-public-slow", std_hdr)
        self.assertIn("(macro-max-fixnum32)", std_hdr)

        # P2B: Lean public/internal mutex & mailbox hosts + anonymous mailbox unlock
        self.assertIn("macro-thread-direct?", thr_obj)
        self.assertIn("macro-mutex-direct?", thr_obj)
        self.assertIn("macro-mutex-unlock-anonymous!", thr_obj)
        self.assertIn("##mutex-lock-public-slow!", thr_mtx)
        self.assertIn("##mutex-unlock-public-slow!", thr_mtx)
        self.assertIn("##mutex-unlock-thread-owner-slow!", thr_mtx)
        self.assertIn("##thread-mailbox-wait-or-timeout!", thr_mb)
        self.assertIn("##thread-send-public-slow", thr_mb)
        self.assertIn("##thread-mailbox-next-public-slow", thr_mb)
        self.assertIn("##thread-receive-public-slow", thr_mb)
        self.assertIn("(define-prim (##thread-send-with-mb thread obj mb)", thr_mb)

        # P4: Lossless 0-byte-diff gsc/_ptree2.scm modularization (3,495 lines exact)
        self.assertIn("PTREE2_SOURCES =", gsc_mk)
        self.assertIn("_ptree2.c: $(PTREE2_SOURCES)", gsc_mk)
        frag_lines = 0
        for frag in (
            "expand-prims-and-clone.scm",
            "analyze-and-copy.scm",
            "beta-reduce.scm",
            "lambda-lift.scm",
            "debug-and-c-intf-types.scm",
            "c-interface-codegen.scm",
        ):
            self.assertIn(f'(##include "_ptree2/{frag}")', ptree2_orch)
            fp = ROOT / "vendor/gambit/gsc/_ptree2" / frag
            self.assertTrue(fp.is_file())
            frag_lines += len(fp.read_text().splitlines())
        orch_non_inc = len(
            [ln for ln in ptree2_orch.splitlines() if '(##include "_ptree2/' not in ln]
        )
        self.assertEqual(orch_non_inc + frag_lines, 3495)

        # P3: Lean 4 unbounded-N proof + direct-include CBMC PSO verification
        w52 = receipt["verificationResults"]["wave52ZeroCallTableVecMailboxAndPtree2Modularization"]
        lean_w52 = (ROOT / w52["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w52, re.M))
        for thm in (
            "ct_set_satb_active_forces_slow",
            "ct_set_oversized_or_low_nursery_forces_slow",
            "ct_set_deferred_wb_exact_equiv",
            "ct_set_still_card_miss_still_marks_wb",
            "ct_set_count_delta_exact",
            "ct_set_cow_bucket_length_invariant",
            "vec_make_fast_valid_requires_nonneg_fixnum",
            "vec_make_fast_absent_fill_uses_default",
            "vec_make_fast_slow_exact_equiv",
            "vec_make_wide_int_bignum_routes_slow_and_succeeds",
            "vec_make_twelve_constructors_covered",
            "mutex_public_fast_route_exact",
            "mutex_lock_public_split_exact_equiv",
            "mutex_unlock_public_split_exact_equiv",
            "mailbox_unlock_kind_exhaustive_disjoint",
            "mailbox_unlock_anonymous_exact_equiv",
            "mailbox_waiter_flag_signal_no_lost_wakeup",
            "gsc_ptree2_modularization_line_conservation",
            "gsc_ptree2_fragment_disjoint_contiguous",
            "wave52_combined_safety_and_conservation",
        ):
            self.assertRegex(lean_w52, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w52 = (ROOT / w52["cbmcWave52DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_w52)
        for sym in (
            "N_THREADS",
            "PROP",
            "MUTANT_ID == 1",
            "MUTANT_ID == 2",
            "MUTANT_ID == 3",
            "MUTANT_ID != 4",
            "MUTANT_ID == 5",
            "MUTANT_ID == 6",
        ):
            self.assertIn(sym, cbmc_w52)

        self.assertEqual(w52["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w52["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w52["lean4UnboundedNProof"]["theoremsProved"], 20)
        self.assertEqual(w52["lean4UnboundedNProof"]["cumulativeLean4Files"], 34)
        self.assertEqual(w52["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 771)
        self.assertEqual(w52["cbmcWave52DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w52["cbmcWave52DirectIncludeProductionPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w52["cbmcWave52DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w52["cbmcWave52DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w52["cbmcWave52DirectIncludeProductionPso"]["cumulativeCbmcModels"], 46)
        self.assertEqual(w52["cbmcWave52PsoMutants"]["killed"], 6)
        self.assertEqual(w52["zeroCallTableVecAndMailbox"]["ctSetBlBlrAfter"], 0)
        self.assertEqual(w52["zeroCallTableVecAndMailbox"]["ctSetFrameBytesAfter"], 80)
        self.assertEqual(w52["zeroCallTableVecAndMailbox"]["concDmbIshCount"], 0)
        self.assertEqual(w52["zeroCallTableVecAndMailbox"]["publicVectorConstructorsOptimized"], 12)
        self.assertEqual(w52["zeroCallTableVecAndMailbox"]["makeVectorInsnsAfter"], 188)
        self.assertEqual(w52["zeroCallTableVecAndMailbox"]["makeF64vectorInsnsAfter"], 192)
        self.assertEqual(w52["zeroCallTableVecAndMailbox"]["makeU64vectorInsnsAfter"], 107)
        self.assertEqual(w52["zeroCallTableVecAndMailbox"]["makeU64vectorFrameBytesAfter"], 48)
        self.assertEqual(w52["zeroCallTableVecAndMailbox"]["threadSendInsnsAfter"], 74)
        self.assertEqual(w52["zeroCallTableVecAndMailbox"]["threadSendBlAfter"], 0)
        self.assertEqual(w52["zeroCallTableVecAndMailbox"]["threadSendFrameBytesAfter"], 0)
        self.assertEqual(w52["zeroCallTableVecAndMailbox"]["mutexLockInsnsAfter"], 500)
        self.assertEqual(w52["zeroCallTableVecAndMailbox"]["mutexUnlockInsnsAfter"], 605)
        self.assertEqual(w52["zeroCallTableVecAndMailbox"]["mailboxNextOrReceiveInsnsAfter"], 785)
        self.assertEqual(w52["losslessGscPtree2CompilerModularization"]["ptree2ObjDisasmDiffBytes"], 0)
        self.assertEqual(w52["losslessGscPtree2CompilerModularization"]["ptree2ObjDisasmLinesVerified"], 122597)
        self.assertEqual(w52["losslessGscPtree2CompilerModularization"]["cumulativeModularizedLines"], 127695)
        self.assertEqual(w52["runtimeAsanUbsanQualification"]["passed"], 94)
        self.assertEqual(w52["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w52["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w52["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w52["runtimeTsanQualification"]["passed"], 94)
        self.assertEqual(w52["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertTrue(w52["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w52["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w52["unifiedMulticoreMatrixAndStress"]["officialMulticorePassed"], 100)
        self.assertEqual(w52["unifiedMulticoreMatrixAndStress"]["adversarialPassed"], 192)
        self.assertEqual(w52["unifiedMulticoreMatrixAndStress"]["stressPassed"], 260)
        self.assertEqual(w52["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 564)
        self.assertEqual(w52["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 116)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave53_still_wb_len_num_mutex_and_ptree1_modularization(self) -> None:
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org").read_text()
        conc_hdr = read_conc_primitives_tree()
        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        cfg_inc = (ROOT / "vendor/gambit/lib/_mem/configuration.inc").read_text()
        gen_inc = (ROOT / "vendor/gambit/lib/_mem/generational.inc").read_text()
        num_cdecl = (ROOT / "vendor/gambit/lib/_num/c-decls.scm").read_text()
        num_str = read_scm_with_fragments("vendor/gambit/lib/_num/string-conversion.scm")
        std_scm = (ROOT / "vendor/gambit/lib/_std.scm").read_text()
        list_scm = (ROOT / "vendor/gambit/lib/gambit/list/list.scm").read_text() + "".join(
            p.read_text()
            for p in sorted((ROOT / "vendor/gambit/lib/gambit/list/parts").glob("*.scm"))
        )
        lib_mk = (ROOT / "vendor/gambit/lib/makefile.in").read_text()
        thr_mtx = (ROOT / "vendor/gambit/lib/_thread/smp-mutex.scm").read_text() + "".join(
            p.read_text() for p in sorted((ROOT / "vendor/gambit/lib/_thread/smp-mutex").glob("*.scm"))
        )
        gsc_mk = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()
        ptree1_orch = (ROOT / "vendor/gambit/gsc/_ptree1.scm").read_text()

        self.assertIn("* 57. Wave 53:", blueprint)
        self.assertIn("Root Cause 31 (Wave 53 — Completed)", progress)
        self.assertIn("Root Cause 32 (Wave 54", progress)

        # P1: conc_primitives.h Section 10 + ___CONC_ALWAYS_INLINE + _Static_assert + still WB fast-exit
        for sym in (
            "___CONC_ALWAYS_INLINE",
            "___conc_u32_div100_fast",
            "___CONC_STILL_LENGTH",
            "___CONC_STILL_DIRTY",
            "___CONC_STILL_BODY",
            "___CONC_STILL_FLAG_DIRTY",
            "___CONC_STILL_FLAG_YOUNG",
            "___CONC_STILL_FLAG_CARD_MAP",
            "___conc_still_card_bitmap_words",
            "___conc_still_wb_already_dirty",
            "___conc_list_len_fast_route",
            "___conc_mutex_unlock_handoff_kind",
        ):
            self.assertIn(sym, conc_hdr)
        self.assertIn("_Static_assert(___CONC_STILL_LENGTH == ___STILL_LENGTH", cfg_inc)
        self.assertIn("_Static_assert(___CONC_STILL_FLAG_CARD_MAP == (uint64_t)___STILL_FLAG_CARD_MAP", cfg_inc)
        self.assertIn("___conc_still_card_bitmap_words(", cfg_inc)
        self.assertIn("___conc_still_wb_already_dirty(", gen_inc)
        self.assertIn("___conc_still_wb_already_dirty(", conc_scm)
        self.assertIn("___conc_still_card_bitmap_words(", conc_scm)

        # P2A: reciprocal division-free number->string + zero-poll bounded fast length/##length
        self.assertIn("__attribute__((always_inline))", num_cdecl)
        self.assertRegex(
            num_str,
            r"\(define-prim \(number->string n #!optional \(r \(macro-absent-obj\)\)\)\s*\(##declare \(not interrupts-enabled\)\)",
        )
        self.assertTrue(
            '#include \\"conc_primitives.h\\"' in std_scm
            or '#include \\"_conc/std_num.h\\"' in std_scm
        )
        self.assertTrue(
            "_std@obj@: _std.c os.h conc_primitives.h" in lib_mk
            or "_std@obj@: _std.c os.h _conc/prologue.h _conc/std_num.h" in lib_mk
        )
        self.assertIn("##length-prim-slow", list_scm)
        self.assertIn("##length-public-slow", list_scm)
        self.assertTrue(
            "___conc_list_len_fast_route(" in list_scm
            or "___conc_list_len_tagged_fast_ok(" in list_scm
        )

        # P2B: contended anonymous mutex-unlock handoff fast path
        self.assertIn("##mutex-unlock-toq-remove!", thr_mtx)
        self.assertIn("##mutex-unlock-out-of-line-general!", thr_mtx)
        self.assertIn("___conc_mutex_unlock_handoff_kind(", thr_mtx)

        # P4: lossless 0-byte-diff gsc/_ptree1.scm modularization (3,049 lines exact)
        self.assertIn("PTREE1_SOURCES =", gsc_mk)
        self.assertIn("_ptree1.c: $(PTREE1_SOURCES)", gsc_mk)
        frag_lines = 0
        for frag in (
            "adt-and-utils.scm",
            "normalize-and-top.scm",
            "pt-core-and-lambda.scm",
            "pt-body-and-control.scm",
            "syntax-predicates-and-bindings.scm",
            "declarations-and-macros.scm",
        ):
            self.assertIn(f'(##include "_ptree1/{frag}")', ptree1_orch)
            fp = ROOT / "vendor/gambit/gsc/_ptree1" / frag
            self.assertTrue(fp.is_file())
            frag_lines += len(fp.read_text().splitlines())
        orch_non_inc = len(
            [ln for ln in ptree1_orch.splitlines() if '(##include "_ptree1/' not in ln]
        )
        self.assertEqual(orch_non_inc + frag_lines, 3049)

        # P3: Lean 4 unbounded-N proof + direct-include CBMC PSO verification
        w53 = receipt["verificationResults"]["wave53StillWbLengthNumStrMutexAndPtree1Modularization"]
        lean_w53 = (ROOT / w53["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w53, re.M))
        for thm in (
            "still_wb_requires_both_local_escapes",
            "still_wb_young_still_with_escapes_fast",
            "still_wb_clean_mature_forces_slow",
            "still_wb_unmarked_card_forces_slow",
            "still_wb_fast_exit_exact_equiv",
            "still_card_bitmap_words_bijective_4096_and_16384",
            "u32_div100_fast_exact_below_10000",
            "u32_rem100_fast_exact_below_10000",
            "u32_div100_fast_reconstructs_value",
            "list_len_fast_route_requires_null_and_bound",
            "list_len_fast_slow_exact_equiv",
            "list_len_short_proper_zero_poll",
            "mutex_unlock_handoff_kind_exact",
            "mutex_unlock_handoff_thread_owner_routes_general",
            "mutex_unlock_handoff_toq_waiter_routes_general",
            "mutex_unlock_handoff_fast_exact_equiv",
            "mutex_unlock_handoff_lock_balance",
            "gsc_ptree1_modularization_line_conservation",
            "gsc_ptree1_fragment_disjoint_contiguous",
            "wave53_combined_safety_and_conservation",
        ):
            self.assertRegex(lean_w53, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w53 = (ROOT / w53["cbmcWave53DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_w53)
        for sym in (
            "N_THREADS",
            "PROP",
            "MUTANT_ID == 1",
            "MUTANT_ID == 2",
            "MUTANT_ID == 3",
            "MUTANT_ID == 4",
            "MUTANT_ID == 5",
            "MUTANT_ID == 6",
        ):
            self.assertIn(sym, cbmc_w53)

        self.assertEqual(w53["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w53["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w53["lean4UnboundedNProof"]["theoremsProved"], 20)
        self.assertEqual(w53["lean4UnboundedNProof"]["cumulativeLean4Files"], 35)
        self.assertEqual(w53["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 791)
        self.assertEqual(w53["cbmcWave53DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w53["cbmcWave53DirectIncludeProductionPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w53["cbmcWave53DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w53["cbmcWave53DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w53["cbmcWave53DirectIncludeProductionPso"]["cumulativeCbmcModels"], 47)
        self.assertEqual(w53["cbmcWave53PsoMutants"]["killed"], 6)
        self.assertEqual(w53["stillWbLengthNumStrAndMutexHandoff"]["ctSetBlBlrAfter"], 0)
        self.assertEqual(w53["stillWbLengthNumStrAndMutexHandoff"]["concDmbIshCount"], 0)
        self.assertEqual(w53["stillWbLengthNumStrAndMutexHandoff"]["ycsbWbSlowSamplesAfter"], 2)
        self.assertEqual(w53["stillWbLengthNumStrAndMutexHandoff"]["ycsbCtSetWbSlowSamplesAfter"], 0)
        self.assertEqual(w53["stillWbLengthNumStrAndMutexHandoff"]["lengthInsnsAfter"], 62)
        self.assertEqual(w53["stillWbLengthNumStrAndMutexHandoff"]["lengthBlAfter"], 0)
        self.assertEqual(w53["stillWbLengthNumStrAndMutexHandoff"]["lengthPollsAfter"], 0)
        self.assertEqual(w53["stillWbLengthNumStrAndMutexHandoff"]["numberToStringBlAfter"], 0)
        self.assertEqual(w53["stillWbLengthNumStrAndMutexHandoff"]["numberToStringUdivAfter"], 0)
        self.assertEqual(w53["stillWbLengthNumStrAndMutexHandoff"]["numberToStringPollsAfter"], 0)
        self.assertEqual(w53["stillWbLengthNumStrAndMutexHandoff"]["mutexUnlockOutOfLineInsnsAfter"], 506)
        self.assertEqual(w53["stillWbLengthNumStrAndMutexHandoff"]["mutexUnlockOutOfLineBlAfter"], 15)
        self.assertEqual(w53["losslessGscPtree1CompilerModularization"]["ptree1ObjDisasmDiffBytes"], 0)
        self.assertEqual(w53["losslessGscPtree1CompilerModularization"]["ptree1ObjDisasmLinesVerified"], 113539)
        self.assertEqual(w53["losslessGscPtree1CompilerModularization"]["cumulativeModularizedLines"], 130744)
        self.assertEqual(w53["runtimeAsanUbsanQualification"]["passed"], 96)
        self.assertEqual(w53["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w53["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w53["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w53["runtimeTsanQualification"]["passed"], 96)
        self.assertEqual(w53["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertTrue(w53["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w53["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w53["unifiedMulticoreMatrixAndStress"]["officialMulticorePassed"], 100)
        self.assertEqual(w53["unifiedMulticoreMatrixAndStress"]["adversarialPassed"], 196)
        self.assertEqual(w53["unifiedMulticoreMatrixAndStress"]["stressPassed"], 270)
        self.assertEqual(w53["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 578)
        self.assertEqual(w53["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 118)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave54_direct_rest_hosts_mailbox_oshint_and_gvm_modularization(self) -> None:
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org").read_text()
        conc_hdr = read_conc_primitives_tree()
        rest_hosts = (ROOT / "vendor/gambit/lib/_setup/rest-fast-hosts.inc").read_text()
        setup_c = (ROOT / "vendor/gambit/lib/setup.c").read_text()
        prog_setup = (ROOT / "vendor/gambit/lib/_setup/program-setup.inc").read_text()
        lib_mk = (ROOT / "vendor/gambit/lib/makefile.in").read_text()
        thr_mb = (ROOT / "vendor/gambit/lib/_thread/smp-mailbox.scm").read_text()
        thr_cv = (ROOT / "vendor/gambit/lib/_thread/smp-condvar-tgroup.scm").read_text() + "".join(
            p.read_text() for p in sorted((ROOT / "vendor/gambit/lib/_thread/smp-condvar-tgroup").glob("*.scm"))
        )
        thr_ops = read_scm_with_fragments("vendor/gambit/lib/_thread/smp-thread-ops.scm")
        srfi230 = (ROOT / "vendor/gambit/lib/srfi/230/230.scm").read_text()
        gsc_mk = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()
        gvm_orch = (ROOT / "vendor/gambit/gsc/_gvm.scm").read_text()

        self.assertIn("* 58. Wave 54:", blueprint)
        self.assertIn("Root Cause 32 (Wave 54 — Completed)", progress)
        self.assertIn("Root Cause 33 (Wave 55", progress)

        # P1: conc_primitives.h Section 11 + direct -O3 leaf C rest/key hosts
        for sym in (
            "___conc_rest_prepush_slots",
            "___conc_mailbox_send_fast_kind",
            "___conc_mailbox_recv_fast_kind",
            "___conc_os_hint_escalate",
            "___conc_steal_hop0_kind",
        ):
            self.assertIn(sym, conc_hdr)
        for sym in (
            "___HAVE_DIRECT_REST_FAST_HOSTS",
            "___REST_FAST_NO_VEC",
            "___REST_FAST_LBL_INTRO",
            "___REST_FAST_LBL_RET",
            "___fast_rest_fallback_lbl",
            "___conc_rest_prepush_slots(",
            "___H_fast_handler_get_rest",
            "___H_fast_handler_get_key",
            "___H_fast_handler_get_key_rest",
            "___setup_rest_fast_hosts",
        ):
            self.assertIn(sym, rest_hosts)
        self.assertIn('#include "_setup/rest-fast-hosts.inc"', setup_c)
        self.assertIn("___setup_rest_fast_hosts(labels);", prog_setup)
        self.assertIn("_setup/rest-fast-hosts.inc", lib_mk)

        # P2A: single-spinlock mailbox send/recv + condvar TOQ delegation + hop-0 steal + OS-hint
        for sym in (
            "##thread-send-with-mb-cell-slow!",
            "##thread-send-with-mb-slow!",
            "##thread-mailbox-next-or-receive-slow!",
        ):
            self.assertIn(sym, thr_mb)
        self.assertIn("##mutex-unlock-toq-remove!", thr_cv)
        self.assertIn("##thread-yield-steal-scan!", thr_ops)
        self.assertIn("___conc_os_hint_escalate(", thr_ops)

        # P2B: zero-frame lean srfi/230 atomic-fxbox-*
        for sym in (
            "%atomic-fxbox-ref-slow",
            "%atomic-fxbox-set-slow!",
            "%atomic-fxbox-fetch-add-slow!",
            "%atomic-fxbox-fetch-sub-slow!",
        ):
            self.assertIn(sym, srfi230)

        # P4: lossless 0-byte-diff gsc/_gvm.scm modularization (3,037 lines exact)
        self.assertIn("GVM_SOURCES =", gsc_mk)
        self.assertIn("_gvm.c: $(GVM_SOURCES)", gsc_mk)
        frag_lines = 0
        for frag in (
            "opnds-and-bbs.scm",
            "bbs-purify-and-reach.scm",
            "bbs-common-code.scm",
            "sequentialize.scm",
            "write-bb-and-dot.scm",
            "format-and-debug-info.scm",
        ):
            self.assertIn(f'(##include "_gvm/{frag}")', gvm_orch)
            fp = ROOT / "vendor/gambit/gsc/_gvm" / frag
            self.assertTrue(fp.is_file())
            frag_lines += len(fp.read_text().splitlines())
        orch_non_inc = len(
            [ln for ln in gvm_orch.splitlines() if '(##include "_gvm/' not in ln]
        )
        self.assertEqual(orch_non_inc + frag_lines, 3037)

        # P3: Lean 4 unbounded-N proof + direct-include CBMC PSO verification
        w54 = receipt["verificationResults"]["wave54DirectRestHostsMailboxOsHintAndGvmModularization"]
        lean_w54 = (ROOT / w54["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w54, re.M))
        for thm in (
            "rest_prepush_nonneg",
            "rest_prepush_covers_pushed_and_post",
            "rest_prepush_upper_bound",
            "rest_prepush_covers_post",
            "rest_prepush_monotone_na",
            "rest_prepush_zero_args",
            "mailbox_send_fast_requires_all_guards",
            "mailbox_send_preserves_signal",
            "mailbox_send_never_fast_without_trylock",
            "mailbox_send_never_fast_with_waiter",
            "mailbox_recv_fast_requires_all_guards",
            "mailbox_recv_pop_iff_nonempty",
            "mailbox_recv_empty_handoff_iff",
            "os_hint_oversubscribed_always_escalates",
            "os_hint_nonpositive_cpus_always_escalates",
            "os_hint_bounded_liveness_non_oversub",
            "os_hint_throttles_below_period_when_non_oversub",
            "steal_hop0_fast_iff_unpinned_locked",
            "steal_hop0_pinned_always_outlines",
            "steal_hop0_range_exhaustive",
            "gvm_six_fragment_count",
            "gvm_exact_line_conservation",
            "cumulative_modularized_lines_w54",
        ):
            self.assertRegex(lean_w54, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w54 = (ROOT / w54["cbmcWave54DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_w54)
        for sym in (
            "MUTANT_REST_PREPUSH_DROP",
            "MUTANT_MB_SEND_SKIP_OWNER",
            "MUTANT_MB_RECV_SKIP_BTQ",
            "MUTANT_OSHINT_STARVE_OVERSUB",
            "MUTANT_OSHINT_NEVER_ESCALATE",
            "MUTANT_STEAL_PINNED_FAST",
        ):
            self.assertIn(sym, cbmc_w54)
            self.assertIn(sym, blueprint)

        self.assertTrue(w54["zeroAbiBreak"])
        self.assertEqual(w54["publicHeaderChurn"], 0)
        self.assertEqual(w54["gscBootChurn"], 0)
        self.assertEqual(w54["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w54["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w54["lean4UnboundedNProof"]["warningCount"], 0)
        self.assertEqual(w54["lean4UnboundedNProof"]["theoremsProved"], 23)
        self.assertEqual(w54["lean4UnboundedNProof"]["cumulativeLean4Files"], 36)
        self.assertEqual(w54["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 814)
        self.assertEqual(w54["cbmcWave54DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w54["cbmcWave54DirectIncludeProductionPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w54["cbmcWave54DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w54["cbmcWave54DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w54["cbmcWave54DirectIncludeProductionPso"]["cumulativeCbmcModels"], 48)
        self.assertEqual(w54["cbmcWave54PsoMutants"]["killed"], 6)
        m = w54["directRestHostsMailboxStealAndSrfi230"]
        self.assertEqual(m["fastHandlerGetRestInsnsAfter"], 168)
        self.assertEqual(m["fastHandlerGetRestBlAfter"], 0)
        self.assertEqual(m["fastHandlerGetRestFrameBytesAfter"], 0)
        self.assertEqual(m["fastHandlerGetKeyInsnsAfter"], 187)
        self.assertEqual(m["fastHandlerGetKeyBlAfter"], 0)
        self.assertEqual(m["fastHandlerGetKeyFrameBytesAfter"], 0)
        self.assertEqual(m["fastHandlerGetKeyRestInsnsAfter"], 272)
        self.assertEqual(m["fastHandlerGetKeyRestBlAfter"], 0)
        self.assertEqual(m["fastHandlerGetKeyRestFrameBytesAfter"], 48)
        self.assertEqual(m["fastHandlerGetKeyRestSimdAfter"], 0)
        self.assertEqual(m["legacyRestHandlersSamplesAfter"], 0)
        self.assertEqual(m["threadSendWithMbInsnsAfter"], 432)
        self.assertEqual(m["threadSendWithMbBlAfter"], 11)
        self.assertEqual(m["mailboxNextOrReceiveInsnsAfter"], 647)
        self.assertEqual(m["threadYieldStealInsnsAfter"], 527)
        self.assertEqual(m["atomicFxboxRefInsnsAfter"], 115)
        self.assertEqual(m["atomicFxboxRefFrameBytesAfter"], 0)
        self.assertEqual(m["atomicFxboxSetInsnsAfter"], 117)
        self.assertEqual(m["atomicFxboxFetchAddInsnsAfter"], 143)
        self.assertEqual(m["atomicFxboxFetchSubInsnsAfter"], 148)
        self.assertEqual(w54["losslessGscGvmCompilerModularization"]["gvmObjDisasmDiffBytes"], 0)
        self.assertEqual(w54["losslessGscGvmCompilerModularization"]["gvmObjDisasmLinesVerified"], 86348)
        self.assertEqual(w54["losslessGscGvmCompilerModularization"]["cumulativeModularizedLines"], 133781)
        self.assertEqual(w54["runtimeAsanUbsanQualification"]["passed"], 98)
        self.assertEqual(w54["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w54["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w54["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w54["runtimeTsanQualification"]["passed"], 98)
        self.assertEqual(w54["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertTrue(w54["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w54["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w54["unifiedMulticoreMatrixAndStress"]["officialMulticorePassed"], 100)
        self.assertEqual(w54["unifiedMulticoreMatrixAndStress"]["wave54AdversarialPassed"], 4)
        self.assertEqual(w54["unifiedMulticoreMatrixAndStress"]["stressPassed"], 280)
        self.assertEqual(w54["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 120)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave55_direct_reg_rest_conc_direct_scan_and_tuniv3_modularization(self) -> None:
        """Verify Wave 55 register-direct rest/key hosts, zero-frame concurrent ops, zero-double-fetch scan_complete_heap_chunk, gsc/_t-univ-3.scm modularization, and formal models."""
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org").read_text()

        conc_hdr = read_conc_primitives_tree()
        rest_hosts = (ROOT / "vendor/gambit/lib/_setup/rest-fast-hosts.inc").read_text()
        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        obj_scan = (ROOT / "vendor/gambit/lib/_mem/object-scanning.inc").read_text()
        gsc_mk = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()
        tuniv3_orch = (ROOT / "vendor/gambit/gsc/_t-univ-3.scm").read_text()

        self.assertIn("* 59. Wave 55:", blueprint)
        self.assertIn("Root Cause 33 (Wave 55 — Completed)", progress)
        self.assertIn("Root Cause 34 (Wave 56", progress)

        # P1: conc_primitives.h Section 12 + register-direct zero-push rest/key hosts + non-keyword early-exit
        for sym in (
            "___conc_rest_direct_mode",
            "___conc_key_rest_upfront_words",
            "___conc_key_rest_direct_push_count",
            "___conc_conc_direct_route",
            "___conc_scan_chunk_queue_kind",
        ):
            self.assertIn(sym, conc_hdr)
        for sym in (
            "___rest_fast_build_pairs_init",
            "if (!___KEYWORDP(key))",
            "___conc_rest_direct_mode(",
            "___conc_key_rest_upfront_words(",
            "___conc_key_rest_direct_push_count(",
        ):
            self.assertIn(sym, rest_hosts)

        # P2: zero-frame direct-type (gambit concurrent)
        for sym in (
            "macro-lf-queue-direct?",
            "macro-ws-deque-direct?",
            "macro-concurrent-table-direct?",
            "conc_still_vec_slot_wb_already_dirty",
        ):
            self.assertIn(sym, conc_scm)

        # P3A: zero-double-fetch scan_complete_heap_chunk
        self.assertIn("___conc_scan_chunk_queue_kind(", obj_scan)

        # P4: lossless 0-byte-diff gsc/_t-univ-3.scm modularization (5,116 lines exact)
        self.assertIn("T_UNIV_3_SOURCES =", gsc_mk)
        self.assertIn("_t-univ-3.c: $(T_UNIV_3_SOURCES)", gsc_mk)
        frag_lines = 0
        for frag in (
            "defs-and-decls.scm",
            "classes-and-returns.scm",
            "types-and-pairs.scm",
            "floats-and-numbers.scm",
            "boxes-vectors-and-structs.scm",
            "strings-symbols-calls-and-prims.scm",
        ):
            self.assertIn(f'(##include "_t-univ-3/{frag}")', tuniv3_orch)
            fp = ROOT / "vendor/gambit/gsc/_t-univ-3" / frag
            self.assertTrue(fp.is_file())
            frag_lines += len(fp.read_text().splitlines())
        orch_non_inc = len(
            [ln for ln in tuniv3_orch.splitlines() if '(##include "_t-univ-3/' not in ln]
        )
        self.assertEqual(orch_non_inc + frag_lines, 5116)

        # P3B: Lean 4 unbounded-N proof + direct-include CBMC PSO verification
        w55 = receipt["verificationResults"]["wave55DirectRegRestConcDirectAndScanQueueAndTUniv3Modularization"]
        lean_w55 = (ROOT / w55["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w55, re.M))
        for thm in (
            "rest_direct_mode_invalid_iff",
            "rest_direct_mode0_implies_na_ge_regs",
            "rest_direct_mode0_zero_stack_growth",
            "rest_direct_mode1_all_in_regs",
            "rest_direct_mode2_implies_np_gt_1",
            "rest_direct_mode_exhaustive",
            "key_rest_upfront_covers_exact_grant",
            "key_rest_upfront_nonneg",
            "key_rest_direct_push_zero_for_small_arity",
            "key_rest_direct_push_exact_partition",
            "non_keyword_never_matches_descriptor",
            "conc_direct_route_fast_requires_all_guards",
            "conc_direct_split_exact_equiv",
            "conc_direct_cross_module_uuid_never_rejected",
            "conc_direct_non_struct_always_errors",
            "scan_chunk_zero_double_fetch_exact_equiv",
            "scan_chunk_skips_imm_and_mature_zero_queue",
            "scan_chunk_live_movable_always_queued",
            "t_univ_3_six_fragment_count",
            "t_univ_3_exact_line_conservation",
            "cumulative_modularized_lines_w55",
        ):
            self.assertRegex(lean_w55, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w55 = (ROOT / w55["cbmcWave55DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_w55)
        for sym in (
            "MUTANT_REST_MODE0_STACK_GROW",
            "MUTANT_KEY_UPFRONT_UNDERBOUND",
            "MUTANT_KEY_DIRECT_PUSH_UNDER",
            "MUTANT_CONC_UUID_DROP_ERROR",
            "MUTANT_CONC_COW_NO_RELEASE",
            "MUTANT_SCAN_DROP_FORW_UPDATE",
        ):
            self.assertIn(sym, cbmc_w55)
            self.assertIn(sym, blueprint)

        self.assertTrue(w55["zeroAbiBreak"])
        self.assertEqual(w55["publicHeaderChurn"], 0)
        self.assertEqual(w55["gscBootChurn"], 0)
        self.assertEqual(w55["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w55["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w55["lean4UnboundedNProof"]["warningCount"], 0)
        self.assertEqual(w55["lean4UnboundedNProof"]["theoremsProved"], 21)
        self.assertEqual(w55["lean4UnboundedNProof"]["cumulativeLean4Files"], 37)
        self.assertEqual(w55["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 835)
        self.assertEqual(w55["cbmcWave55DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w55["cbmcWave55DirectIncludeProductionPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w55["cbmcWave55DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w55["cbmcWave55DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w55["cbmcWave55DirectIncludeProductionPso"]["cumulativeCbmcModels"], 49)
        self.assertEqual(w55["cbmcWave55PsoMutants"]["killed"], 6)
        m = w55["directRegRestConcDirectAndScanQueue"]
        self.assertEqual(m["fastHandlerGetRestInsnsAfter"], 297)
        self.assertEqual(m["fastHandlerGetRestBlAfter"], 0)
        self.assertEqual(m["fastHandlerGetRestFrameBytesAfter"], 0)
        self.assertEqual(m["fastHandlerGetRestSimdAfter"], 0)
        self.assertEqual(m["fastHandlerGetKeyRestInsnsAfter"], 248)
        self.assertEqual(m["fastHandlerGetKeyRestBlAfter"], 0)
        self.assertEqual(m["fastHandlerGetKeyRestFrameBytesAfter"], 48)
        self.assertEqual(m["fastHandlerGetKeyRestSimdAfter"], 0)
        self.assertEqual(m["concurrentTableRefInsnsAfter"], 108)
        self.assertEqual(m["concurrentTableRefFrameBytesAfter"], 0)
        self.assertEqual(m["concurrentTableSetInsnsAfter"], 306)
        self.assertEqual(m["concurrentTableSetFrameBytesAfter"], 96)
        self.assertEqual(m["concZeroFrameHotOpsCount"], 9)
        self.assertEqual(m["concDmbIshCount"], 0)
        self.assertEqual(m["scanCompleteHeapChunkInsnsAfter"], 984)
        self.assertEqual(w55["losslessGscTUniv3CompilerModularization"]["tUniv3ObjDisasmDiffBytes"], 0)
        self.assertEqual(w55["losslessGscTUniv3CompilerModularization"]["tUniv3ObjDisasmLinesVerified"], 169247)
        self.assertEqual(w55["losslessGscTUniv3CompilerModularization"]["cumulativeModularizedLines"], 138897)
        self.assertEqual(w55["runtimeAsanUbsanQualification"]["passed"], 100)
        self.assertEqual(w55["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w55["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w55["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w55["runtimeTsanQualification"]["passed"], 100)
        self.assertEqual(w55["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertTrue(w55["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w55["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w55["unifiedMulticoreMatrixAndStress"]["officialMulticorePassed"], 100)
        self.assertEqual(w55["unifiedMulticoreMatrixAndStress"]["adversarialPassed"], 204)
        self.assertEqual(w55["unifiedMulticoreMatrixAndStress"]["stressPassed"], 290)
        self.assertEqual(w55["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 606)
        self.assertEqual(w55["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 122)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave56_batch_vec_scan_steal_numstr_and_tuniv1_modularization(self) -> None:
        """Verify Wave 56 quad-skip batched scan_complete_heap_chunk, backoff-first pure-leaf ws_steal_retry_slow, fast number->string, gsc/_t-univ-1.scm modularization, and formal models."""
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org").read_text()

        conc_hdr = read_conc_primitives_tree()
        obj_scan = (ROOT / "vendor/gambit/lib/_mem/object-scanning.inc").read_text()
        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        gsc_mk = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()
        tuniv1_orch = (ROOT / "vendor/gambit/gsc/_t-univ-1.scm").read_text()

        self.assertIn("* 60. Wave 56:", blueprint)
        self.assertIn("Root Cause 34 (Wave 56 — Completed)", progress)
        self.assertIn("Root Cause 35 (Wave 57", progress)

        # P1 + P2 + P3A: conc_primitives.h Section 3 upgrades & Section 13 helpers
        for sym in (
            "___CONC_SCAN_PENDING_CAP",
            "___CONC_SCAN_INLINE_MAX_WORDS",
            "___conc_scan_quad_all_imm",
            "___conc_scan_pending_flush_needed",
            "___conc_scan_inline_admit",
            "___conc_ws_retry_max_attempts",
            "___conc_ws_retry_precheck_abort",
            "___conc_ws_retry_backoff_spins",
            "___conc_u64_digits10",
            "___conc_dec_pairs_u32_table",
            "___conc_u32_div10000_fast",
            "___conc_format_u64_dec_u32",
        ):
            self.assertIn(sym, conc_hdr)

        # P1: quad-immediate skip + single noinline flush + portable parity _Static_assert + no-tree-vectorize
        for sym in (
            "scan_flush_pending_cells",
            "___GC_SCAN_QUAD_IMM_SKIP",
            "___CONC_SCAN_PENDING_CAP",
            "no-tree-vectorize",
            "(___tFIXNUM & 1) == 0 && (___tSPECIAL & 1) == 0",
        ):
            self.assertIn(sym, obj_scan)

        # P2: backoff-first pure-leaf ws_steal_retry_slow (post2_thr6)
        self.assertIn("___conc_ws_retry_max_attempts(", conc_scm)
        self.assertTrue(
            "___conc_ws_retry_backoff_spins" in conc_scm
            or "___conc_ws_steal_retry_spins_unified(" in conc_scm
            or "___conc_ws_steal_retry_spins_premax(" in conc_scm
        )
        self.assertTrue(
            "___conc_ws_retry_precheck_abort(" in conc_scm
            or "___conc_ws_steal_bounds_state(" in conc_scm
            or "___conc_ws_steal_raw_deep(" in conc_scm
        )

        # P4: lossless 0-byte-diff gsc/_t-univ-1.scm modularization (4,532 lines exact)
        self.assertIn("T_UNIV_1_SOURCES =", gsc_mk)
        self.assertIn("_t-univ-1.c: $(T_UNIV_1_SOURCES)", gsc_mk)
        frag_lines = 0
        for frag in (
            "options-and-decls.scm",
            "statements-and-rts.scm",
            "exprs-and-linking.scm",
            "objs-and-gvm-compile.scm",
            "labels-and-ctx.scm",
            "opnds-and-literals.scm",
        ):
            self.assertIn(f'(##include "_t-univ-1/{frag}")', tuniv1_orch)
            fp = ROOT / "vendor/gambit/gsc/_t-univ-1" / frag
            self.assertTrue(fp.is_file())
            frag_lines += len(fp.read_text().splitlines())
        orch_non_inc = len(
            [ln for ln in tuniv1_orch.splitlines() if '(##include "_t-univ-1/' not in ln]
        )
        self.assertEqual(orch_non_inc + frag_lines, 4532)

        # P3B: Lean 4 unbounded-N proof + direct-include CBMC PSO verification
        w56 = receipt["verificationResults"]["wave56BatchVecScanStealFastNumStrAndTUniv1Modularization"]
        lean_w56 = (ROOT / w56["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w56, re.M))
        for thm in (
            "scan_quad_all_imm_iff_all_even",
            "scan_quad_skip_never_drops_heap_ptr",
            "scan_quad_step_preserves_remaining_sum",
            "scan_pending_flush_bounds_index",
            "scan_pending_256_strictly_exceeds_64",
            "scan_inline_admit_covers_64",
            "ws_retry_max_attempts_bounded",
            "ws_retry_high_streak_single_attempt",
            "ws_retry_precheck_aborts_empty_or_thin",
            "ws_retry_precheck_admits_deep_deque",
            "ws_retry_backoff_spins_lower_bound",
            "ws_retry_backoff_spins_upper_bound",
            "ws_retry_backoff_spread_covers_full_window",
            "digits10_small_exact_1",
            "digits10_small_exact_2",
            "digits10_small_exact_3",
            "digits10_small_exact_4",
            "u32_div10000_fast_exact_below_1e8",
            "u32_div10000_reconstructs_value",
            "dec_pair_u32_exact_digits",
            "t_univ_1_six_fragment_count",
            "t_univ_1_exact_line_conservation",
            "cumulative_modularized_lines_w56",
        ):
            self.assertRegex(lean_w56, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w56 = (ROOT / w56["cbmcWave56DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_w56)
        for sym in (
            "MUTANT_SCAN_QUAD_DROP_HEAP",
            "MUTANT_WS_RETRY_SKIP_DEKKER",
            "MUTANT_WS_RETRY_UNBOUNDED_SPINS",
            "MUTANT_WS_PRECHECK_ALLOW_EMPTY",
            "MUTANT_DIV10000_WRONG_SHIFT",
            "MUTANT_DIGITS10_BOUND_OFF1",
        ):
            self.assertIn(sym, cbmc_w56)
            self.assertIn(sym, blueprint)

        self.assertTrue(w56["zeroAbiBreak"])
        self.assertEqual(w56["publicHeaderChurn"], 0)
        self.assertEqual(w56["gscBootChurn"], 0)
        self.assertEqual(w56["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w56["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w56["lean4UnboundedNProof"]["warningCount"], 0)
        self.assertEqual(w56["lean4UnboundedNProof"]["theoremsProved"], 23)
        self.assertEqual(w56["lean4UnboundedNProof"]["cumulativeLean4Files"], 38)
        self.assertEqual(w56["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 858)
        self.assertEqual(w56["cbmcWave56DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w56["cbmcWave56DirectIncludeProductionPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w56["cbmcWave56DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w56["cbmcWave56DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w56["cbmcWave56DirectIncludeProductionPso"]["cumulativeCbmcModels"], 50)
        self.assertEqual(w56["cbmcWave56PsoMutants"]["killed"], 6)
        m = w56["batchVecScanStealAndFastNumStr"]
        self.assertEqual(m["scanCompleteHeapChunkInsnsAfter"], 850)
        self.assertEqual(m["scanCompleteHeapChunkBlAfter"], 13)
        self.assertEqual(m["scanCompleteHeapChunkSpAfter"], 117)
        self.assertEqual(m["scanCompleteHeapChunkSimdAfter"], 0)
        self.assertEqual(m["scanPendingCellsCap"], 256)
        self.assertEqual(m["scanInlineMaxWords"], 64)
        self.assertEqual(m["wsStealRetrySlowInsnsAfter"], 99)
        self.assertEqual(m["wsStealRetrySlowBlAfter"], 0)
        self.assertEqual(m["wsStealRetrySlowSpAfter"], 0)
        self.assertEqual(m["wsStealRetrySlowFrameBytesAfter"], 0)
        self.assertEqual(m["wsStealRetrySlowDmbAfter"], 0)
        self.assertEqual(m["wsStealRetrySlowSimdAfter"], 0)
        self.assertEqual(m["wsStealRetryPolicy"], "post2_thr6")
        self.assertEqual(m["numberToStringInsnsAfter"], 304)
        self.assertEqual(m["numberToStringBlAfter"], 0)
        self.assertEqual(m["numberToStringFrameBytesAfter"], 0)
        self.assertEqual(m["numberToStringSimdAfter"], 0)
        self.assertEqual(w56["losslessGscTUniv1CompilerModularization"]["tUniv1ObjDisasmDiffBytes"], 0)
        self.assertEqual(w56["losslessGscTUniv1CompilerModularization"]["tUniv1ObjDisasmLinesVerified"], 173133)
        self.assertEqual(w56["losslessGscTUniv1CompilerModularization"]["cumulativeModularizedLines"], 143429)
        self.assertEqual(w56["runtimeAsanUbsanQualification"]["passed"], 102)
        self.assertEqual(w56["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w56["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w56["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w56["runtimeTsanQualification"]["passed"], 102)
        self.assertEqual(w56["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertTrue(w56["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w56["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w56["unifiedMulticoreMatrixAndStress"]["officialMulticorePassed"], 100)
        self.assertEqual(w56["unifiedMulticoreMatrixAndStress"]["adversarialPassed"], 208)
        self.assertEqual(w56["unifiedMulticoreMatrixAndStress"]["stressPassed"], 300)
        self.assertEqual(w56["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 620)
        self.assertEqual(w56["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 124)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave57_two_word_census_quad_copy_reg_key_and_tuniv4_modularization(self) -> None:
        """Verify Wave 57 two-word census claim, quad-unrolled GC copy + cold rollover, register-only 1..2 keyword get_key_rest, gsc/_t-univ-4.scm modularization, and formal models."""
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org").read_text()

        conc_hdr = read_conc_primitives_tree()
        copy_plan = (ROOT / "vendor/gambit/lib/_mem/copy-planning.inc").read_text()
        copy_res = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        rest_hosts = (ROOT / "vendor/gambit/lib/_setup/rest-fast-hosts.inc").read_text()
        gsc_mk = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()
        tuniv4_orch = (ROOT / "vendor/gambit/gsc/_t-univ-4.scm").read_text()

        self.assertIn("* 61. Wave 57:", blueprint)
        self.assertIn("Root Cause 35 (Wave 57 — Completed)", progress)
        self.assertIn("Root Cause 36 (Wave 58", progress)

        # Section 14 helpers in conc_primitives.h
        for sym in (
            "___conc_census_two_word_eligible",
            "___conc_census_two_word_first_mask",
            "___conc_census_two_word_first_pat",
            "___conc_census_two_word_second_mask",
            "___conc_census_two_word_second_pat",
            "___conc_gc_copy_quads",
            "___conc_gc_copy_tail",
            "___conc_key_rest_reg2_eligible",
        ):
            self.assertIn(sym, conc_hdr)

        # P1: inline two-word census occupancy claim + quad-immediate skip
        for sym in (
            "___conc_census_two_word_eligible(",
            "___conc_census_two_word_first_mask(",
            "___conc_census_two_word_second_mask(",
            "___conc_scan_quad_all_imm(",
            "no-tree-vectorize",
        ):
            self.assertIn(sym, copy_plan)

        # P2: quad-unrolled GC copy + quad-skip + cold rollover + GCC no-tree-vectorize
        for sym in (
            "gc_mark_rollover_chunk_cold",
            "___conc_gc_copy_quads(",
            "___conc_gc_copy_tail(",
            "___conc_scan_quad_all_imm(",
            "no-tree-vectorize",
        ):
            self.assertIn(sym, copy_res)

        # P3A: register-only 1..2 keyword fast path + tail-called wide host
        self.assertTrue(
            "___conc_key_rest_reg2_eligible(" in rest_hosts
            or "___conc_key_rest_dispatch_mode(" in rest_hosts
        )
        self.assertIn("___rest_fast_get_key_rest_wide", rest_hosts)

        # P4: lossless 0-byte-diff gsc/_t-univ-4.scm modularization (3,798 lines exact)
        self.assertIn("T_UNIV_4_SOURCES =", gsc_mk)
        self.assertIn("_t-univ-4.c: $(T_UNIV_4_SOURCES)", gsc_mk)
        frag_lines = 0
        for frag in (
            "types-and-fixnums.scm",
            "flonums.scm",
            "pairs-boxes-and-vectors.scm",
            "strings-tables-and-symbols.scm",
            "ctrlpt-and-continuations.scm",
            "bignums-and-host-inline.scm",
        ):
            self.assertIn(f'(##include "_t-univ-4/{frag}")', tuniv4_orch)
            fp = ROOT / "vendor/gambit/gsc/_t-univ-4" / frag
            self.assertTrue(fp.is_file())
            frag_lines += len(fp.read_text().splitlines())
        orch_non_inc = len(
            [ln for ln in tuniv4_orch.splitlines() if '(##include "_t-univ-4/' not in ln]
        )
        self.assertEqual(orch_non_inc + frag_lines, 3798)

        # P3B: Lean 4 unbounded-N proof + direct-include CBMC PSO verification
        w57 = receipt["verificationResults"]["wave57TwoWordCensusQuadCopyRegKeyAndTUniv4Modularization"]
        lean_w57 = (ROOT / w57["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w57, re.M))
        for thm in (
            "census_single_two_disjoint",
            "census_claim_trichotomy",
            "census_two_word_slot_sum",
            "census_two_word_first_take_bounds",
            "census_two_word_rem_bounds",
            "census_two_word_covers_all_ordinary_crossings",
            "census_two_word_first_shift_safe_u64",
            "census_two_word_second_shift_safe_u64",
            "census_two_word_first_mask_fits_word",
            "census_two_word_second_mask_fits_word",
            "census_two_word_slot_partition_iff",
            "census_two_word_concrete_pair_crossing_31",
            "census_two_word_concrete_full_second_word",
            "gc_copy_quad_partition_exact",
            "gc_copy_tail_strictly_below_4",
            "gc_copy_quads_pos_above_4",
            "gc_copy_step_decreases_remaining",
            "census_quad_trim_preserves_index_sum",
            "key_rest_reg2_bounds",
            "key_rest_reg2_rejects_above_2",
            "key_slot_first_occurrence_wins",
            "t_univ_4_six_fragment_count",
            "t_univ_4_exact_line_conservation",
            "cumulative_modularized_lines_w57",
        ):
            self.assertRegex(lean_w57, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w57 = (ROOT / w57["cbmcWave57DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_w57)
        for sym in (
            "MUTANT_CENSUS_TWOWORD_DROP_SECOND",
            "MUTANT_CENSUS_TWOWORD_WRONG_HEAD",
            "MUTANT_GC_COPY_DROP_TAIL",
            "MUTANT_GC_COPY_SKIP_RELEASE_FORW",
            "MUTANT_KEY_REG2_LAST_WINS",
            "MUTANT_KEY_REG2_ACCEPT_NB3",
        ):
            self.assertIn(sym, cbmc_w57)
            self.assertIn(sym, blueprint)

        self.assertTrue(w57["zeroAbiBreak"])
        self.assertEqual(w57["publicHeaderChurn"], 0)
        self.assertEqual(w57["gscBootChurn"], 0)
        self.assertEqual(w57["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w57["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w57["lean4UnboundedNProof"]["warningCount"], 0)
        self.assertEqual(w57["lean4UnboundedNProof"]["theoremsProved"], 24)
        self.assertEqual(w57["lean4UnboundedNProof"]["cumulativeLean4Files"], 39)
        self.assertEqual(w57["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 882)
        self.assertEqual(w57["cbmcWave57DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w57["cbmcWave57DirectIncludeProductionPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w57["cbmcWave57DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w57["cbmcWave57DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w57["cbmcWave57DirectIncludeProductionPso"]["cumulativeCbmcModels"], 51)
        self.assertEqual(w57["cbmcWave57PsoMutants"]["killed"], 6)
        m = w57["twoWordCensusQuadCopyAndRegKey"]
        self.assertEqual(m["censusArrayInsnsAfter"], 495)
        self.assertEqual(m["censusArraySimdAfter"], 0)
        self.assertEqual(m["markCellsSlowInsnsAfter"], 896)
        self.assertEqual(m["markCellsSlowSimdAfter"], 12)
        self.assertEqual(m["markArraySlowInsnsAfter"], 979)
        self.assertEqual(m["markArraySlowSimdAfter"], 12)
        self.assertEqual(m["fastHandlerGetKeyRestInsnsAfter"], 268)
        self.assertEqual(m["fastHandlerGetKeyRestBlAfter"], 0)
        self.assertEqual(m["fastHandlerGetKeyRestSpAfter"], 3)
        self.assertEqual(m["fastHandlerGetKeyRestFrameBytesAfter"], 16)
        self.assertEqual(m["fastHandlerGetKeyRestSimdAfter"], 0)
        self.assertEqual(w57["losslessGscTUniv4CompilerModularization"]["tUniv4ObjDisasmDiffBytes"], 0)
        self.assertEqual(w57["losslessGscTUniv4CompilerModularization"]["tUniv4ObjDisasmLinesVerified"], 184396)
        self.assertEqual(w57["losslessGscTUniv4CompilerModularization"]["cumulativeModularizedLines"], 147227)
        self.assertEqual(w57["runtimeAsanUbsanQualification"]["passed"], 104)
        self.assertEqual(w57["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w57["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w57["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w57["runtimeTsanQualification"]["rawPassed"], 103)
        self.assertEqual(w57["runtimeTsanQualification"]["t6RerunPassed"], 5)
        self.assertEqual(w57["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertTrue(w57["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w57["runtimeTsanQualification"]["totalTsanWarnings"], 0)
        self.assertEqual(w57["unifiedMulticoreMatrixAndStress"]["officialMulticorePassed"], 100)
        self.assertEqual(w57["unifiedMulticoreMatrixAndStress"]["adversarialPassed"], 212)
        self.assertEqual(w57["unifiedMulticoreMatrixAndStress"]["stressPassed"], 310)
        self.assertEqual(w57["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 634)
        self.assertEqual(w57["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 126)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave58_steal_preflight_yield_key_rest_and_arm_x86_modularization(self) -> None:
        """Verify Wave 58 steal pre-flight gate, fast-relax yield guard, sentinel-eliminated get_key_rest, 2-stage GC prefetch, gsc/_arm.scm + gsc/_x86.scm modularization, and formal models."""
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org").read_text()

        conc_hdr = read_conc_primitives_tree()
        thr_ops = read_scm_with_fragments("vendor/gambit/lib/_thread/smp-thread-ops.scm")
        thr_tq = (ROOT / "vendor/gambit/lib/_thread/smp-time-and-queues.scm").read_text() + "".join(
            p.read_text() for p in sorted((ROOT / "vendor/gambit/lib/_thread/smp-time-and-queues").glob("*.scm"))
        )
        rest_hosts = (ROOT / "vendor/gambit/lib/_setup/rest-fast-hosts.inc").read_text()
        copy_res = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        copy_plan = (ROOT / "vendor/gambit/lib/_mem/copy-planning.inc").read_text()
        gsc_mk = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()
        arm_orch = (ROOT / "vendor/gambit/gsc/_arm.scm").read_text()
        x86_orch = (ROOT / "vendor/gambit/gsc/_x86.scm").read_text()

        self.assertIn("* 62. Wave 58:", blueprint)
        self.assertIn("Root Cause 36 (Wave 58 — Completed)", progress)
        self.assertIn("Root Cause 37 (Wave 59", progress)

        # Section 15 helpers in conc_primitives.h
        for sym in (
            "___CONC_STEAL_PREFLIGHT_SKIP",
            "___CONC_STEAL_PREFLIGHT_CLEAR_BIT",
            "___CONC_STEAL_PREFLIGHT_ATTEMPT",
            "___conc_steal_preflight",
            "___conc_yield_fast_relax_due",
            "___conc_key_rest_reg2_match_sentinel",
            "___conc_key_rest_pair_rem",
            "___conc_gc_prefetch_stage_valid",
        ):
            self.assertIn(sym, conc_hdr)

        # P1A/P1B: lock-free 3-way steal pre-flight + outlined stale-bit clearer + fast-relax yield + DRF runq_bit_active_
        for sym in (
            "##thread-yield-steal-clear-stale!",
            "___conc_steal_preflight(",
            "___conc_yield_fast_relax_due(",
        ):
            self.assertIn(sym, thr_ops)
        self.assertIn("___WORD_LOAD_RELAXED(&tps->mem.runq_bit_active_)", thr_tq)
        self.assertIn("___WORD_STORE_RELAXED(&tps->mem.runq_bit_active_, 1)", thr_tq)
        self.assertIn("___WORD_STORE_RELAXED(&tps->mem.runq_bit_active_, 0)", thr_tq)

        # P2: algebraic sentinel keyword matching & descending scan pointer
        self.assertIn("___conc_key_rest_reg2_match_sentinel(", rest_hosts)
        self.assertTrue(
            "while (scan - fp_cur >= 2)" in rest_hosts
            or "while (rem_stk >= 2)" in rest_hosts
        )

        # P3A: 2-stage read-only GC prefetch in mark_cells_slow & lookahead in census_array
        self.assertIn("___conc_gc_prefetch_stage_valid(", copy_res)
        self.assertIn("cells[7]", copy_res)
        self.assertTrue("cells[4]" in copy_res or "cells[11]" in copy_res)
        self.assertIn("___conc_gc_prefetch_stage_valid(", copy_plan)
        self.assertTrue("start[5]" in copy_plan or "start[9]" in copy_plan)

        # P4: lossless 0-byte-diff gsc/_arm.scm (2,084L) & gsc/_x86.scm (2,046L) modularization
        self.assertIn("ARM_SOURCES =", gsc_mk)
        self.assertIn("X86_SOURCES =", gsc_mk)
        self.assertIn("_arm.c: $(ARM_SOURCES)", gsc_mk)
        self.assertIn("_x86.c: $(X86_SOURCES)", gsc_mk)
        arm_frags = (
            "arch-operands-and-branches.scm",
            "shifts-and-alu.scm",
            "compare-move-and-mul.scm",
            "load-store.scm",
            "encoding-and-thumb.scm",
        )
        arm_lines = 0
        for frag in arm_frags:
            self.assertIn(f'(include "_arm/{frag}")', arm_orch)
            fp = ROOT / "vendor/gambit/gsc/_arm" / frag
            self.assertTrue(fp.is_file())
            arm_lines += len(fp.read_text().splitlines())
        arm_pre = len([ln for ln in arm_orch.splitlines() if '(include "_arm/' not in ln])
        self.assertEqual(arm_pre + arm_lines, 2084)

        x86_frags = (
            "arch-operands-and-listing.scm",
            "encoding-and-pseudo.scm",
            "alu-and-system.scm",
            "control-stack-and-shifts.scm",
            "unary-mul-and-extend.scm",
            "bitops-cmov-and-io.scm",
        )
        x86_lines = 0
        for frag in x86_frags:
            self.assertIn(f'(include "_x86/{frag}")', x86_orch)
            fp = ROOT / "vendor/gambit/gsc/_x86" / frag
            self.assertTrue(fp.is_file())
            x86_lines += len(fp.read_text().splitlines())
        x86_pre = len([ln for ln in x86_orch.splitlines() if '(include "_x86/' not in ln])
        self.assertEqual(x86_pre + x86_lines, 2046)

        # P3B: Lean 4 unbounded-N proof + direct-include CBMC PSO verification
        w58 = receipt["verificationResults"]["wave58StealPreflightYieldKeyRestAndArmX86Modularization"]
        lean_w58 = (ROOT / w58["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w58, re.M))
        for thm in (
            "steal_preflight_contended_skips",
            "steal_preflight_unlocked_nonempty_attempts",
            "steal_preflight_stale_bit_clears",
            "steal_preflight_clean_empty_skips",
            "steal_preflight_attempt_iff",
            "steal_preflight_clear_bit_iff",
            "steal_preflight_no_local_lock_unless_attempt",
            "steal_preflight_clear_bit_lock_savings",
            "clear_bit_under_lock_no_lost_enqueue",
            "yield_fast_relax_disjoint_peer_poll",
            "yield_fast_relax_exact_equivalence",
            "yield_relax_iters_bounds",
            "yield_fast_relax_density_in_block",
            "reg2_sentinel_match_exact",
            "reg2_sentinel_nbkey1_never_slot1",
            "pair_rem_bounded",
            "pair_rem_step",
            "pair_rem_matches_legacy_fnk",
            "pair_rem_exhausted",
            "gc_prefetch_index_in_bounds",
            "gc_prefetch_two_stage_monotonic",
            "arm_split_line_conservation",
            "x86_split_line_conservation",
            "wave58_cumulative_modularized_lines",
        ):
            self.assertRegex(lean_w58, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w58 = (ROOT / w58["cbmcWave58DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_w58)
        for sym in (
            "MUTANT_CLEAR_WITHOUT_RECHECK",
            "MUTANT_IGNORE_CONTENDED_LOCK",
            "MUTANT_FAST_RELAX_ON_STRIDE8",
            "MUTANT_WRONG_KW1_SENTINEL",
            "MUTANT_OFF_BY_ONE_PAIR_REM",
            "MUTANT_PREFETCH_OOB_BOUND",
        ):
            self.assertIn(sym, cbmc_w58)
            self.assertIn(sym, blueprint)

        self.assertTrue(w58["zeroAbiBreak"])
        self.assertEqual(w58["publicHeaderChurn"], 0)
        self.assertEqual(w58["gscBootChurn"], 0)
        self.assertEqual(w58["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w58["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w58["lean4UnboundedNProof"]["warningCount"], 0)
        self.assertEqual(w58["lean4UnboundedNProof"]["theoremsProved"], 24)
        self.assertEqual(w58["lean4UnboundedNProof"]["cumulativeLean4Files"], 40)
        self.assertEqual(w58["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 906)
        self.assertEqual(w58["cbmcWave58DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w58["cbmcWave58DirectIncludeProductionPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w58["cbmcWave58DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w58["cbmcWave58DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w58["cbmcWave58DirectIncludeProductionPso"]["cumulativeCbmcModels"], 52)
        self.assertEqual(w58["cbmcWave58DirectIncludeProductionPso"]["backCompatWave45To57Passed"], 13)
        self.assertEqual(w58["cbmcWave58PsoMutants"]["killed"], 6)

        m = w58["stealPreflightYieldKeyRestAndGcPrefetch"]
        self.assertEqual(m["threadYieldSpAfter"], 4)
        self.assertEqual(m["threadYieldFrameBytesAfter"], 32)
        self.assertEqual(m["threadYieldBlAfter"], 0)
        self.assertEqual(m["threadYieldStealClearStaleInsns"], 125)
        self.assertEqual(m["fastHandlerGetKeyRestInsnsAfter"], 268)
        self.assertEqual(m["fastHandlerGetKeyRestSpAfter"], 3)
        self.assertEqual(m["fastHandlerGetKeyRestCcmpX12After"], 0)
        self.assertEqual(m["markCellsSlowInsnsAfter"], 889)
        self.assertEqual(m["markCellsSlowSpAfter"], 202)
        self.assertEqual(m["markCellsSlowPrfmAfter"], 2)
        self.assertEqual(m["markCellsSlowPstlAfter"], 0)
        self.assertEqual(m["censusArrayInsnsAfter"], 495)

        mod = w58["losslessGscArmAndX86CompilerModularization"]
        self.assertEqual(mod["armOriginalLines"], 2084)
        self.assertEqual(mod["armObjDisasmDiffBytes"], 0)
        self.assertEqual(mod["armObjDisasmLinesVerified"], 54586)
        self.assertEqual(mod["x86OriginalLines"], 2046)
        self.assertEqual(mod["x86ObjDisasmDiffBytes"], 0)
        self.assertEqual(mod["x86ObjDisasmLinesVerified"], 93303)
        self.assertEqual(mod["combinedDisasmLinesVerified"], 147889)
        self.assertEqual(mod["cumulativeModularizedLines"], 151357)

        self.assertEqual(w58["unifiedMulticoreMatrixAndStress"]["officialMulticorePassed"], 100)
        self.assertEqual(w58["unifiedMulticoreMatrixAndStress"]["adversarialPassed"], 216)
        self.assertEqual(w58["unifiedMulticoreMatrixAndStress"]["stressPassed"], 320)
        self.assertEqual(w58["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 60)
        self.assertEqual(w58["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 648)
        self.assertEqual(w58["runtimeAsanUbsanQualification"]["passed"], 106)
        self.assertEqual(w58["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w58["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w58["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w58["runtimeTsanQualification"]["rawPassed"], 104)
        self.assertEqual(w58["runtimeTsanQualification"]["wave58FixedRerunP4Passed"], 5)
        self.assertEqual(w58["runtimeTsanQualification"]["wave58FixedRerunP8Passed"], 5)
        self.assertEqual(w58["runtimeTsanQualification"]["t6RerunPassed"], 4)
        self.assertEqual(w58["runtimeTsanQualification"]["t6RerunTotal"], 5)
        self.assertEqual(w58["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertTrue(w58["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w58["runtimeTsanQualification"]["runtimeTsanWarnings"], 0)
        self.assertEqual(w58["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 128)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave59_convoy_yield_zero_push_key_rest_and_cpu_backends_modularization(self) -> None:
        receipt = json.loads(RECEIPT_PATH.read_text())
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org").read_text()

        conc_hdr = read_conc_primitives_tree()
        thr_ops = read_scm_with_fragments("vendor/gambit/lib/_thread/smp-thread-ops.scm")
        rest_hosts = (ROOT / "vendor/gambit/lib/_setup/rest-fast-hosts.inc").read_text()
        copy_res = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        gsc_mk = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()
        bx86_orch = (ROOT / "vendor/gambit/gsc/_t-cpu-backend-x86.scm").read_text()
        am_orch = (ROOT / "vendor/gambit/gsc/_t-cpu-abstract-machine.scm").read_text()
        src_orch = (ROOT / "vendor/gambit/gsc/_source.scm").read_text()

        self.assertIn("* 63. Wave 59:", blueprint)
        self.assertIn("Root Cause 37 (Wave 59 — Completed)", progress)
        self.assertIn("Root Cause 38 (Wave 60", progress)

        # Section 16 helpers in conc_primitives.h
        for sym in (
            "___conc_local_switch_decision",
            "___conc_yield_local_switch_os_hint",
            "___conc_yield_adapt_threshold",
            "___conc_key_rest_zeropush_eligible",
            "___conc_key_rest_zeropush_stk_words",
        ):
            self.assertIn(sym, conc_hdr)

        # P1A/P1B: convoy-breaking zero-alloc local-switch OS hint + AIMD threshold feedback
        for sym in (
            "___conc_yield_local_switch_os_hint(",
            "___conc_yield_adapt_threshold",
            "___time_get_monotonic_ns",
        ):
            self.assertIn(sym, thr_ops)

        # P2: register-direct zero-push get_key_rest
        self.assertTrue(
            "___conc_key_rest_zeropush_eligible(" in rest_hosts
            or "___conc_key_rest_dispatch_mode(" in rest_hosts
        )
        self.assertIn("build_tail3_zp:", rest_hosts)

        # P3A: narrowed zero-SIMD gc_mark_rollover_chunk_cold
        self.assertIn("gc_mark_rollover_chunk_cold", copy_res)
        self.assertTrue(
            "afs.dest_base" in copy_res
            or "___conc_afs_meta_dest_off(afs.meta)" in copy_res
        )

        # P4: lossless 0-byte-diff gsc/{_t-cpu-backend-x86, _t-cpu-abstract-machine, _source}.scm modularization
        for mk_sym in (
            "T_CPU_BACKEND_X86_SOURCES =",
            "T_CPU_ABSTRACT_MACHINE_SOURCES =",
            "SOURCE_SOURCES =",
            "_t-cpu-backend-x86.c: $(T_CPU_BACKEND_X86_SOURCES)",
            "_t-cpu-abstract-machine.c: $(T_CPU_ABSTRACT_MACHINE_SOURCES)",
            "_source.c: $(SOURCE_SOURCES)",
        ):
            self.assertIn(mk_sym, gsc_mk)

        def check_split(orch_text: str, subdir: str, frags: tuple[str, ...], expected_total: int) -> None:
            frag_lines = 0
            for frag in frags:
                self.assertIn(f'(include "{subdir}/{frag}")', orch_text)
                fp = ROOT / "vendor/gambit/gsc" / subdir / frag
                self.assertTrue(fp.is_file())
                frag_lines += len(fp.read_text().splitlines())
            pre_lines = len([ln for ln in orch_text.splitlines() if f'(include "{subdir}/' not in ln])
            self.assertEqual(pre_lines + frag_lines, expected_total)

        check_split(
            bx86_orch,
            "_t-cpu-backend-x86",
            (
                "targets-and-abi.scm",
                "type-and-arith-prims.scm",
                "bitwise-and-shift-prims.scm",
                "alloc-fields-and-table.scm",
            ),
            1866,
        )
        check_split(
            am_orch,
            "_t-cpu-abstract-machine",
            (
                "registers-and-frames.scm",
                "operands-and-moves.scm",
                "calls-and-entry.scm",
                "gvm-proc-and-labels.scm",
                "jumps-closures-and-fields.scm",
            ),
            1663,
        )
        check_split(
            src_orch,
            "_source",
            (
                "source-objects-and-locat.scm",
                "include-and-char-tables.scm",
                "reader-errors-and-numbers.scm",
                "strings-and-delimiters.scm",
                "readtable-and-dispatch.scm",
            ),
            1640,
        )

        # P3B: Lean 4 unbounded-N proof + direct-include CBMC PSO verification
        w59 = receipt["verificationResults"]["wave59ConvoyYieldZeroPushKeyRestAndCpuBackendsModularization"]
        lean_w59 = (ROOT / w59["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w59, re.M))
        for thm in (
            "local_switch_alloc_progress_resets",
            "local_switch_eff_thr_floor",
            "local_switch_triggers_and_resets",
            "local_switch_next_streak_bounded",
            "local_switch_below_thr_increments",
            "local_switch_fires_at_exact_period",
            "yield_max_thr_bounds",
            "yield_adapt_thr_in_bounds",
            "yield_adapt_thr_oversubscribed_pinned",
            "yield_adapt_thr_preemption_nonincreasing",
            "yield_adapt_thr_quiet_nondecreasing",
            "yield_adapt_thr_deadband_stable",
            "yield_adapt_thr_three_step_convergence",
            "zeropush_word_partition",
            "zeropush_even_k_pair_decomposition",
            "zeropush_odd_k_pair_decomposition",
            "zeropush_straddle_pair_exact",
            "zeropush_reg_pairs_exact",
            "zeropush_fp_delta_matches_push_pop",
            "narrow_rollover_preserves_invariant_fields",
            "t_cpu_backend_x86_line_conservation",
            "t_cpu_abstract_machine_line_conservation",
            "source_line_conservation",
            "wave59_cumulative_modularized_lines",
        ):
            self.assertRegex(lean_w59, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w59 = (ROOT / w59["cbmcWave59DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_w59)
        for sym in (
            "MUTANT_LOCAL_SWITCH_YIELD_UNDER_LOCK",
            "MUTANT_LOCAL_SWITCH_IGNORE_ALLOC",
            "MUTANT_AIMD_DROP_MIN_FLOOR",
            "MUTANT_AIMD_BREAK_DEADBAND",
            "MUTANT_ZEROPUSH_WRONG_STRADDLE",
            "MUTANT_ZEROPUSH_BAD_FP_DELTA",
        ):
            self.assertIn(sym, cbmc_w59)
            self.assertIn(sym, blueprint)

        self.assertTrue(w59["zeroAbiBreak"])
        self.assertEqual(w59["publicHeaderChurn"], 0)
        self.assertEqual(w59["gscBootChurn"], 0)
        self.assertEqual(w59["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w59["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w59["lean4UnboundedNProof"]["warningCount"], 0)
        self.assertEqual(w59["lean4UnboundedNProof"]["theoremsProved"], 24)
        self.assertEqual(w59["lean4UnboundedNProof"]["cumulativeLean4Files"], 41)
        self.assertEqual(w59["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 930)
        self.assertEqual(w59["cbmcWave59DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w59["cbmcWave59DirectIncludeProductionPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w59["cbmcWave59DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w59["cbmcWave59DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w59["cbmcWave59DirectIncludeProductionPso"]["cumulativeCbmcModels"], 53)
        self.assertEqual(w59["cbmcWave59DirectIncludeProductionPso"]["backCompatWave45To58Passed"], 14)
        self.assertEqual(w59["cbmcWave59PsoMutants"]["killed"], 6)

        m = w59["convoyYieldZeroPushKeyRestAndNarrowRollover"]
        self.assertEqual(m["threadYieldInsnsAfter"], 241)
        self.assertEqual(m["threadYieldBlAfter"], 0)
        self.assertEqual(m["threadYieldSpAfter"], 4)
        self.assertEqual(m["threadYieldLocalSwitchInsnsAfter"], 582)
        self.assertEqual(m["threadYieldLocalSwitchSpAfter"], 37)
        self.assertEqual(m["threadYieldOsHintInsnsAfter"], 103)
        self.assertEqual(m["fastHandlerGetKeyRestInsnsAfter"], 349)
        self.assertEqual(m["fastHandlerGetKeyRestBlAfter"], 0)
        self.assertEqual(m["fastHandlerGetKeyRestSpAfter"], 3)
        self.assertEqual(m["markCellsSlowInsnsAfter"], 862)
        self.assertEqual(m["markCellsSlowSpAfter"], 176)
        self.assertEqual(m["markCellsSlowSimdAfter"], 0)
        self.assertEqual(m["markArraySlowInsnsAfter"], 960)
        self.assertEqual(m["markArraySlowSpAfter"], 226)
        self.assertEqual(m["markArraySlowSimdAfter"], 0)

        mod = w59["losslessGscCpuBackendsAndSourceModularization"]
        self.assertEqual(mod["tCpuBackendX86OriginalLines"], 1866)
        self.assertEqual(mod["tCpuBackendX86ObjDisasmDiffBytes"], 0)
        self.assertEqual(mod["tCpuBackendX86ObjDisasmLinesVerified"], 132187)
        self.assertEqual(mod["tCpuAbstractMachineOriginalLines"], 1663)
        self.assertEqual(mod["tCpuAbstractMachineObjDisasmDiffBytes"], 0)
        self.assertEqual(mod["tCpuAbstractMachineObjDisasmLinesVerified"], 81539)
        self.assertEqual(mod["sourceOriginalLines"], 1640)
        self.assertEqual(mod["sourceObjDisasmDiffBytes"], 0)
        self.assertEqual(mod["sourceObjDisasmLinesVerified"], 38666)
        self.assertEqual(mod["combinedAddedLines"], 5169)
        self.assertEqual(mod["combinedDisasmLinesVerified"], 252392)
        self.assertEqual(mod["cumulativeModularizedLines"], 156526)

        self.assertEqual(w59["unifiedMulticoreMatrixAndStress"]["officialMulticorePassed"], 100)
        self.assertEqual(w59["unifiedMulticoreMatrixAndStress"]["adversarialPassed"], 220)
        self.assertEqual(w59["unifiedMulticoreMatrixAndStress"]["stressPassed"], 330)
        self.assertEqual(w59["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 62)
        self.assertEqual(w59["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 662)
        self.assertEqual(w59["runtimeAsanUbsanQualification"]["passed"], 108)
        self.assertEqual(w59["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w59["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w59["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w59["runtimeTsanQualification"]["passed"], 108)
        self.assertEqual(w59["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertTrue(w59["runtimeTsanQualification"]["c8P4Passed"])
        self.assertTrue(w59["runtimeTsanQualification"]["t6P4PassedFirstTry"])
        self.assertEqual(w59["runtimeTsanQualification"]["runtimeTsanWarnings"], 0)
        self.assertEqual(w59["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 130)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave60_adaptive_barrier_spin_restrict_gc_copy_and_gsc_backends_modularization(self) -> None:
        receipt = json.loads(RECEIPT_PATH.read_text())
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org").read_text()

        conc_hdr = read_conc_primitives_tree()
        sync_ops = (ROOT / "vendor/gambit/lib/_setup/sync-ops.inc").read_text()
        coll_rnd = (ROOT / "vendor/gambit/lib/_mem/collection-round.inc").read_text()
        copy_res = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        obj_scan = (ROOT / "vendor/gambit/lib/_mem/object-scanning.inc").read_text()
        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        gsc_mk = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()

        self.assertIn("* 64. Wave 60:", blueprint)
        self.assertIn("Root Cause 38 (Wave 60 — Completed)", progress)
        self.assertIn("Root Cause 39 (Wave 61", progress)

        # Section 17 helpers in conc_primitives.h
        for sym in (
            "___CONC_RESTRICT",
            "___conc_sync_spin_budget",
            "___conc_barrier_adapt_on_park",
            "___conc_barrier_recover_on_clean",
            "___conc_gc_copy_prefetch_valid",
            "___conc_scan_span_prefetch_valid",
            "___conc_ws_retry_max_attempts_adaptive",
        ):
            self.assertIn(sym, conc_hdr)

        # P1: live preemption-aware STW barrier & GC tail-wait spin budgets + outlined park cold path
        for sym in (
            "___conc_sync_spin_budget(",
            "___conc_barrier_adapt_on_park",
            "___conc_barrier_recover_on_clean(",
            "barrier_noop_park_cold",
        ):
            self.assertIn(sym, sync_ops)
        self.assertTrue(
            "___conc_sync_spin_budget(2048u, 256u, np, host_cpus, yield_thr)" in coll_rnd
            or "___conc_sync_spin_budget(2048u, 256u, np, host_cpus, barrier_thr)" in coll_rnd
        )

        # P2: restricted-alias double-ldp copy + zero-spill large copy + span prefetch + TSan DRF fix
        self.assertIn("gc_copy_quads_prefetch_large", copy_res)
        self.assertIn("___CONC_RESTRICT dst", copy_res)
        self.assertIn("___conc_gc_copy_prefetch_valid(", copy_res)
        self.assertIn("___conc_scan_span_prefetch_valid(", obj_scan)
        self.assertIn("___WORD_LOAD_RELAXED(&base[___STILL_MARK])", obj_scan)

        # P3A: preemption-aware ws_steal_retry_slow
        self.assertIn("___conc_ws_retry_max_attempts_adaptive(", conc_scm)

        # P4: lossless 0-byte-diff 5-module native-compiler split
        for mk_sym in (
            "HOST_SOURCES =",
            "ASM_SOURCES =",
            "T_CPU_BACKEND_ARM_SOURCES =",
            "T_CPU_BACKEND_RISCV_SOURCES =",
            "RISCV_SOURCES =",
            "_host.c: $(HOST_SOURCES)",
            "_asm.c: $(ASM_SOURCES)",
            "_t-cpu-backend-arm.c: $(T_CPU_BACKEND_ARM_SOURCES)",
            "_t-cpu-backend-riscv.c: $(T_CPU_BACKEND_RISCV_SOURCES)",
            "_riscv.c: $(RISCV_SOURCES)",
        ):
            self.assertIn(mk_sym, gsc_mk)

        def check_split(subdir: str, frags: tuple[str, ...], expected_total: int) -> None:
            orch = (ROOT / "vendor/gambit/gsc" / f"{subdir}.scm").read_text()
            frag_lines = 0
            for frag in frags:
                self.assertIn(f'(include "{subdir}/{frag}")', orch)
                fp = ROOT / "vendor/gambit/gsc" / subdir / frag
                self.assertTrue(fp.is_file())
                frag_lines += len(fp.read_text().splitlines())
            pre_lines = len([ln for ln in orch.splitlines() if f'(include "{subdir}/' not in ln])
            self.assertEqual(pre_lines + frag_lines, expected_total)

        check_split("_host", ("r4rs-compat-reference.scm", "keywords-and-symbols.scm", "chars-and-platform-ops.scm"), 1236)
        check_split("_asm", ("code-block-and-listing.scm", "origins-and-fixups.scm", "assembly-and-u8vector.scm"), 897)
        check_split("_t-cpu-backend-arm", ("target-and-moves.scm", "arith-and-logic-instrs.scm", "primitives-and-table.scm"), 877)
        check_split("_t-cpu-backend-riscv", ("target-and-moves.scm", "arith-and-logic-instrs.scm", "primitives-and-table.scm"), 772)
        check_split("_riscv", ("arch-operands-and-alu.scm", "jumps-and-branches.scm", "loads-stores-and-encoding.scm"), 747)

        # P3B: Lean 4 unbounded-N proof + direct-include CBMC PSO verification
        w60 = receipt["verificationResults"]["wave60AdaptiveBarrierSpinRestrictGcCopyAndGscBackendsModularization"]
        lean_w60 = (ROOT / w60["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w60, re.M))
        for thm in (
            "sync_spin_budget_quiet_dedicated",
            "sync_spin_budget_oversub_returns_lo",
            "sync_spin_budget_heavy_preemption_returns_lo",
            "sync_spin_budget_zero_host_cpus_safe",
            "sync_spin_budget_in_bounds",
            "sync_spin_budget_monotone_in_yield_thr",
            "sync_spin_budget_concrete_8x_reduction",
            "sync_spin_budget_concrete_16x_msg_reduction",
            "barrier_adapt_on_park_in_bounds",
            "barrier_adapt_on_park_nonincreasing",
            "barrier_adapt_on_park_short_wait_stable",
            "barrier_adapt_on_park_three_step_drop",
            "barrier_recover_on_clean_in_bounds",
            "barrier_recover_on_clean_quiet_fixed_point",
            "barrier_recover_on_clean_oversub_pinned",
            "barrier_recover_on_clean_fourteen_steps_to_256",
            "gc_copy_prefetch_in_bounds",
            "gc_copy_quad_tail_exact",
            "gc_copy_from_to_disjoint",
            "ws_retry_adaptive_preserves_calm",
            "ws_retry_adaptive_caps_preempted",
            "host_and_asm_line_conservation",
            "arm_and_riscv_backends_line_conservation",
            "wave60_cumulative_modularized_lines",
        ):
            self.assertRegex(lean_w60, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w60 = (ROOT / w60["cbmcWave60DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_w60)
        for sym in (
            "MUTANT_BARRIER_DROP_WAITER_BIT",
            "MUTANT_SPIN_BUDGET_IGNORE_PREEMPT",
            "MUTANT_BARRIER_ADAPT_DROP_FLOOR",
            "MUTANT_BARRIER_RECOVER_EXCEED_MAX",
            "MUTANT_GC_COPY_PREFETCH_OFF_BY_ONE",
            "MUTANT_WS_RETRY_IGNORE_PREEMPT",
        ):
            self.assertIn(sym, cbmc_w60)
            self.assertIn(sym, blueprint)

        self.assertTrue(w60["zeroAbiBreak"])
        self.assertEqual(w60["publicHeaderChurn"], 0)
        self.assertEqual(w60["gscBootChurn"], 0)
        self.assertEqual(w60["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w60["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w60["lean4UnboundedNProof"]["warningCount"], 0)
        self.assertEqual(w60["lean4UnboundedNProof"]["theoremsProved"], 24)
        self.assertEqual(w60["lean4UnboundedNProof"]["cumulativeLean4Files"], 42)
        self.assertEqual(w60["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 954)
        self.assertEqual(w60["cbmcWave60DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w60["cbmcWave60DirectIncludeProductionPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w60["cbmcWave60DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w60["cbmcWave60DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w60["cbmcWave60DirectIncludeProductionPso"]["cumulativeCbmcModels"], 54)
        self.assertEqual(w60["cbmcWave60DirectIncludeProductionPso"]["backCompatWave45To59Passed"], 15)
        self.assertEqual(w60["cbmcWave60PsoMutants"]["killed"], 6)

        m = w60["adaptiveBarrierRestrictCopyAndWsRetry"]
        self.assertEqual(m["barrierSyncNoopInsnsAfter"], 89)
        self.assertEqual(m["barrierSyncNoopBlAfter"], 1)
        self.assertEqual(m["barrierSyncNoopSpAfter"], 5)
        self.assertEqual(m["barrierNoopParkColdInsns"], 62)
        self.assertEqual(m["barrierSyncOpExSpAfter"], 87)
        self.assertEqual(m["markCellsSlowInsnsAfter"], 863)
        self.assertEqual(m["markCellsSlowSimdAfter"], 0)
        self.assertEqual(m["markArraySlowInsnsAfter"], 960)
        self.assertEqual(m["markArraySlowSpAfter"], 200)
        self.assertEqual(m["markArraySlowSimdAfter"], 0)
        self.assertEqual(m["gcCopyQuadsPrefetchLargeInsns"], 40)
        self.assertEqual(m["gcCopyQuadsPrefetchLargeSp"], 0)
        self.assertEqual(m["gcCopyQuadsPrefetchLargeBl"], 0)
        self.assertEqual(m["scanCompleteHeapChunkSpAfter"], 138)
        self.assertEqual(m["wsStealRetrySlowInsnsAfter"], 103)
        self.assertEqual(m["wsStealRetrySlowSpAfter"], 0)

        mod = w60["losslessGscFiveModuleModularization"]
        self.assertEqual(mod["combinedAddedLines"], 4529)
        self.assertEqual(mod["combinedDisasmLinesVerified"], 229386)
        self.assertEqual(mod["allObjDisasmDiffBytes"], 0)
        self.assertEqual(mod["cumulativeModularizedLines"], 161055)

        self.assertEqual(w60["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 676)
        self.assertEqual(w60["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 64)
        self.assertEqual(w60["runtimeAsanUbsanQualification"]["passed"], 110)
        self.assertEqual(w60["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w60["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w60["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w60["runtimeTsanQualification"]["rawPassed"], 109)
        self.assertEqual(w60["runtimeTsanQualification"]["rawTotal"], 110)
        self.assertEqual(w60["runtimeTsanQualification"]["wave31PostDrfFixRerunPassed"], 10)
        self.assertEqual(w60["runtimeTsanQualification"]["wave31PostDrfFixRerunTotal"], 10)
        self.assertEqual(w60["runtimeTsanQualification"]["postDrfFixTsanWarnings"], 0)
        self.assertTrue(w60["runtimeTsanQualification"]["t6P4PassedFirstTry"])
        self.assertTrue(w60["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w60["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 132)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave61_yield_relax_barrier_hyst_scan_mru_and_final_gsc500_modularization(self) -> None:
        receipt = json.loads(RECEIPT_PATH.read_text())
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org").read_text()

        conc_hdr = read_conc_primitives_tree()
        sync_ops = (ROOT / "vendor/gambit/lib/_setup/sync-ops.inc").read_text()
        thr_ops = read_scm_with_fragments("vendor/gambit/lib/_thread/smp-thread-ops.scm")
        copy_res = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        obj_scan = (ROOT / "vendor/gambit/lib/_mem/object-scanning.inc").read_text()
        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        gsc_mk = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()
        rvg_py = (ROOT / "benchmarks/rust-smp/compare_rust_vs_gambit.py").read_text()

        self.assertIn("* 65. Wave 61:", blueprint)
        self.assertIn("Root Cause 39 (Wave 61 — Completed)", progress)
        self.assertIn("Root Cause 40 (Wave 62", progress)

        # Section 18 helpers in conc_primitives.h
        for sym in (
            "___conc_barrier_adapt_on_park_hyst",
            "___conc_yield_relax_iters_adaptive",
            "___conc_ws_retry_backoff_spins_adaptive",
            "___conc_gc_copy_small_class",
            "___conc_scan_quad_reenter",
        ):
            self.assertIn(sym, conc_hdr)

        # P1: single-waiter two-tier barrier park hysteresis + adaptive yield relax
        self.assertIn("is_first_waiter", sync_ops)
        self.assertIn("___conc_barrier_adapt_on_park_", sync_ops)
        self.assertIn("___conc_yield_relax_iters_", thr_ops)

        # P2: AAPCS64 by-value scan_mskip_pair return + quad skip re-entry + small copy classifier
        self.assertIn("scan_mskip_pair", obj_scan)
        self.assertIn("___conc_scan_quad_reenter(", obj_scan)
        self.assertIn("___conc_gc_copy_small_class(", copy_res)

        # P3A: adaptive Chase-Lev backoff cap + interleaved AB/BA Rust vs Gambit runner
        self.assertTrue(
            "___conc_ws_retry_backoff_spins_" in conc_scm
            or "___conc_ws_steal_retry_spins_unified(" in conc_scm
            or "___conc_ws_steal_retry_spins_premax(" in conc_scm
        )
        self.assertIn("--interleaved", rvg_py)
        self.assertIn("run_interleaved_ab_ba", rvg_py)

        # P4: final 5 >500L pure top-level native-compiled gsc/ modules
        for mk_sym in (
            "GSCLIB_SOURCES =",
            "BACK_SOURCES =",
            "T_CPU_PRIMITIVES_SOURCES =",
            "PARMS_SOURCES =",
            "T_C_3_SOURCES =",
            "_gsclib.c: $(GSCLIB_SOURCES)",
            "_back.c: $(BACK_SOURCES)",
            "_t-cpu-primitives.c: $(T_CPU_PRIMITIVES_SOURCES)",
            "_parms.c: $(PARMS_SOURCES)",
            "_t-c-3.c: $(T_C_3_SOURCES)",
        ):
            self.assertIn(mk_sym, gsc_mk)

        def check_split(subdir: str, frags: tuple[str, ...], expected_total: int) -> None:
            orch = (ROOT / "vendor/gambit/gsc" / f"{subdir}.scm").read_text()
            frag_lines = 0
            for frag in frags:
                self.assertIn(f'(include "{subdir}/{frag}")', orch)
                fp = ROOT / "vendor/gambit/gsc" / subdir / frag
                self.assertTrue(fp.is_file())
                frag_lines += len(fp.read_text().splitlines())
            pre_lines = len([ln for ln in orch.splitlines() if f'(include "{subdir}/' not in ln])
            self.assertEqual(pre_lines + frag_lines, expected_total)

        check_split("_gsclib", ("options-and-compile-target.scm", "compile-file-and-module.scm", "link-and-build-exec.scm"), 750)
        check_split("_back", ("target-record-and-accessors.scm", "target-registry-and-select.scm", "target-state-and-dispatch.scm"), 715)
        check_split("_t-cpu-primitives", ("prim-obj-and-boolean-return.scm", "cond-return-and-foldl.scm", "boolean-fold-and-opnds.scm"), 665)
        check_split("_parms", ("core-and-c-symbols.scm", "scheme-to-c-notation.scm", "version-and-c-config.scm"), 605)
        check_split("_t-c-3", ("numeric-and-float-encoding.scm", "object-type-and-subtype.scm", "tags-and-target-layout.scm"), 555)

        # P3B: Lean 4 unbounded-N proof + direct-include CBMC PSO verification
        w61 = receipt["verificationResults"]["wave61YieldRelaxBarrierHystScanMruAndFinalGsc500Modularization"]
        lean_w61 = (ROOT / w61["lean4UnboundedNProof"]["model"]).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_w61, re.M))
        for thm in (
            "barrier_hyst_follower_noop",
            "barrier_hyst_in_bounds_first",
            "barrier_hyst_nonincreasing_clamped",
            "barrier_hyst_skew_below_150us_stable",
            "barrier_hyst_moderate_gentle_decay_256",
            "barrier_hyst_severe_halves_256",
            "barrier_hyst_monotone_in_wait_dt",
            "barrier_hyst_oversub_pinned_32",
            "barrier_hyst_single_waiter_blocks_n_follower_cascade",
            "barrier_hyst_severe_three_steps_to_floor",
            "yield_relax_adaptive_calm_preserved",
            "yield_relax_adaptive_preempted_unit",
            "yield_relax_adaptive_4x_reduction_high_streak",
            "yield_relax_adaptive_in_bounds",
            "ws_backoff_adaptive_calm_preserved",
            "ws_backoff_adaptive_preempted_capped_4",
            "gc_copy_small_class_exact_small",
            "gc_copy_small_class_large_is_five",
            "gc_copy_small_class_exhaustive",
            "scan_quad_reenter_in_bounds",
            "scan_quad_reenter_pointer_rejected",
            "gsclib_and_back_line_conservation",
            "cpu_prims_parms_tc3_line_conservation",
            "wave61_cumulative_modularized_lines",
        ):
            self.assertRegex(lean_w61, rf"\btheorem\s+{re.escape(thm)}\b")
            self.assertIn(thm, blueprint)

        cbmc_w61 = (ROOT / w61["cbmcWave61DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_w61)
        for sym in (
            "MUTANT_BARRIER_FOLLOWER_ALSO_ADAPTS",
            "MUTANT_BARRIER_HYST_DROP_FLOOR",
            "MUTANT_BARRIER_SHORT_SKEW_DECAYS",
            "MUTANT_YIELD_RELAX_IGNORE_PREEMPT",
            "MUTANT_WS_BACKOFF_IGNORE_PREEMPT",
            "MUTANT_SCAN_QUAD_REENTER_OVERFLOW",
        ):
            self.assertIn(sym, cbmc_w61)
            self.assertIn(sym, blueprint)

        self.assertTrue(w61["zeroAbiBreak"])
        self.assertEqual(w61["publicHeaderChurn"], 0)
        self.assertEqual(w61["gscBootChurn"], 0)
        self.assertEqual(w61["lean4UnboundedNProof"]["status"], "PASS")
        self.assertEqual(w61["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w61["lean4UnboundedNProof"]["warningCount"], 0)
        self.assertEqual(w61["lean4UnboundedNProof"]["theoremsProved"], 24)
        self.assertEqual(w61["lean4UnboundedNProof"]["cumulativeLean4Files"], 43)
        self.assertEqual(w61["lean4UnboundedNProof"]["cumulativeLean4Theorems"], 978)
        self.assertEqual(w61["cbmcWave61DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w61["cbmcWave61DirectIncludeProductionPso"]["safeSweepsTotal"], 12)
        self.assertEqual(w61["cbmcWave61DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w61["cbmcWave61DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w61["cbmcWave61DirectIncludeProductionPso"]["cumulativeCbmcModels"], 55)
        self.assertEqual(w61["cbmcWave61DirectIncludeProductionPso"]["backCompatWave45To60Passed"], 16)
        self.assertEqual(w61["cbmcWave61PsoMutants"]["killed"], 6)

        m = w61["yieldRelaxBarrierHystScanMruAndWsBackoff"]
        self.assertEqual(m["barrierSyncNoopInsnsAfter"], 89)
        self.assertEqual(m["barrierSyncNoopBlAfter"], 1)
        self.assertEqual(m["barrierSyncNoopSpAfter"], 5)
        self.assertEqual(m["barrierNoopParkColdInsnsAfter"], 77)
        self.assertEqual(m["threadYieldInsnsAfter"], 245)
        self.assertEqual(m["threadYieldBlAfter"], 0)
        self.assertEqual(m["threadYieldSpAfter"], 4)
        self.assertEqual(m["scanCompleteHeapChunkSpAfter"], 127)
        self.assertEqual(m["scanCompleteHeapChunkSimdAfter"], 0)
        self.assertEqual(m["scanFlushPendingCellsInsnsAfter"], 47)
        self.assertEqual(m["scanFlushPendingCellsBlAfter"], 2)
        self.assertEqual(m["markCellsSlowInsnsAfter"], 864)
        self.assertEqual(m["markCellsSlowSpAfter"], 174)
        self.assertEqual(m["markCellsSlowSimdAfter"], 0)
        self.assertEqual(m["wsStealRetrySlowInsnsAfter"], 112)
        self.assertEqual(m["wsStealRetrySlowBlAfter"], 0)

        mod = w61["losslessFinalGsc500FiveModuleModularization"]
        self.assertEqual(mod["combinedAddedLines"], 3290)
        self.assertEqual(mod["combinedDisasmBodyLinesVerified"], 115774)
        self.assertEqual(mod["combinedDisasmFullLinesVerified"], 115779)
        self.assertEqual(mod["allObjDisasmDiffBytes"], 0)
        self.assertEqual(mod["cumulativeModularizedLines"], 164345)

        self.assertEqual(w61["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 690)
        self.assertEqual(w61["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 66)
        self.assertEqual(w61["runtimeAsanUbsanQualification"]["passed"], 112)
        self.assertEqual(w61["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w61["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w61["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w61["runtimeTsanQualification"]["passed"], 112)
        self.assertEqual(w61["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w61["runtimeTsanQualification"]["runtimeTsanWarnings"], 0)
        self.assertTrue(w61["runtimeTsanQualification"]["t6P4PassedFirstTry"])
        self.assertTrue(w61["runtimeTsanQualification"]["wave31PassedFirstTryZeroWarnings"])
        self.assertTrue(w61["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w61["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)
        self.assertEqual(w61["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5"]["mode"], "interleaved-ab-ba")
        self.assertEqual(w61["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5"]["gambitOutrightWins"], 5)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 134)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave62_dual_sensor_packing_balanced_ws_backoff_and_gsc_tail_modularization(self) -> None:
        receipt = json.loads(RECEIPT_PATH.read_text())
        w62 = receipt["verificationResults"][
            "wave62DualSensorPackingBalancedWsBackoffAndGscTailModularization"
        ]
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (
            ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        ).read_text()
        conc_hdr = read_conc_primitives_tree()
        sync_ops = (ROOT / "vendor/gambit/lib/_setup/sync-ops.inc").read_text()
        rt_opts = (ROOT / "vendor/gambit/lib/_setup/runtime-options.inc").read_text()
        mem_life = (ROOT / "vendor/gambit/lib/_mem/memory-lifecycle.inc").read_text()
        coll_rnd = (ROOT / "vendor/gambit/lib/_mem/collection-round.inc").read_text()
        copy_res = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        thr_ops = read_scm_with_fragments("vendor/gambit/lib/_thread/smp-thread-ops.scm")
        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        gsc_mk = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()

        self.assertIn("* 66. Wave 62:", blueprint)
        self.assertIn("Root Cause 40 (Wave 62 — Completed)", progress)
        self.assertIn("Root Cause 41 (Wave 63", progress)

        # Section 19 helpers in conc_primitives.h
        for sym in (
            "___conc_pack_dual_thr",
            "___conc_unpack_yield_thr",
            "___conc_unpack_barrier_thr",
            "___conc_replace_yield_thr",
            "___conc_replace_barrier_thr",
            "___conc_barrier_adapt_on_park_v2",
            "___conc_yield_relax_iters_dual",
            "___conc_ws_retry_backoff_spins_balanced",
            "___conc_lfq_lag_spin_limit",
        ):
            self.assertIn(sym, conc_hdr)

        # P1: dual-sensor packing across all runtime threshold sites + v2 barrier + dual yield relax
        self.assertIn("___conc_pack_dual_thr(", mem_life)
        self.assertIn("___conc_pack_dual_thr(", rt_opts)
        self.assertIn("___conc_unpack_barrier_thr(", coll_rnd)
        self.assertIn("___conc_unpack_barrier_thr(", sync_ops)
        self.assertIn("___conc_replace_barrier_thr(", sync_ops)
        self.assertIn("___conc_barrier_adapt_on_park_v2(", sync_ops)
        self.assertIn("___conc_unpack_yield_thr(", thr_ops)
        self.assertIn("___conc_replace_yield_thr(", thr_ops)
        self.assertIn("___conc_yield_relax_iters_dual(", thr_ops)

        # P2: balanced Chase-Lev backoff cap (16) + LFQ cold lag spin limit + flat small copy
        self.assertIn("___conc_unpack_yield_thr(", conc_scm)
        self.assertTrue(
            "___conc_ws_retry_backoff_spins_" in conc_scm
            or "___conc_ws_steal_retry_spins_unified(" in conc_scm
            or "___conc_ws_steal_retry_spins_premax(" in conc_scm
        )
        self.assertTrue(
            "___conc_lfq_lag_spin_limit(" in conc_scm
            or "___conc_lfq_lag_spin_limit_tiered(" in conc_scm
        )
        self.assertIn("___conc_gc_copy_small_class(", copy_res)

        # P4: final 5 tail native-compiled gsc/ modules (>=188L) + makefile.in wiring
        for mk_sym in (
            "UTILS_SOURCES =",
            "ENV_SOURCES =",
            "T_CPU_OBJECT_DESC_SOURCES =",
            "CODEGEN_SOURCES =",
            "T_CPU_SOURCES =",
            "_utils.c: $(UTILS_SOURCES)",
            "_env.c: $(ENV_SOURCES)",
            "_t-cpu-object-desc.c: $(T_CPU_OBJECT_DESC_SOURCES)",
            "_codegen.c: $(CODEGEN_SOURCES)",
            "_t-cpu.c: $(T_CPU_SOURCES)",
        ):
            self.assertIn(mk_sym, gsc_mk)

        for mod, frags in (
            (
                "_utils",
                (
                    "list-and-stretchable-vector.scm",
                    "vector-and-graph-utils.scm",
                    "topological-sort-and-varsets.scm",
                    "varset-ops-and-encoding.scm",
                ),
            ),
            (
                "_env",
                (
                    "var-and-namespace-lookup.scm",
                    "namespace-and-decl-ops.scm",
                    "name-predicates-and-decls.scm",
                ),
            ),
            (
                "_t-cpu-object-desc",
                (
                    "tags-and-header-layout.scm",
                    "ref-and-primitive-descs.scm",
                    "subtyped-object-descs.scm",
                ),
            ),
            (
                "_codegen",
                (
                    "context-and-accessors.scm",
                    "labels-and-encoding.scm",
                    "fixups-and-object-table.scm",
                ),
            ),
            (
                "_t-cpu",
                (
                    "target-config-and-make.scm",
                    "cpu-dump-and-emit.scm",
                ),
            ),
        ):
            coord = (ROOT / "vendor/gambit/gsc" / f"{mod}.scm").read_text()
            for fn in frags:
                self.assertTrue((ROOT / "vendor/gambit/gsc" / mod / fn).is_file())
                self.assertIn(f'(include "{mod}/{fn}")', coord)

        # Lean 4 model (24 public theorems -> 1,002 cumulative milestone)
        lean_path = ROOT / w62["lean4UnboundedNProof"]["model"]
        lean_txt = lean_path.read_text()
        self.assertEqual(w62["lean4UnboundedNProof"]["publicTheorems"], 24)
        self.assertEqual(w62["lean4UnboundedNProof"]["cumulativeLeanFiles"], 44)
        self.assertEqual(w62["lean4UnboundedNProof"]["cumulativeLeanTheorems"], 1002)
        self.assertEqual(w62["lean4UnboundedNProof"]["sorryCount"], 0)
        for thm in (
            "dual_thr_pack_unpack_yield",
            "dual_thr_pack_unpack_barrier",
            "dual_thr_legacy_unshifted_compat",
            "dual_thr_zero_defaults_256",
            "dual_thr_replace_yield_preserves_barrier",
            "dual_thr_replace_barrier_preserves_yield",
            "dual_thr_replace_yield_sets_yield",
            "dual_thr_replace_barrier_sets_barrier",
            "barrier_v2_follower_noop",
            "barrier_v2_in_bounds_first",
            "barrier_v2_skew_below_75us_stable",
            "barrier_v2_moderate_75_250_decay_256",
            "barrier_v2_severe_250_halves_256",
            "barrier_v2_oversub_pinned_32",
            "barrier_v2_monotone_in_dt",
            "yield_relax_dual_bounds",
            "yield_relax_dual_preempt_is_one",
            "yield_relax_dual_calm_high_streak_halves_w61",
            "yield_relax_dual_monotone_streak",
            "ws_backoff_balanced_calm_preserved",
            "ws_backoff_balanced_preempt_capped_16",
            "ws_backoff_balanced_bounded_by_base",
            "lfq_lag_spin_limit_exact",
            "gsc_tail_split_cumulative_lines",
        ):
            self.assertIn(f"theorem {thm}", lean_txt)
            self.assertIn(thm, blueprint)

        # CBMC PSO model (12/12 SAFE, 6/6 KILLED RC=10, Wave 45..61 17/17 back-compat)
        cbmc_path = ROOT / w62["cbmcWave62DirectIncludeProductionPso"]["model"]
        cbmc_txt = cbmc_path.read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_txt)
        for mut in (
            "MUTANT_DUAL_RAW_STORE_CLOBBERS_PEER",
            "MUTANT_DUAL_UNPACK_LEGACY_ZERO_BARRIER",
            "MUTANT_BARRIER_V2_FOLLOWER_ADAPTS",
            "MUTANT_BARRIER_V2_SHORT_SKEW_DECAYS",
            "MUTANT_YIELD_RELAX_DUAL_STILL_FOUR",
            "MUTANT_WS_OR_LFQ_IGNORE_PREEMPT",
        ):
            self.assertIn(mut, cbmc_txt)
            self.assertIn(mut, blueprint)

        self.assertTrue(w62["zeroAbiBreak"])
        self.assertEqual(w62["publicHeaderChurn"], 0)
        self.assertEqual(w62["gscBootChurn"], 0)
        self.assertEqual(w62["cbmcWave62DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w62["cbmcWave62DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w62["cbmcWave62DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w62["cbmcWave62DirectIncludeProductionPso"]["cumulativeCbmcModels"], 56)
        self.assertEqual(w62["cbmcWave62DirectIncludeProductionPso"]["backCompatWave45To61Passed"], 17)
        self.assertEqual(w62["cbmcWave62PsoMutants"]["killed"], 6)

        m = w62["dualSensorPackingAndBalancedBackoffCodegen"]
        self.assertEqual(m["barrierNoopParkColdInsnsAfter"], 91)
        self.assertEqual(m["barrierNoopParkColdBlAfter"], 4)
        self.assertEqual(m["barrierSyncNoopInsnsAfter"], 109)
        self.assertEqual(m["barrierSyncNoopBlAfter"], 1)
        self.assertEqual(m["threadYieldInsnsAfter"], 240)
        self.assertEqual(m["threadYieldBlAfter"], 0)
        self.assertEqual(m["markCellsSlowInsnsAfter"], 857)
        self.assertEqual(m["markArraySlowInsnsAfter"], 976)
        self.assertEqual(m["scanCompleteHeapChunkInsnsAfter"], 940)
        self.assertEqual(m["wsStealRetrySlowInsnsAfter"], 124)
        self.assertEqual(m["wsStealRetrySlowBlAfter"], 0)
        self.assertEqual(m["lfqTryDequeueInsnsAfter"], 259)
        self.assertEqual(m["lfqTryDequeueBlAfter"], 0)
        self.assertEqual(m["lfqTryDequeueSpMemAfter"], 0)

        mod = w62["losslessFinalGscTailFiveModuleModularization"]
        self.assertEqual(mod["combinedAddedLines"], 2483)
        self.assertEqual(mod["combinedDisasmBodyLinesVerified"], 74406)
        self.assertEqual(mod["combinedDisasmFullLinesVerified"], 74411)
        self.assertEqual(mod["allObjDisasmDiffBytes"], 0)
        self.assertEqual(mod["cumulativeModularizedLines"], 166828)

        self.assertEqual(w62["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 704)
        self.assertEqual(w62["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 68)
        self.assertEqual(w62["runtimeAsanUbsanQualification"]["passed"], 114)
        self.assertEqual(w62["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w62["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w62["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w62["runtimeTsanQualification"]["passed"], 114)
        self.assertEqual(w62["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w62["runtimeTsanQualification"]["runtimeTsanWarnings"], 0)
        self.assertTrue(w62["runtimeTsanQualification"]["c8P4Passed"])
        self.assertTrue(w62["runtimeTsanQualification"]["compiledSrfi230O1Tsan"])
        self.assertEqual(w62["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)
        self.assertEqual(w62["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5"]["gambitOutrightWins"], 4)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 136)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave63_census_drain_batch_rollover_pair_and_tuniv2_modularization(self) -> None:
        receipt = json.loads(RECEIPT_PATH.read_text())
        w63 = receipt["verificationResults"][
            "wave63CensusDrainBatchRolloverPairAndTUniv2Modularization"
        ]
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (
            ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        ).read_text()
        conc_hdr = read_conc_primitives_tree()
        copy_plan = (ROOT / "vendor/gambit/lib/_mem/copy-planning.inc").read_text()
        copy_res = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        thr_ops = read_scm_with_fragments("vendor/gambit/lib/_thread/smp-thread-ops.scm")
        gsc_mk = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()
        tuniv2_coord = (ROOT / "vendor/gambit/gsc/_t-univ-2.scm").read_text()

        self.assertIn("* 67. Wave 63:", blueprint)
        self.assertIn("Root Cause 41 (Wave 63 — Completed)", progress)
        self.assertIn("Root Cause 42 (Wave 64", progress)

        for sym in (
            "___conc_census_queue_prefetch_valid",
            "___conc_census_drain_dispatch",
            "___conc_census_batch_flush_needed",
            "___conc_census_drain_must_continue",
            "___conc_mark_prefetch_useful",
            "___conc_yield_adapt_threshold_severe",
        ):
            self.assertIn(sym, conc_hdr)

        for sym in (
            "___conc_census_drain_must_continue(",
            "___conc_census_queue_prefetch_valid(",
            "___conc_census_drain_dispatch(",
            "___conc_census_batch_flush_needed(",
        ):
            self.assertIn(sym, copy_plan)

        self.assertIn("gc_rollover_pair", copy_res)
        self.assertTrue(
            "___conc_mark_prefetch_useful(" in copy_res
            or "___conc_mark_dual_prefetch_kind_mru2(" in copy_res
        )
        self.assertTrue(
            "___conc_yield_adapt_threshold_severe(" in thr_ops
            or "___conc_yield_adapt_threshold_fast_recover(" in thr_ops
            or "___conc_yield_adapt_threshold_calm512(" in thr_ops
            or "___conc_yield_adapt_threshold_calm512_hyst(" in thr_ops
            or "___conc_yield_adapt_threshold_calm512_hyst2(" in thr_ops
        )

        self.assertIn("T_UNIV_2_SOURCES =", gsc_mk)
        self.assertIn("_t-univ-2.c: $(T_UNIV_2_SOURCES)", gsc_mk)
        for fn in (
            "macros-and-class-helpers.scm",
            "rtlib-features.scm",
            "old-rtlib-features.scm",
            "module-hooks-and-gen.scm",
        ):
            self.assertTrue((ROOT / "vendor/gambit/gsc/_t-univ-2" / fn).is_file())
            self.assertIn(f'(include "_t-univ-2/{fn}")', tuniv2_coord)

        lean_txt = (ROOT / w63["lean4UnboundedNProof"]["model"]).read_text()
        self.assertEqual(w63["lean4UnboundedNProof"]["publicTheorems"], 24)
        self.assertEqual(w63["lean4UnboundedNProof"]["cumulativeLeanFiles"], 45)
        self.assertEqual(w63["lean4UnboundedNProof"]["cumulativeLeanTheorems"], 1026)
        self.assertEqual(w63["lean4UnboundedNProof"]["sorryCount"], 0)
        for thm in (
            "census_q_prefetch_in_bounds",
            "census_q_prefetch_empty_false",
            "census_q_prefetch_boundary_false",
            "census_q_prefetch_monotone_count",
            "census_dispatch_leaf_zero",
            "census_dispatch_empty_zero",
            "census_dispatch_small_plain_one",
            "census_dispatch_large_plain_two",
            "census_dispatch_special_three",
            "census_dispatch_exhaustive",
            "census_batch_fits_after_flush",
            "census_batch_zero_no_flush",
            "census_batch_overflow_triggers_flush",
            "census_drain_incomplete_when_batch_nonempty",
            "census_drain_incomplete_when_queue_nonempty",
            "census_drain_stops_on_failure",
            "census_drain_done_implies_both_empty",
            "mark_prefetch_skips_inside_mature",
            "mark_prefetch_allows_zero_mskip",
            "mark_prefetch_allows_outside_mature",
            "yield_severe_in_bounds",
            "yield_severe_drops_32_to_16",
            "yield_severe_recovers_16_to_32",
            "tuniv2_split_cumulative_lines",
        ):
            self.assertIn(f"theorem {thm}", lean_txt)
            self.assertIn(thm, blueprint)

        cbmc_txt = (ROOT / w63["cbmcWave63DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_txt)
        for mut in (
            "MUTANT_CENSUS_PREFETCH_OFF_BY_ONE",
            "MUTANT_CENSUS_DISPATCH_WEAK_AS_PLAIN",
            "MUTANT_CENSUS_BATCH_NO_FLUSH_OVERFLOW",
            "MUTANT_CENSUS_DRAIN_DROP_TAIL_RECHECK",
            "MUTANT_MARK_PREFETCH_MATURE_NOT_SKIPPED",
            "MUTANT_YIELD_SEVERE_STUCK_AT_ZERO_OR_32",
        ):
            self.assertIn(mut, cbmc_txt)
            self.assertIn(mut, blueprint)

        self.assertTrue(w63["zeroAbiBreak"])
        self.assertEqual(w63["publicHeaderChurn"], 0)
        self.assertEqual(w63["gscBootChurn"], 0)
        self.assertEqual(w63["cbmcWave63DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w63["cbmcWave63DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w63["cbmcWave63DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w63["cbmcWave63DirectIncludeProductionPso"]["cumulativeCbmcModels"], 57)
        self.assertEqual(w63["cbmcWave63DirectIncludeProductionPso"]["backCompatWave45To62Passed"], 18)
        self.assertEqual(w63["cbmcWave63PsoMutants"]["killed"], 6)

        m = w63["censusDrainBatchAndRolloverPairCodegen"]
        self.assertEqual(m["gcMarkRolloverChunkColdInsnsBefore"], 30)
        self.assertEqual(m["gcMarkRolloverChunkColdInsnsAfter"], 10)
        self.assertEqual(m["gcMarkRolloverChunkColdSpMemAfter"], 2)
        self.assertEqual(m["censusArrayInsnsAfter"], 495)
        self.assertEqual(m["markCellsSlowInsnsAfter"], 880)
        self.assertEqual(m["markArraySlowInsnsAfter"], 985)
        self.assertEqual(m["threadYieldInsnsAfter"], 240)
        self.assertEqual(m["threadYieldBlAfter"], 0)

        mod = w63["losslessFinalTUniv2Modularization"]
        self.assertEqual(mod["origLines"], 6324)
        self.assertEqual(mod["disasmBodyLinesVerified"], 307265)
        self.assertEqual(mod["disasmFullLinesVerified"], 307266)
        self.assertEqual(mod["disasmDiffBytes"], 0)
        self.assertEqual(mod["cumulativeModularizedLines"], 173152)

        self.assertEqual(w63["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 718)
        self.assertEqual(w63["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 70)
        self.assertEqual(w63["runtimeAsanUbsanQualification"]["passed"], 116)
        self.assertEqual(w63["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w63["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w63["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w63["runtimeTsanQualification"]["passed"], 116)
        self.assertEqual(w63["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w63["runtimeTsanQualification"]["runtimeTsanWarnings"], 0)
        self.assertTrue(w63["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w63["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)
        self.assertEqual(w63["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5"]["gambitOutrightWins"], 5)
        self.assertAlmostEqual(
            w63["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5"]["gambitOverRustGeomean"],
            1.0426,
            places=4,
        )
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 138)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave64_census_bitmap_prefetch_chunk_ttas_ws_dual_cap_and_list_split(self) -> None:
        receipt = json.loads(RECEIPT_PATH.read_text())
        w64 = receipt["verificationResults"][
            "wave64CensusBitmapPrefetchChunkTtasWsDualCapAndListSplit"
        ]
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (
            ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        ).read_text()
        conc_hdr = read_conc_primitives_tree()
        copy_plan = (ROOT / "vendor/gambit/lib/_mem/copy-planning.inc").read_text()
        heap_sec = (ROOT / "vendor/gambit/lib/_mem/heap-sections.inc").read_text()
        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        lib_mk = (ROOT / "vendor/gambit/lib/makefile.in").read_text()
        list_mk = (ROOT / "vendor/gambit/lib/gambit/list/makefile").read_text()
        list_coord = (ROOT / "vendor/gambit/lib/gambit/list/list.scm").read_text()

        self.assertIn("* 68. Wave 64:", blueprint)
        self.assertIn("Root Cause 42 (Wave 64 — Completed)", progress)
        self.assertIn("Root Cause 43 (Wave 65", progress)

        for sym in (
            "___conc_census_bitmap_prefetch_valid",
            "___conc_census_bitmap_word_index",
            "___conc_census_drain_fast_arity",
            "___conc_chunk_trylock_eligible",
            "___conc_ws_retry_backoff_spins_dual",
        ):
            self.assertIn(sym, conc_hdr)

        for sym in (
            "___conc_census_bitmap_prefetch_valid(",
            "___conc_census_bitmap_word_index(",
            "___conc_census_drain_fast_arity",
        ):
            self.assertIn(sym, copy_plan)
        self.assertTrue(
            "c->queue[c->next + 16]" in copy_plan
            or "c->queue[c->next + 24]" in copy_plan
            or "c->queue[c->next + 32]" in copy_plan
        )

        self.assertIn("___conc_chunk_trylock_eligible(", heap_sec)
        self.assertTrue(
            "___conc_ws_retry_backoff_spins_dual(" in conc_scm
            or "___conc_ws_retry_backoff_spins_uniform(" in conc_scm
            or "___conc_ws_steal_retry_spins_unified(" in conc_scm
            or "___conc_ws_steal_retry_spins_premax(" in conc_scm
        )

        for fn in (
            "predicates-accessors-and-length.scm",
            "membership-assoc-and-copy.scm",
            "constructors-take-drop-and-append.scm",
            "concatenate-reverse-fold-and-any.scm",
            "every-filter-partition-and-sets.scm",
        ):
            self.assertTrue((ROOT / "vendor/gambit/lib/gambit/list/parts" / fn).is_file())
            self.assertIn(f'(##include "parts/{fn}")', list_coord)
            self.assertIn(f"gambit/list/parts/{fn}", lib_mk)
            self.assertIn(f"parts/{fn}", list_mk)

        lean_txt = (ROOT / w64["lean4UnboundedNProof"]["model"]).read_text()
        self.assertEqual(w64["lean4UnboundedNProof"]["publicTheorems"], 24)
        self.assertEqual(w64["lean4UnboundedNProof"]["cumulativeLeanFiles"], 46)
        self.assertEqual(w64["lean4UnboundedNProof"]["cumulativeLeanTheorems"], 1050)
        self.assertEqual(w64["lean4UnboundedNProof"]["sorryCount"], 0)
        for thm in (
            "census_bmp_pf_false_no_bits",
            "census_bmp_pf_in_bounds",
            "census_bmp_pf_outside_false",
            "census_bmp_pf_below_base_false",
            "census_bmp_word_idx_zero_spw",
            "census_bmp_word_idx_large_shift",
            "census_bmp_word_idx_64bit_msection",
            "census_bmp_word_idx_monotone",
            "census_drain_arity_pair",
            "census_drain_arity_triple",
            "census_drain_arity_other",
            "census_drain_arity_exhaustive",
            "chunk_trylock_empty_false",
            "chunk_trylock_busy_gate_false",
            "chunk_trylock_ready_true",
            "chunk_trylock_implies_both",
            "ws_dual_preempt_capped_16",
            "ws_dual_calm_capped_32",
            "ws_dual_bounded_by_base",
            "ws_dual_universal_cap_32",
            "ws_dual_monotone_base",
            "ws_dual_monotone_thr",
            "ws_dual_small_base_exact",
            "list_split_cumulative_lines",
        ):
            self.assertIn(f"theorem {thm}", lean_txt)
            self.assertIn(thm, blueprint)

        cbmc_txt = (ROOT / w64["cbmcWave64DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_txt)
        for mut in (
            "MUTANT_BMP_PF_IGNORE_NULL_BITS",
            "MUTANT_BMP_WORD_IDX_OOB_NO_DIV",
            "MUTANT_ARITY_MISCLASSIFY_FOUR",
            "MUTANT_CHUNK_TTAS_IGNORE_BUSY_GATE",
            "MUTANT_WS_DUAL_CALM_UNBOUNDED_131",
            "MUTANT_WS_DUAL_PREEMPT_ALLOW_32",
        ):
            self.assertIn(mut, cbmc_txt)
            self.assertIn(mut, blueprint)

        self.assertTrue(w64["zeroAbiBreak"])
        self.assertEqual(w64["publicHeaderChurn"], 0)
        self.assertEqual(w64["gscBootChurn"], 0)
        self.assertEqual(w64["cbmcWave64DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w64["cbmcWave64DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w64["cbmcWave64DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w64["cbmcWave64DirectIncludeProductionPso"]["cumulativeCbmcModels"], 58)
        self.assertEqual(w64["cbmcWave64DirectIncludeProductionPso"]["backCompatWave45To63Passed"], 19)
        self.assertEqual(w64["cbmcWave64PsoMutants"]["killed"], 6)

        m = w64["censusBitmapPrefetchChunkTtasAndWsDualCodegen"]
        self.assertEqual(m["censusArrayInsnsAfter"], 503)
        self.assertEqual(m["censusArrayPrfmAfter"], 2)
        self.assertEqual(m["censusArraySpMemAfter"], 99)
        self.assertEqual(m["planCopyRoundInsnsAfter"], 4436)
        self.assertEqual(m["takeHeapChunkInsnsAfter"], 447)
        self.assertEqual(m["takeHeapChunkSpMemAfter"], 63)
        self.assertEqual(m["wsStealRetrySlowInsnsBefore"], 124)
        self.assertEqual(m["wsStealRetrySlowInsnsAfter"], 114)
        self.assertEqual(m["wsStealRetrySlowBlAfter"], 0)

        mod = w64["losslessGambitListModularization"]
        self.assertEqual(mod["origLines"], 2766)
        self.assertEqual(mod["coordinatorLines"], 19)
        self.assertEqual(mod["fragmentCount"], 5)
        self.assertEqual(mod["disasmBodyLinesVerified"], 415555)
        self.assertEqual(mod["disasmFullLinesVerified"], 415556)
        self.assertEqual(mod["disasmDiffBytes"], 0)
        self.assertEqual(mod["cumulativeModularizedLines"], 175918)

        self.assertEqual(w64["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 732)
        self.assertEqual(w64["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 72)
        self.assertEqual(w64["runtimeAsanUbsanQualification"]["passed"], 118)
        self.assertEqual(w64["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w64["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w64["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w64["runtimeTsanQualification"]["passed"], 118)
        self.assertEqual(w64["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w64["runtimeTsanQualification"]["runtimeTsanWarnings"], 0)
        self.assertTrue(w64["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w64["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)
        rust = w64["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5"]
        self.assertEqual(rust["gambitOutrightWins"], 6)
        self.assertAlmostEqual(rust["gambitOverRustGeomean"], 1.3802, places=4)
        self.assertAlmostEqual(rust["eightWorkloadExclMpmcWsDagPairMedGeomean"], 0.9261, places=4)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 140)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave65_queue_store_prefetch_quad_arity_uniform_ws_backoff_and_generic_ports_split(self) -> None:
        receipt = json.loads(RECEIPT_PATH.read_text())
        w65 = receipt["verificationResults"][
            "wave65QueueStorePrefetchQuadArityUniformWsBackoffAndGenericPortsSplit"
        ]
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (
            ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        ).read_text()
        conc_hdr = read_conc_primitives_tree()
        copy_plan = (ROOT / "vendor/gambit/lib/_mem/copy-planning.inc").read_text()
        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        lib_mk = (ROOT / "vendor/gambit/lib/makefile.in").read_text()
        gp_coord = (ROOT / "vendor/gambit/lib/_io/generic-ports.scm").read_text()

        self.assertIn("* 69. Wave 65:", blueprint)
        self.assertIn("Root Cause 43 (Wave 65 — Completed)", progress)
        self.assertIn("Root Cause 44 (Wave 66", progress)

        for sym in (
            "___conc_census_queue_store_prefetch_valid",
            "___conc_census_drain_fast_arity_v2",
            "___conc_census_drain_quad_skip_valid",
            "___conc_ws_retry_backoff_max_shift",
            "___conc_ws_retry_backoff_spins_uniform",
        ):
            self.assertIn(sym, conc_hdr)

        for sym in (
            "___conc_census_drain_fast_arity_v2(",
            "___conc_census_drain_quad_skip_valid(",
        ):
            self.assertIn(sym, copy_plan)
        self.assertTrue(
            "___conc_census_queue_store_prefetch_valid(" in copy_plan
            or "___conc_census_queue_store_stride(" in copy_plan
        )
        self.assertTrue(
            "&q_buf[q_cnt + 32]" in copy_plan
            or "&q_buf[q_cnt + 64]" in copy_plan
            or "&q_buf[q_cnt + q_stride]" in copy_plan
        )

        self.assertTrue(
            "___conc_ws_retry_backoff_spins_uniform(" in conc_scm
            or "___conc_ws_steal_retry_spins_unified(" in conc_scm
            or "___conc_ws_steal_retry_spins_premax(" in conc_scm
        )

        for fn in (
            "object-ports-core.scm",
            "object-ports-wait-and-sub.scm",
            "char-ports-core.scm",
            "char-ports-strings-and-lines.scm",
            "byte-ports-input.scm",
            "byte-ports-output.scm",
        ):
            self.assertTrue((ROOT / "vendor/gambit/lib/_io/generic-ports" / fn).is_file())
            self.assertIn(f'(##include "generic-ports/{fn}")', gp_coord)
            self.assertIn(f"_io/generic-ports/{fn}", lib_mk)

        lean_txt = (ROOT / w65["lean4UnboundedNProof"]["model"]).read_text()
        self.assertEqual(w65["lean4UnboundedNProof"]["publicTheorems"], 24)
        self.assertEqual(w65["lean4UnboundedNProof"]["cumulativeLeanFiles"], 47)
        self.assertEqual(w65["lean4UnboundedNProof"]["cumulativeLeanTheorems"], 1074)
        self.assertEqual(w65["lean4UnboundedNProof"]["sorryCount"], 0)
        for thm in (
            "queue_store_pf_in_bounds",
            "queue_store_pf_unaligned_false",
            "queue_store_pf_boundary_exact_false",
            "queue_store_pf_full_false",
            "queue_store_pf_stride16_aligned",
            "queue_store_pf_monotone_cap",
            "drain_arity_v2_two",
            "drain_arity_v2_three",
            "drain_arity_v2_four",
            "drain_arity_v2_other_zero",
            "drain_arity_v2_extends_v1",
            "drain_quad_skip_in_bounds",
            "drain_quad_skip_short_false",
            "ws_max_shift_range",
            "ws_max_shift_monotone",
            "ws_eff_shift_bounds",
            "ws_uniform_lower_bound",
            "ws_uniform_severe_bound",
            "ws_uniform_moderate_bound",
            "ws_uniform_calm_bound",
            "ws_uniform_injective_no_pileup",
            "ws_uniform_surjective_range",
            "ws_uniform_matches_base_when_below_tier",
            "generic_ports_lossless_partition_sum",
        ):
            self.assertIn(f"theorem {thm}", lean_txt)
            self.assertIn(thm, blueprint)

        cbmc_txt = (ROOT / w65["cbmcWave65DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_txt)
        for mut in (
            "MUTANT_QSTORE_PF_OFF_BY_ONE",
            "MUTANT_QSTORE_PF_IGNORE_STRIDE",
            "MUTANT_ARITY_V2_DROP_FOUR",
            "MUTANT_QUAD_SKIP_ALLOW_THREE",
            "MUTANT_WS_UNIFORM_CLAMP_PILEUP",
            "MUTANT_WS_UNIFORM_SEVERE_ALLOW_35",
        ):
            self.assertIn(mut, cbmc_txt)
            self.assertIn(mut, blueprint)

        self.assertTrue(w65["zeroAbiBreak"])
        self.assertEqual(w65["publicHeaderChurn"], 0)
        self.assertEqual(w65["gscBootChurn"], 0)
        self.assertEqual(w65["cbmcWave65DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w65["cbmcWave65DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w65["cbmcWave65DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w65["cbmcWave65DirectIncludeProductionPso"]["cumulativeCbmcModels"], 59)
        self.assertEqual(w65["cbmcWave65DirectIncludeProductionPso"]["backCompatWave45To64Passed"], 20)
        self.assertEqual(w65["cbmcWave65PsoMutants"]["killed"], 6)

        m = w65["queueStorePrefetchQuadArityAndUniformWsCodegen"]
        self.assertEqual(m["censusArrayInsnsAfter"], 519)
        self.assertEqual(m["censusArrayPrfmAfter"], 3)
        self.assertEqual(m["censusArrayPstlAfter"], 1)
        self.assertEqual(m["planCopyRoundInsnsAfter"], 4486)
        self.assertEqual(m["wsStealRetrySlowInsnsAfter"], 118)
        self.assertEqual(m["wsStealRetrySlowBlAfter"], 0)
        self.assertEqual(m["wsDequeTryStealInsnsAfter"], 169)
        self.assertEqual(m["wsDequeTryStealBlAfter"], 0)

        mod = w65["losslessGenericPortsModularization"]
        self.assertEqual(mod["origLines"], 2711)
        self.assertEqual(mod["coordinatorLines"], 16)
        self.assertEqual(mod["fragmentCount"], 6)
        self.assertEqual(mod["disasmBodyLinesVerified"], 392106)
        self.assertEqual(mod["disasmFullLinesVerified"], 392107)
        self.assertEqual(mod["disasmDiffBytes"], 0)
        self.assertEqual(mod["cumulativeModularizedLines"], 178629)

        self.assertEqual(w65["unifiedMulticoreMatrixAndStress"]["initialOversubscribedPassed"], 748)
        self.assertEqual(w65["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 750)
        self.assertEqual(w65["unifiedMulticoreMatrixAndStress"]["multicorePassed"], 104)
        self.assertEqual(w65["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 74)
        self.assertEqual(w65["runtimeAsanUbsanQualification"]["passed"], 120)
        self.assertEqual(w65["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w65["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w65["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w65["runtimeTsanQualification"]["passed"], 120)
        self.assertEqual(w65["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w65["runtimeTsanQualification"]["runtimeTsanWarnings"], 0)
        self.assertTrue(w65["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w65["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)

        rust = w65["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5"]
        self.assertEqual(rust["gambitOutrightWins"], 6)
        self.assertAlmostEqual(rust["gambitOverRustPairedGeomean"], 0.9999, places=4)
        self.assertAlmostEqual(rust["gambitOverRustMedianGeomean"], 1.0092, places=4)
        self.assertAlmostEqual(rust["eightWorkloadExclMpmcWsDagPairGeoGeomean"], 0.7481, places=4)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 142)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave66_census_despill_stream_dual_drain_rest_fusion_quad_len_and_tty_split(self) -> None:
        receipt = json.loads(RECEIPT_PATH.read_text())
        w66 = receipt["verificationResults"][
            "wave66CensusDespillStreamDualDrainRestFusionQuadLenAndTtySplit"
        ]
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (
            ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        ).read_text()
        conc_hdr = read_conc_primitives_tree()
        copy_plan = (ROOT / "vendor/gambit/lib/_mem/copy-planning.inc").read_text()
        rest_hosts = (ROOT / "vendor/gambit/lib/_setup/rest-fast-hosts.inc").read_text()
        list_len = (
            ROOT / "vendor/gambit/lib/gambit/list/parts/predicates-accessors-and-length.scm"
        ).read_text()
        lib_mk = (ROOT / "vendor/gambit/lib/makefile.in").read_text()
        tty_coord = (ROOT / "vendor/gambit/lib/_io/tty-process-net.scm").read_text()

        self.assertIn("* 70. Wave 66:", blueprint)
        self.assertIn("Root Cause 44 (Wave 66 — Completed)", progress)
        self.assertIn("Root Cause 45 (Wave 67", progress)

        for sym in (
            "___conc_census_max_update_needed",
            "___conc_census_queue_slot_prefetch_valid",
            "___conc_rest_pow2_pair_in_range",
            "___conc_rest_heap_window_ok",
            "___conc_list_len_quad_step_valid",
        ):
            self.assertIn(sym, conc_hdr)

        for sym in (
            "___conc_census_max_update_needed(",
            "___conc_census_queue_slot_prefetch_valid(",
        ):
            self.assertIn(sym, copy_plan)
        self.assertTrue(
            "&q_buf[q_cnt + 64]" in copy_plan
            or "&q_buf[q_cnt + q_stride]" in copy_plan
        )
        self.assertTrue(
            "&c->queue[c->next + 48]" in copy_plan
            or "&c->queue[c->next + 64]" in copy_plan
        )
        self.assertTrue(
            "c->queue[c->next + 24]" in copy_plan
            or "c->queue[c->next + 32]" in copy_plan
        )

        self.assertTrue(
            "___conc_rest_pow2_pair_in_range(" in rest_hosts
            or "___conc_key_rest_dispatch_mode(" in rest_hosts
        )
        self.assertTrue(
            "___conc_rest_heap_window_ok(" in rest_hosts
            or "___conc_rest_heap_window_nonnull_ok(" in rest_hosts
        )

        self.assertTrue(
            "___conc_list_len_quad_step_valid(" in list_len
            or "___conc_list_len_tagged_step_ok(" in list_len
        )
        self.assertTrue(
            "___conc_list_len_fast_route(" in list_len
            or "___conc_list_len_tagged_fast_ok(" in list_len
        )

        for fn in (
            "tty-and-process-ports.scm",
            "net-info-and-tls.scm",
            "tcp-client-ports.scm",
            "tcp-server-ports.scm",
            "udp-ports.scm",
        ):
            self.assertTrue((ROOT / "vendor/gambit/lib/_io/tty-process-net" / fn).is_file())
            self.assertIn(f'(##include "tty-process-net/{fn}")', tty_coord)
            self.assertIn(f"_io/tty-process-net/{fn}", lib_mk)

        lean_txt = (ROOT / w66["lean4UnboundedNProof"]["model"]).read_text()
        self.assertEqual(w66["lean4UnboundedNProof"]["publicTheorems"], 24)
        self.assertEqual(w66["lean4UnboundedNProof"]["cumulativeLeanFiles"], 48)
        self.assertEqual(w66["lean4UnboundedNProof"]["cumulativeLeanTheorems"], 1098)
        self.assertEqual(w66["lean4UnboundedNProof"]["sorryCount"], 0)
        for thm in (
            "max_update_gt_true",
            "max_update_le_false",
            "max_update_preserves_monotone",
            "max_update_exact_eq",
            "slot_pf_in_bounds",
            "slot_pf_unaligned_false",
            "slot_pf_exact_boundary_false",
            "slot_pf_empty_false",
            "slot_pf_stride16_lead48",
            "pair_range_iff_pow2",
            "pair_range_oob_left_false",
            "pair_range_oob_right_false",
            "pair_range_zero_true",
            "heap_win_null_false",
            "heap_win_zero_need_false",
            "heap_win_implies_room",
            "heap_win_equiv_sub",
            "quad_step_in_bounds",
            "quad_step_at_limit_false",
            "quad_step_zero_64_true",
            "quad_step_60_64_true",
            "quad_step_61_64_false",
            "stream_lead64_aligned_in_bounds",
            "tty_process_net_five_part_sum",
        ):
            self.assertIn(f"theorem {thm}", lean_txt)
            self.assertIn(thm, blueprint)

        cbmc_txt = (ROOT / w66["cbmcWave66DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_txt)
        for mut in (
            "MUTANT_MAX_UPDATE_GE",
            "MUTANT_SLOT_PF_OFF_BY_ONE",
            "MUTANT_SLOT_PF_IGNORE_STRIDE",
            "MUTANT_PAIR_RANGE_IGNORE_B",
            "MUTANT_HEAP_WIN_ALLOW_ZERO_HP",
            "MUTANT_QUAD_LEN_ALLOW_61",
        ):
            self.assertIn(mut, cbmc_txt)
            self.assertIn(mut, blueprint)

        self.assertTrue(w66["zeroAbiBreak"])
        self.assertEqual(w66["publicHeaderChurn"], 0)
        self.assertEqual(w66["gscBootChurn"], 0)
        self.assertEqual(w66["cbmcWave66DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(w66["cbmcWave66DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0)
        self.assertTrue(w66["cbmcWave66DirectIncludeProductionPso"]["directIncludeProductionHeader"])
        self.assertEqual(w66["cbmcWave66DirectIncludeProductionPso"]["cumulativeCbmcModels"], 60)
        self.assertEqual(w66["cbmcWave66DirectIncludeProductionPso"]["backCompatWave45To65Passed"], 21)
        self.assertEqual(w66["cbmcWave66PsoMutants"]["killed"], 6)

        m = w66["codegenMetrics"]
        self.assertEqual(m["censusArrayInsnsAfter"], 529)
        self.assertEqual(m["censusArrayPstl1strmAfter"], 1)
        self.assertEqual(m["planCopyRoundInsnsAfter"], 4502)
        self.assertEqual(m["planCopyRoundPrfmAfter"], 2)
        self.assertEqual(m["fastHandlerGetKeyRestInsnsBefore"], 349)
        self.assertEqual(m["fastHandlerGetKeyRestInsnsAfter"], 332)
        self.assertEqual(m["fastHandlerGetRestInsnsAfter"], 296)
        self.assertEqual(m["lengthInsnsAfter"], 78)

        mod = w66["losslessTtyProcessNetModularization"]
        self.assertEqual(mod["origLines"], 2548)
        self.assertEqual(mod["coordinatorLines"], 15)
        self.assertEqual(mod["fragmentCount"], 5)
        self.assertEqual(mod["disasmBodyLinesVerified"], 392106)
        self.assertEqual(mod["disasmFullLinesVerified"], 392107)
        self.assertEqual(mod["disasmDiffBytes"], 0)
        self.assertEqual(mod["cumulativeModularizedLines"], 181177)

        self.assertEqual(w66["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 764)
        self.assertEqual(w66["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 76)
        self.assertEqual(w66["runtimeAsanUbsanQualification"]["passed"], 122)
        self.assertEqual(w66["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w66["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w66["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w66["runtimeTsanQualification"]["passed"], 122)
        self.assertEqual(w66["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w66["runtimeTsanQualification"]["runtimeTsanWarnings"], 0)
        self.assertTrue(w66["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w66["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)

        lbo15 = w66["benchmarksAndFlamegraphs"]["lbo15Pair16Rows"]
        self.assertAlmostEqual(lbo15["wallGeomean"], 1.0037, places=4)
        self.assertAlmostEqual(lbo15["gcGeomean"], 1.0175, places=4)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 144)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave67_census_peak_collapse_still_outline_unaligned_net_rest_gate_and_repl_split(
        self,
    ) -> None:
        receipt = json.loads(RECEIPT_PATH.read_text())
        w67 = receipt["verificationResults"][
            "wave67CensusPeakCollapseStillOutlineUnalignedNetRestGateAndReplSplit"
        ]
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (
            ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        ).read_text()
        conc_hdr = read_conc_primitives_tree()
        os_setup = (ROOT / "vendor/gambit/lib/os_setup.c").read_text()
        net_inc = (
            ROOT / "vendor/gambit/lib/_os_setup/network-host-and-services.inc"
        ).read_text()
        copy_plan = (ROOT / "vendor/gambit/lib/_mem/copy-planning.inc").read_text()
        rest_hosts = (ROOT / "vendor/gambit/lib/_setup/rest-fast-hosts.inc").read_text()
        lib_mk = (ROOT / "vendor/gambit/lib/makefile.in").read_text()
        repl_coord = (ROOT / "vendor/gambit/lib/_repl/loop-core.scm").read_text()

        self.assertIn("* 71. Wave 67:", blueprint)
        self.assertIn("Root Cause 45 (Wave 67 — Completed)", progress)
        self.assertIn("Root Cause 46 (Wave 68", progress)

        for sym in (
            "___conc_census_fast_peak_init",
            "___conc_census_peak_fast_skip",
            "___conc_census_still_action",
            "___conc_unaligned_ptr_elem_offset_valid",
            "___conc_rest_tail3_fast_eligible",
        ):
            self.assertIn(sym, conc_hdr)

        self.assertIn("___os_load_unaligned_cptr", os_setup)
        self.assertIn("___conc_unaligned_ptr_elem_offset_valid(", os_setup)
        for pat in (
            "___os_load_unaligned_cptr (he->h_aliases",
            "___os_load_unaligned_cptr (he->h_addr_list",
            "___os_load_unaligned_cptr (se->s_aliases",
            "___os_load_unaligned_cptr (pe->p_aliases",
            "ia_aligned",
            "ia6_aligned",
        ):
            self.assertIn(pat, net_inc)

        for sym in (
            "census_record_still_cold",
            "census_update_peaks_cold",
            "___conc_census_still_action(",
            "___conc_census_fast_peak_init(",
            "___conc_census_peak_fast_skip(",
        ):
            self.assertIn(sym, copy_plan)

        self.assertTrue(
            "___conc_rest_tail3_fast_eligible(" in rest_hosts
            or "___conc_rest_tail3_fast_eligible_tight(" in rest_hosts
        )
        self.assertIn("___conc_rest_direct_mode(", rest_hosts)

        for fn in (
            "repl-state-and-commands.scm",
            "repl-dispatch-and-eval.scm",
            "exception-display-and-backtrace.scm",
            "value-format-and-debug-io.scm",
        ):
            self.assertTrue((ROOT / "vendor/gambit/lib/_repl/loop-core" / fn).is_file())
            self.assertIn(f'(##include "loop-core/{fn}")', repl_coord)
            self.assertIn(f"_repl/loop-core/{fn}", lib_mk)

        lean_txt = (ROOT / w67["lean4UnboundedNProof"]["model"]).read_text()
        self.assertEqual(w67["lean4UnboundedNProof"]["publicTheorems"], 24)
        self.assertEqual(w67["lean4UnboundedNProof"]["cumulativeLeanFiles"], 49)
        self.assertEqual(w67["lean4UnboundedNProof"]["cumulativeLeanTheorems"], 1122)
        self.assertEqual(w67["lean4UnboundedNProof"]["sorryCount"], 0)
        for thm in (
            "fast_peak_le_all_three",
            "peak_skip_implies_all_three",
            "peak_skip_above_limit_false",
            "peak_skip_above_small_max_false",
            "peak_skip_above_largest_false",
            "peak_skip_zero_always_true",
            "still_action_minor_old_skip",
            "still_action_marked_skip",
            "still_action_leaf_mark_only",
            "still_action_ptr_enqueue",
            "still_action_range",
            "unaligned_elem_zero_size_false",
            "unaligned_elem_small_buf_false",
            "unaligned_elem_in_bounds",
            "unaligned_elem_zero_idx_ok",
            "unaligned_elem_ptr8_boundary",
            "unaligned_elem_monotone_buf",
            "rest_tail3_zero_np_false",
            "rest_tail3_zero_mar_false",
            "rest_tail3_short_rest_false",
            "rest_tail3_implies_bounds",
            "rest_tail3_iff_direct",
            "rest_tail3_rsum_example",
            "repl_loop_core_four_part_sum",
        ):
            self.assertIn(f"theorem {thm}", lean_txt)
            self.assertIn(thm, blueprint)

        cbmc_txt = (ROOT / w67["cbmcWave67DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_txt)
        for mut in (
            "MUTANT_PEAK_INIT_IGNORE_LARGEST",
            "MUTANT_PEAK_INIT_IGNORE_LIMIT",
            "MUTANT_STILL_ENQUEUE_MINOR_OLD",
            "MUTANT_UNALIGNED_OFF_BY_ONE",
            "MUTANT_UNALIGNED_ALLOW_ZERO_SIZE",
            "MUTANT_TAIL3_ALLOW_TWO",
        ):
            self.assertIn(mut, cbmc_txt)
            self.assertIn(mut, blueprint)

        self.assertTrue(w67["zeroAbiBreak"])
        self.assertEqual(w67["publicHeaderChurn"], 0)
        self.assertEqual(w67["gscBootChurn"], 0)
        self.assertEqual(w67["cbmcWave67DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(
            w67["cbmcWave67DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0
        )
        self.assertTrue(
            w67["cbmcWave67DirectIncludeProductionPso"]["directIncludeProductionHeader"]
        )
        self.assertEqual(w67["cbmcWave67DirectIncludeProductionPso"]["cumulativeCbmcModels"], 61)
        self.assertEqual(
            w67["cbmcWave67DirectIncludeProductionPso"]["backCompatWave45To66Passed"], 22
        )
        self.assertEqual(w67["cbmcWave67PsoMutants"]["killed"], 6)

        m = w67["codegenMetrics"]
        self.assertEqual(m["censusArrayInsnsBefore"], 529)
        self.assertEqual(m["censusArrayInsnsAfter"], 495)
        self.assertEqual(m["censusArraySpMemBefore"], 104)
        self.assertEqual(m["censusArraySpMemAfter"], 91)
        self.assertEqual(m["censusRecordStillColdInsns"], 51)
        self.assertEqual(m["planCopyRoundInsnsAfter"], 4502)
        self.assertEqual(m["fastHandlerGetRestInsnsAfter"], 296)
        self.assertEqual(m["fastHandlerGetKeyRestInsnsAfter"], 335)

        mod = w67["losslessReplLoopCoreModularization"]
        self.assertEqual(mod["origLines"], 1926)
        self.assertEqual(mod["origBytes"], 73656)
        self.assertEqual(mod["coordinatorLines"], 14)
        self.assertEqual(mod["fragmentCount"], 4)
        self.assertEqual(mod["disasmBodyLinesVerified"], 147797)
        self.assertEqual(mod["disasmFullLinesVerified"], 147798)
        self.assertEqual(mod["disasmDiffBytes"], 0)
        self.assertEqual(mod["cumulativeModularizedLines"], 183103)

        self.assertEqual(w67["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 778)
        self.assertEqual(w67["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 78)
        self.assertEqual(w67["runtimeAsanUbsanQualification"]["passed"], 124)
        self.assertEqual(w67["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w67["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w67["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w67["runtimeTsanQualification"]["passed"], 124)
        self.assertEqual(w67["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w67["runtimeTsanQualification"]["runtimeTsanWarnings"], 0)
        self.assertTrue(w67["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w67["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)

        rust = w67["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5"]
        self.assertEqual(rust["gambitOutrightWins"], 6)
        self.assertAlmostEqual(rust["gambitOverRustMedianGeomean"], 1.2075, places=4)
        self.assertAlmostEqual(rust["eightWorkloadExclMpmcWsDagMedianGeomean"], 0.8505, places=4)
        self.assertAlmostEqual(rust["restAllocMedianRatio"], 0.9236, places=4)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 146)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave68_mark_write_intent_arena_line_cross_census_hot_first_and_reader_split(
        self,
    ) -> None:
        receipt = json.loads(RECEIPT_PATH.read_text())
        w68 = receipt["verificationResults"][
            "wave68MarkWriteIntentArenaLineCrossCensusHotFirstAndReaderSplit"
        ]
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (
            ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        ).read_text()
        conc_hdr = read_conc_primitives_tree()
        copy_res = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        copy_plan = (ROOT / "vendor/gambit/lib/_mem/copy-planning.inc").read_text()
        lib_mk = (ROOT / "vendor/gambit/lib/makefile.in").read_text()
        reader_coord = (ROOT / "vendor/gambit/lib/_io/reader.scm").read_text()

        self.assertIn("* 72. Wave 68:", blueprint)
        self.assertIn("Root Cause 46 (Wave 68 — Completed)", progress)
        self.assertIn("Root Cause 47 (Wave 69", progress)

        for sym in (
            "___conc_mark_prefetch_write_intent",
            "___conc_mark_dual_prefetch_kind",
            "___conc_gc_arena_store_prefetch_valid",
            "___conc_census_header_type_action",
            "___conc_census_bitmap_prefetch_rw",
        ):
            self.assertIn(sym, conc_hdr)

        for sym in (
            "___conc_mark_dual_prefetch_kind(",
            "cells[11]",
            "cells[7]",
        ):
            self.assertIn(sym, copy_res)
        self.assertTrue(
            "___conc_mark_prefetch_write_intent(" in copy_res
            or "___conc_mark_tail_child_prefetch_kind_mru2(" in copy_res
        )
        self.assertTrue(
            "___conc_gc_arena_store_prefetch_valid(" in copy_res
            or "___conc_gc_arena_store_prefetch_offset(" in copy_res
        )

        for sym in (
            "___conc_census_header_type_action(",
            "___conc_census_bitmap_prefetch_rw(",
            "start[9]",
            "batch[128]",
        ):
            self.assertIn(sym, copy_plan)

        for fn in (
            "readenv-and-datum-core.scm",
            "lists-vectors-and-escapes.scm",
            "strings-symbols-and-sharp-basic.scm",
            "sharp-numeric-labels-and-six-entry.scm",
            "six-tokens-and-expr-parser.scm",
            "six-stmt-and-compound-parser.scm",
            "six-lexer-and-entry.scm",
            "readtable-setup.scm",
        ):
            self.assertTrue((ROOT / "vendor/gambit/lib/_io/reader" / fn).is_file())
            self.assertIn(f'(##include "reader/{fn}")', reader_coord)
            self.assertIn(f"_io/reader/{fn}", lib_mk)

        lean_txt = (ROOT / w68["lean4UnboundedNProof"]["model"]).read_text()
        self.assertEqual(w68["lean4UnboundedNProof"]["publicTheorems"], 24)
        self.assertEqual(w68["lean4UnboundedNProof"]["cumulativeLeanFiles"], 50)
        self.assertEqual(w68["lean4UnboundedNProof"]["cumulativeLeanTheorems"], 1146)
        self.assertEqual(w68["lean4UnboundedNProof"]["sorryCount"], 0)
        for thm in (
            "write_intent_zero_census_false",
            "write_intent_zero_half_false",
            "write_intent_in_range_true",
            "write_intent_at_boundary_false",
            "dual_prefetch_zero_hdr_skip",
            "dual_prefetch_mature_dominates_write",
            "dual_prefetch_evac_write_intent",
            "dual_prefetch_outside_census_readonly",
            "dual_prefetch_range",
            "arena_pf_bad_shift_low_false",
            "arena_pf_bad_shift_high_false",
            "arena_pf_non_advancing_false",
            "arena_pf_same_line_false",
            "arena_pf_in_bounds",
            "arena_pf_cross_128_fires",
            "arena_pf_within_128_silent",
            "arena_pf_exact_limit_ok",
            "arena_pf_past_limit_false",
            "census_hdr_movable_first",
            "census_hdr_perm_skip",
            "census_hdr_still_cold",
            "census_hdr_unknown_fail",
            "bitmap_pf_rw_exclusive_iff",
            "reader_eight_part_lossless_sum",
        ):
            self.assertIn(f"theorem {thm}", lean_txt)
            self.assertIn(thm, blueprint)

        cbmc_txt = (ROOT / w68["cbmcWave68DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_txt)
        for mut in (
            "MUTANT_WRITE_INTENT_IGNORE_ZERO_CENSUS",
            "MUTANT_PREFETCH_WRITE_BEFORE_MSKIP",
            "MUTANT_ARENA_PF_SAME_LINE_SPAM",
            "MUTANT_ARENA_PF_OFF_BY_ONE_LIMIT",
            "MUTANT_CENSUS_HDR_SWAP_PERM_MOVABLE",
            "MUTANT_BITMAP_PF_SHARED_WRITE",
        ):
            self.assertIn(mut, cbmc_txt)
            self.assertIn(mut, blueprint)

        self.assertTrue(w68["zeroAbiBreak"])
        self.assertEqual(w68["publicHeaderChurn"], 0)
        self.assertEqual(w68["gscBootChurn"], 0)
        self.assertEqual(w68["cbmcWave68DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(
            w68["cbmcWave68DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0
        )
        self.assertTrue(
            w68["cbmcWave68DirectIncludeProductionPso"]["directIncludeProductionHeader"]
        )
        self.assertEqual(w68["cbmcWave68DirectIncludeProductionPso"]["cumulativeCbmcModels"], 62)
        self.assertEqual(
            w68["cbmcWave68DirectIncludeProductionPso"]["backCompatWave45To67Passed"], 23
        )
        self.assertEqual(w68["cbmcWave68PsoMutants"]["killed"], 6)

        m = w68["codegenMetrics"]
        self.assertEqual(m["markCellsSlowInsnsAfter"], 893)
        self.assertEqual(m["markCellsSlowPstlAfter"], 2)
        self.assertEqual(m["markArraySlowInsnsAfter"], 1010)
        self.assertEqual(m["markArraySlowPstlAfter"], 2)
        self.assertEqual(m["censusArrayInsnsAfter"], 519)
        self.assertEqual(m["censusArrayPstlAfter"], 2)
        self.assertEqual(m["planCopyRoundInsnsAfter"], 4502)

        mod = w68["losslessIoReaderModularization"]
        self.assertEqual(mod["origLines"], 3689)
        self.assertEqual(mod["origBytes"], 152852)
        self.assertEqual(mod["coordinatorLines"], 19)
        self.assertEqual(mod["fragmentCount"], 8)
        self.assertEqual(mod["disasmBodyLinesVerified"], 392106)
        self.assertEqual(mod["disasmFullLinesVerified"], 392107)
        self.assertEqual(mod["disasmDiffBytes"], 0)
        self.assertEqual(mod["cumulativeModularizedLines"], 186792)

        self.assertEqual(w68["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 792)
        self.assertEqual(w68["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 80)
        self.assertEqual(w68["runtimeAsanUbsanQualification"]["passed"], 126)
        self.assertEqual(w68["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w68["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w68["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w68["runtimeTsanQualification"]["passed"], 126)
        self.assertEqual(w68["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w68["runtimeTsanQualification"]["runtimeTsanWarnings"], 0)
        self.assertTrue(w68["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w68["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)

        lbo15 = w68["benchmarksAndFlamegraphs"]["lbo15Pair16Rows"]
        self.assertEqual(lbo15["wins"], 11)
        self.assertAlmostEqual(lbo15["wallGeomean"], 1.0440, places=4)
        self.assertAlmostEqual(lbo15["gcGeomean"], 1.0737, places=4)
        self.assertAlmostEqual(lbo15["cpuGeomean"], 0.9808, places=4)
        rust = w68["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5"]
        self.assertAlmostEqual(rust["gambitOverRustMedianGeomean"], 1.1015, places=4)
        self.assertAlmostEqual(rust["eightWorkloadExclMpmcWsDagMedianGeomean"], 0.8857, places=4)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 148)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave69_tail_child_prefetch_census_despill_scan_privacy_and_double_split(
        self,
    ) -> None:
        receipt = json.loads(RECEIPT_PATH.read_text())
        w69 = receipt["verificationResults"][
            "wave69TailChildPrefetchCensusDespillScanPrivacyAndDoubleSplit"
        ]
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (
            ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        ).read_text()
        conc_hdr = read_conc_primitives_tree()
        copy_res = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        copy_plan = (ROOT / "vendor/gambit/lib/_mem/copy-planning.inc").read_text()
        lib_mk = (ROOT / "vendor/gambit/lib/makefile.in").read_text()
        writer_coord = (ROOT / "vendor/gambit/lib/_io/writer.scm").read_text()
        cprc_coord = (ROOT / "vendor/gambit/lib/_eval/cprc-procs.scm").read_text()

        self.assertIn("* 73. Wave 69:", blueprint)
        self.assertIn("Root Cause 47 (Wave 69 — Completed)", progress)
        self.assertTrue(
            "Root Cause 48 (Wave 70+" in progress
            or "Root Cause 48 (Wave 70 — Completed" in progress
        )

        for sym in (
            "___conc_gc_tail_mark_eligible",
            "___conc_mark_tail_child_prefetch_kind",
            "___conc_census_queue_has_room",
            "___conc_census_queue_sync_needed",
            "___conc_scan_word_is_private",
        ):
            self.assertIn(sym, conc_hdr)

        for sym in (
            "___conc_gc_tail_mark_eligible(",
            "___conc_scan_word_is_private(",
        ):
            self.assertIn(sym, copy_res)
        self.assertTrue(
            "___conc_mark_tail_child_prefetch_kind(" in copy_res
            or "___conc_mark_tail_child_prefetch_kind_mru2(" in copy_res
        )

        for sym in (
            "___conc_census_queue_sync_needed(",
            "___conc_census_queue_has_room(",
        ):
            self.assertIn(sym, copy_plan)
        self.assertNotIn("&q_buf, &q_cnt, &q_cap", copy_plan)

        for fn in (
            "writeenv-and-symbol-escape.scm",
            "pairs-vectors-and-strings.scm",
            "escaped-strings-and-serialize.scm",
            "homovectors-and-ports-write.scm",
        ):
            self.assertTrue((ROOT / "vendor/gambit/lib/_io/writer" / fn).is_file())
            self.assertIn(f'(##include "writer/{fn}")', writer_coord)
            self.assertIn(f"_io/writer/{fn}", lib_mk)

        for fn in (
            "cprc-lambda-and-opt.scm",
            "cprc-rest-and-app0-3.scm",
            "cprc-app4-and-eval-core.scm",
            "eval-environments-and-load.scm",
        ):
            self.assertTrue((ROOT / "vendor/gambit/lib/_eval/cprc-procs" / fn).is_file())
            self.assertIn(f'(##include "cprc-procs/{fn}")', cprc_coord)
            self.assertIn(f"_eval/cprc-procs/{fn}", lib_mk)

        lean_txt = (ROOT / w69["lean4UnboundedNProof"]["model"]).read_text()
        self.assertEqual(w69["lean4UnboundedNProof"]["publicTheorems"], 24)
        self.assertEqual(w69["lean4UnboundedNProof"]["cumulativeLeanFiles"], 51)
        self.assertEqual(w69["lean4UnboundedNProof"]["cumulativeLeanTheorems"], 1170)
        self.assertEqual(w69["lean4UnboundedNProof"]["sorryCount"], 0)
        for thm in (
            "tail_mark_zero_words_false",
            "tail_mark_above_boxmax_false",
            "tail_mark_valid_true",
            "tail_mark_monotone_boxmax",
            "tail_child_not_tail_skip",
            "tail_child_imm_skip",
            "tail_child_null_hdr_skip",
            "tail_child_mature_dominates",
            "tail_child_evac_write_intent",
            "tail_child_outside_readonly",
            "tail_child_range",
            "queue_room_full_false",
            "queue_room_inc_le_cap",
            "queue_room_zero_cap_false",
            "queue_sync_skip_false",
            "queue_sync_leaf_false",
            "queue_sync_enqueue_iff",
            "scan_word_single_always_private",
            "scan_word_multi_below_shared",
            "scan_word_multi_ge_private",
            "scan_word_private_monotone",
            "writer_four_part_lossless_sum",
            "cprc_procs_four_part_lossless_sum",
            "cumulative_modularized_breaks_190k",
        ):
            self.assertIn(f"theorem {thm}", lean_txt)
            self.assertIn(thm, blueprint)

        cbmc_txt = (ROOT / w69["cbmcWave69DirectIncludeProductionPso"]["model"]).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_txt)
        for mut in (
            "MUTANT_TAIL_ALLOW_ZERO_WORDS",
            "MUTANT_TAIL_PF_IGNORE_IMM",
            "MUTANT_TAIL_PF_WRITE_MATURE",
            "MUTANT_Q_ROOM_ALLOW_EQ",
            "MUTANT_Q_SYNC_SKIP_ENQUEUE",
            "MUTANT_SCAN_WORD_PLAIN_SHARED",
        ):
            self.assertIn(mut, cbmc_txt)
            self.assertIn(mut, blueprint)

        self.assertTrue(w69["zeroAbiBreak"])
        self.assertEqual(w69["publicHeaderChurn"], 0)
        self.assertEqual(w69["gscBootChurn"], 0)
        self.assertEqual(w69["cbmcWave69DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(
            w69["cbmcWave69DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0
        )
        self.assertTrue(
            w69["cbmcWave69DirectIncludeProductionPso"]["directIncludeProductionHeader"]
        )
        self.assertEqual(w69["cbmcWave69DirectIncludeProductionPso"]["cumulativeCbmcModels"], 63)
        self.assertEqual(
            w69["cbmcWave69DirectIncludeProductionPso"]["backCompatWave45To68Passed"], 24
        )
        self.assertEqual(w69["cbmcWave69PsoMutants"]["killed"], 6)

        m = w69["codegenMetrics"]
        self.assertEqual(m["censusRecordStillColdInsnsAfter"], 41)
        self.assertEqual(m["markCellsSlowInsnsAfter"], 917)
        self.assertEqual(m["markCellsSlowPstlAfter"], 3)
        self.assertEqual(m["markArraySlowSpMemAfter"], 201)
        self.assertEqual(m["markArraySlowPstlAfter"], 3)
        self.assertEqual(m["planCopyRoundInsnsAfter"], 4502)

        mod = w69["doubleLosslessModularization"]
        self.assertEqual(mod["combinedLinesAdded"], 3230)
        self.assertEqual(mod["combinedDisasmBodyLinesVerified"], 543258)
        self.assertEqual(mod["combinedDisasmFullLinesVerified"], 543260)
        self.assertEqual(mod["disasmDiffBytes"], 0)
        self.assertEqual(mod["cumulativeModularizedLines"], 190022)

        self.assertEqual(w69["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 806)
        self.assertEqual(w69["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 82)
        self.assertEqual(w69["runtimeAsanUbsanQualification"]["passed"], 128)
        self.assertEqual(w69["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w69["runtimeAsanUbsanQualification"]["wallSec"], 202)
        self.assertEqual(w69["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w69["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w69["runtimeTsanQualification"]["passed"], 128)
        self.assertEqual(w69["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w69["runtimeTsanQualification"]["runtimeTsanWarnings"], 0)
        self.assertTrue(w69["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w69["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 186)

        lbo5 = w69["benchmarksAndFlamegraphs"]["lbo5Pair32Rows"]
        self.assertAlmostEqual(lbo5["wallGeomean"], 1.0235, places=4)
        lbo15 = w69["benchmarksAndFlamegraphs"]["lbo15Pair16Rows"]
        self.assertAlmostEqual(lbo15["wallGeomean"], 1.0342, places=4)
        self.assertAlmostEqual(lbo15["gcGeomean"], 1.0339, places=4)
        rust = w69["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5"]
        self.assertAlmostEqual(rust["gambitOverRustMedianGeomean"], 1.0923, places=4)
        self.assertAlmostEqual(rust["wsDagMedianRatio"], 1.5400, places=4)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 150)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave70_young_mru2_scan_bits_prime_census_stride_and_triple_split(self) -> None:
        receipt = json.loads(RECEIPT_PATH.read_text())
        w70 = receipt["verificationResults"][
            "wave70YoungMru2ScanBitsPrimeCensusStrideAndTripleSplit"
        ]
        blueprint = BLUEPRINT_ORG_PATH.read_text()
        paper = (
            ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        ).read_text()
        conc_hdr = read_conc_primitives_tree()
        copy_res = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        obj_scan = (ROOT / "vendor/gambit/lib/_mem/object-scanning.inc").read_text()
        copy_plan = (ROOT / "vendor/gambit/lib/_mem/copy-planning.inc").read_text()
        makefile_in = (ROOT / "vendor/gambit/lib/makefile.in").read_text()

        lean_path = (
            ROOT
            / "dev/refactoring/modern-c/models/lean/"
            "Wave70YoungMru2ScanBitsPrimeCensusStrideAndTripleSplit.lean"
        )
        cbmc_path = (
            ROOT
            / "dev/refactoring/modern-c/models/cbmc/"
            "wave70_young_mru2_scan_bits_prime_census_stride_pso.c"
        )
        lean_txt = lean_path.read_text()
        cbmc_txt = cbmc_path.read_text()

        for rel, p in (
            (
                "dev/refactoring/modern-c/models/lean/"
                "Wave70YoungMru2ScanBitsPrimeCensusStrideAndTripleSplit.lean",
                lean_path,
            ),
            (
                "dev/refactoring/modern-c/models/cbmc/"
                "wave70_young_mru2_scan_bits_prime_census_stride_pso.c",
                cbmc_path,
            ),
        ):
            self.assertIn(rel, receipt["artifactSha256"])
            self.assertEqual(
                receipt["artifactSha256"][rel],
                hashlib.sha256(p.read_bytes()).hexdigest(),
            )

        for sym in (
            "___conc_mark_young_mru2_hit",
            "___conc_mark_dual_prefetch_kind_mru2",
            "___conc_scan_bits_prefetch_valid",
            "___conc_mark_cells_prime_count",
            "___conc_census_queue_store_stride",
        ):
            self.assertIn(sym, conc_hdr)

        for sym in (
            "___conc_mark_young_mru2_hit(",
            "___conc_mark_dual_prefetch_kind_mru2(",
            "census_lo_prev",
            "source_sbase != census_lo",
            "start[11]",
        ):
            self.assertIn(sym, copy_res)
        self.assertTrue(
            "___conc_mark_cells_prime_count(" in copy_res
            or "___conc_mark_cells_prime_window(" in copy_res
        )

        self.assertTrue(
            "___conc_scan_bits_prefetch_valid(" in obj_scan
            or "___conc_scan_bits_prefetch_offset(" in obj_scan
        )
        self.assertTrue(
            "&scan_bits[w + 16]" in obj_scan
            or "&scan_bits[w + sb_off]" in obj_scan
        )
        self.assertIn("word_end + spw", obj_scan)

        for sym in (
            "___conc_census_queue_store_stride(",
            "&q_buf[q_cnt + q_stride]",
            "&c->queue[c->next + 64]",
            "c->queue[c->next + 32]",
        ):
            self.assertIn(sym, copy_plan)

        for rel_frag in (
            "_eval/cprc-core/literals-and-control.scm",
            "_eval/cprc-core/cond-case-and-bindings.scm",
            "_eval/cprc-core/let-values-and-macro-gens.scm",
            "_eval/comp-aux/cte-and-extract-params.scm",
            "_eval/comp-aux/body-and-case-dispatch.scm",
            "_eval/comp-aux/case-clauses-and-core-forms.scm",
            "_io/dir-event-open/dir-and-event-ports.scm",
            "_io/dir-event-open/event-queue-and-raw-device.scm",
            "_io/dir-event-open/predefined-and-standard-ports.scm",
        ):
            self.assertTrue((ROOT / "vendor/gambit/lib" / rel_frag).is_file())
            self.assertIn(rel_frag, makefile_in)

        self.assertIn("* 74. Wave 70:", blueprint)
        self.assertIn("Root Cause 48 (Wave 70 — Completed", paper)
        self.assertTrue(
            "Root Cause 49 (Wave 71+ — Planned" in paper
            or "Root Cause 49 (Wave 71 — Completed" in paper
        )

        theorems = [
            "young_mru2_hit_zero_half",
            "young_mru2_hit_primary",
            "young_mru2_hit_secondary",
            "young_mru2_primary_precedence",
            "young_mru2_hit_miss_both_null",
            "young_mru2_hit_range",
            "dual_pf_mru2_null_skips",
            "dual_pf_mru2_mature_dominates_primary",
            "dual_pf_mru2_mature_dominates_secondary",
            "dual_pf_mru2_secondary_promotes_write",
            "dual_pf_mru2_outside_is_readonly",
            "dual_pf_mru2_range",
            "scan_bits_pf_in_bounds",
            "scan_bits_pf_aligned",
            "scan_bits_pf_zero_lookahead_false",
            "scan_bits_pf_oob_false",
            "scan_bits_pf_concrete_128b_line",
            "prime_count_zero_when_nonpos",
            "prime_count_bounded_by_n_and_cap",
            "prime_count_exact_small",
            "census_stride_zero_unaligned",
            "census_stride_in_bounds",
            "census_stride_prefers_far_over_near",
            "triple_split_line_conservation",
        ]
        self.assertEqual(len(theorems), 24)
        for thm in theorems:
            self.assertIn(f"theorem {thm}", lean_txt)
            self.assertIn(thm, blueprint)
        self.assertNotIn("sorry", lean_txt)

        for mut in (
            "MUTANT_MRU2_IGNORE_SECONDARY",
            "MUTANT_MRU2_WRITE_OVERRIDES_MATURE",
            "MUTANT_SCAN_BITS_PF_ALLOW_EQ_TOTAL",
            "MUTANT_SCAN_BITS_PF_DROP_STRIDE",
            "MUTANT_PRIME_COUNT_EXCEEDS_N",
            "MUTANT_CENSUS_STRIDE_OVERFLOW_OR_OOB",
        ):
            self.assertIn(mut, cbmc_txt)
            self.assertIn(mut, blueprint)

        self.assertTrue(w70["zeroAbiBreak"])
        self.assertEqual(w70["publicHeaderChurn"], 0)
        self.assertEqual(w70["gscBootChurn"], 0)
        self.assertEqual(w70["concPrimitivesSection"], 27)
        self.assertEqual(w70["lean4Model"]["theoremsVerified"], 24)
        self.assertEqual(w70["lean4Model"]["cumulativeLeanFiles"], 52)
        self.assertEqual(w70["lean4Model"]["cumulativeTheorems"], 1194)
        self.assertEqual(w70["cbmcWave70DirectIncludeProductionPso"]["safeSweepsPassed"], 12)
        self.assertEqual(
            w70["cbmcWave70DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"], 0
        )
        self.assertTrue(
            w70["cbmcWave70DirectIncludeProductionPso"]["directIncludeProductionHeader"]
        )
        self.assertEqual(w70["cbmcWave70DirectIncludeProductionPso"]["cumulativeCbmcModels"], 64)
        self.assertEqual(
            w70["cbmcWave70DirectIncludeProductionPso"]["backCompatWave45To69Passed"], 25
        )
        self.assertEqual(w70["cbmcWave70PsoMutants"]["killed"], 6)

        m = w70["codegenMetrics"]
        self.assertEqual(m["markArraySlowInsnsAfter"], 1056)
        self.assertEqual(m["markArraySlowSpMemAfter"], 197)
        self.assertEqual(m["markCellsSlowInsnsAfter"], 1040)
        self.assertEqual(m["scanCompleteHeapChunkPstlAfter"], 1)
        self.assertEqual(m["censusArraySpMemAfter"], 96)
        self.assertEqual(m["planCopyRoundInsnsAfter"], 4502)

        mod = w70["tripleLosslessModularization"]
        self.assertEqual(mod["combinedLinesAdded"], 3963)
        self.assertEqual(mod["combinedDisasmBodyLinesVerified"], 543258)
        self.assertEqual(mod["combinedDisasmFullLinesVerified"], 543260)
        self.assertEqual(mod["disasmDiffBytes"], 0)
        self.assertEqual(mod["cumulativeModularizedLines"], 193985)

        self.assertEqual(w70["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 820)
        self.assertEqual(w70["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 84)
        self.assertEqual(w70["runtimeAsanUbsanQualification"]["passed"], 130)
        self.assertEqual(w70["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w70["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w70["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w70["runtimeTsanQualification"]["passed"], 130)
        self.assertEqual(w70["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w70["runtimeTsanQualification"]["wallSec"], 496)
        self.assertEqual(w70["runtimeTsanQualification"]["runtimeTsanWarnings"], 0)
        self.assertTrue(w70["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w70["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)
        self.assertEqual(w70["gerbilV019SpotBootstrap"]["stage0ScmFilesInLib"], 186)

        lbo5 = w70["benchmarksAndFlamegraphs"]["lbo5Pair32Rows"]
        self.assertAlmostEqual(lbo5["wallGeomean"], 0.9758, places=4)
        lbo15 = w70["benchmarksAndFlamegraphs"]["lbo15Pair16Rows"]
        self.assertAlmostEqual(lbo15["wallGeomean"], 0.9792, places=4)
        self.assertAlmostEqual(lbo15["p8WallGeomean"], 1.0031, places=4)
        rust = w70["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5"]
        self.assertAlmostEqual(rust["gambitOverRustMedianGeomean"], 1.0206, places=4)
        self.assertAlmostEqual(rust["syncMailboxMedianRatio"], 0.2496, places=4)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 152)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave71_prime_window_two_tier_prefetch_triple_add_lfq_ct_and_split(self):
        receipt = json.loads(RECEIPT_PATH.read_text())
        w71 = receipt["verificationResults"][
            "wave71PrimeWindowTwoTierPrefetchTripleAddLfqCtAndSplit"
        ]
        blueprint = BLUEPRINT_ORG_PATH.read_text()
        paper = (
            ROOT
            / "dev/refactoring/modern-c/"
            "modern-gc-paper-progress-and-evidence-chain.org"
        ).read_text()
        conc_hdr = read_conc_primitives_tree()
        copy_res = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        obj_scan = (ROOT / "vendor/gambit/lib/_mem/object-scanning.inc").read_text()
        copy_plan = (ROOT / "vendor/gambit/lib/_mem/copy-planning.inc").read_text()
        conc_scm = (
            ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm"
        ).read_text()
        makefile_in = (ROOT / "vendor/gambit/lib/makefile.in").read_text()

        lean_rel = (
            "dev/refactoring/modern-c/models/lean/"
            "Wave71PrimeWindowTwoTierPrefetchTripleAddLfqCtAndSplit.lean"
        )
        cbmc_rel = (
            "dev/refactoring/modern-c/models/cbmc/"
            "wave71_prime_window_two_tier_prefetch_triple_add_lfq_ct_pso.c"
        )
        bp_rel = "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        pp_rel = "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        lean_txt = (ROOT / lean_rel).read_text()
        cbmc_txt = (ROOT / cbmc_rel).read_text()

        for rel in (lean_rel, cbmc_rel, bp_rel, pp_rel):
            self.assertIn(rel, receipt["artifactSha256"])
            self.assertEqual(
                receipt["artifactSha256"][rel],
                hashlib.sha256((ROOT / rel).read_bytes()).hexdigest(),
            )

        for sym in (
            "___conc_mark_cells_prime_window",
            "___conc_gc_arena_store_prefetch_offset",
            "___conc_scan_bits_prefetch_offset",
            "___conc_census_triple_add_safe",
            "___conc_lfq_ct_state",
        ):
            self.assertIn(sym, conc_hdr)

        self.assertIn("mark_cells_prime_headers", copy_res)
        self.assertIn("___conc_mark_cells_prime_window(", copy_res)
        self.assertIn("___conc_gc_arena_store_prefetch_offset(", copy_res)
        self.assertIn("___conc_scan_bits_prefetch_offset(", obj_scan)
        self.assertIn("&scan_bits[w + sb_off]", obj_scan)
        self.assertTrue(
            "___conc_census_triple_add_safe(" in copy_plan
            or (
                "___conc_census_triple_budget(" in copy_plan
                and "___conc_census_budget_fits(" in copy_plan
            )
        )
        self.assertIn("___conc_lfq_ct_state(", conc_scm)
        self.assertIn("___FIX(449)", conc_scm)
        self.assertTrue(
            "t_clamped" in conc_scm
            or "___conc_lfq_ct_refresh_store_val(" in conc_scm
        )

        for rel_frag in (
            "_num/arithmetic/addition-and-negation.scm",
            "_num/arithmetic/subtraction-mul-and-abs.scm",
            "_num/arithmetic/division-and-r4rs-ops.scm",
            "_num/flonum-ops/macros-and-basic-ops.scm",
            "_num/flonum-ops/fused-round-and-predicates.scm",
            "_num/flonum-ops/conversions-and-ieee754.scm",
            "_repl/commands/help-and-backtrace.scm",
            "_repl/commands/source-highlight-and-frames.scm",
            "_repl/commands/env-display-and-stepping.scm",
        ):
            self.assertTrue((ROOT / "vendor/gambit/lib" / rel_frag).is_file())
            self.assertIn(rel_frag, makefile_in)

        self.assertIn("* 75. Wave 71:", blueprint)
        self.assertIn("Root Cause 49 (Wave 71 — Completed", paper)
        self.assertTrue(
            "Root Cause 50 (Wave 72+ — Planned" in paper
            or "Root Cause 50 (Wave 72 — Completed" in paper
        )

        theorems = [
            "prime_window_zero_below_min",
            "prime_window_zero_nonpos_args",
            "prime_window_nonneg",
            "prime_window_bounded_by_n_and_cap",
            "prime_window_exact_prod_gate",
            "arena_store_pf_zero_same_line",
            "arena_store_pf_zero_nonadvancing",
            "arena_store_pf_zero_at_or_past_limit",
            "arena_store_pf_in_bounds",
            "arena_store_pf_prefers_far",
            "arena_store_pf_falls_back_near",
            "scan_bits_pf_zero_unaligned",
            "scan_bits_pf_in_bounds",
            "scan_bits_pf_prefers_far",
            "scan_bits_pf_falls_back_near",
            "scan_bits_pf_prod_params",
            "census_triple_add_rejects_negative",
            "census_triple_add_exact_iff",
            "census_triple_add_monotone_max_fix",
            "lfq_ct_state_range",
            "lfq_ct_state_partition",
            "lfq_ct_clamped_tail_never_drained",
            "lfq_ct_drained_overwrite_448_safe",
            "triple_split_line_conservation",
        ]
        self.assertEqual(len(theorems), 24)
        for thm in theorems:
            self.assertIn(f"theorem {thm}", lean_txt)
            self.assertIn(thm, blueprint)
        self.assertNotIn("sorry", lean_txt)

        for mut in (
            "MUTANT_PRIME_WINDOW_IGNORES_MIN_N",
            "MUTANT_ARENA_PF_ALLOW_EQ_LIMIT",
            "MUTANT_SCAN_BITS_PF_OFF_ALLOW_EQ_TOTAL",
            "MUTANT_SCAN_BITS_PF_OFF_DROP_STRIDE",
            "MUTANT_TRIPLE_ADD_IGNORES_SMALL_W",
            "MUTANT_LFQ_UNCLAMPED_TAIL_DRIFTS_DRAINED",
        ):
            self.assertIn(mut, cbmc_txt)
            self.assertIn(mut, blueprint)

        self.assertTrue(w71["zeroAbiBreak"])
        self.assertEqual(w71["publicHeaderChurn"], 0)
        self.assertEqual(w71["gscBootChurn"], 0)
        self.assertEqual(w71["concPrimitivesSection"], 28)
        self.assertEqual(w71["lean4Model"]["theoremsVerified"], 24)
        self.assertEqual(w71["lean4Model"]["cumulativeLeanFiles"], 53)
        self.assertEqual(w71["lean4Model"]["cumulativeTheorems"], 1218)
        self.assertEqual(
            w71["cbmcWave71DirectIncludeProductionPso"]["safeSweepsPassed"], 12
        )
        self.assertEqual(
            w71["cbmcWave71DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"],
            0,
        )
        self.assertTrue(
            w71["cbmcWave71DirectIncludeProductionPso"]["directIncludeProductionHeader"]
        )
        self.assertEqual(
            w71["cbmcWave71DirectIncludeProductionPso"]["cumulativeCbmcModels"], 65
        )
        self.assertEqual(
            w71["cbmcWave71DirectIncludeProductionPso"]["backCompatWave45To70Passed"],
            26,
        )
        self.assertEqual(w71["cbmcWave71PsoMutants"]["killed"], 6)

        m = w71["codegenMetrics"]
        self.assertEqual(m["markArraySlowInsnsAfter"], 1052)
        self.assertEqual(m["markArraySlowSpMemAfter"], 197)
        self.assertEqual(m["markCellsSlowInsnsAfter"], 997)
        self.assertEqual(m["markCellsPrimeHeadersInsns"], 41)
        self.assertEqual(m["markCellsPrimeHeadersSpMem"], 0)
        self.assertEqual(m["censusArrayInsnsAfter"], 551)
        self.assertEqual(m["censusArraySpMemAfter"], 100)
        self.assertEqual(m["planCopyRoundInsnsAfter"], 4502)
        self.assertEqual(m["lfQueueTryDequeueSpMemAfter"], 0)

        mod = w71["tripleLosslessModularization"]
        self.assertEqual(mod["combinedLinesAdded"], 3186)
        self.assertEqual(mod["maxFragmentLines"], 406)
        self.assertEqual(mod["combinedDisasmBodyLinesVerified"], 495736)
        self.assertEqual(mod["combinedDisasmFullLinesVerified"], 495738)
        self.assertEqual(mod["disasmDiffBytes"], 0)
        self.assertEqual(mod["cumulativeModularizedLines"], 197171)

        self.assertEqual(
            w71["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 834
        )
        self.assertEqual(w71["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 86)
        self.assertEqual(w71["runtimeAsanUbsanQualification"]["passed"], 132)
        self.assertEqual(
            w71["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4
        )
        self.assertEqual(w71["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w71["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w71["runtimeTsanQualification"]["passed"], 132)
        self.assertEqual(w71["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w71["runtimeTsanQualification"]["runtimeTsanWarnings"], 0)
        self.assertTrue(w71["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w71["combinedNativeRunsPassed"], 1107)
        self.assertEqual(w71["o1CacheV2"]["total"], 224)
        self.assertEqual(w71["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)
        self.assertEqual(w71["gerbilV019SpotBootstrap"]["stage0ScmFilesInLib"], 186)

        lbo5 = w71["benchmarksAndFlamegraphs"]["lbo5Pair32Rows"]
        self.assertAlmostEqual(lbo5["wallGeomean"], 0.9936, places=4)
        lbo15 = w71["benchmarksAndFlamegraphs"]["lbo15Pair16Rows"]
        self.assertAlmostEqual(lbo15["wallGeomean"], 0.9864, places=4)
        self.assertAlmostEqual(lbo15["gcGeomean"], 1.0148, places=4)
        rust = w71["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5"]
        self.assertAlmostEqual(rust["gambitOverRustMedianGeomean"], 1.0908, places=4)
        self.assertAlmostEqual(rust["kvYcsbMedianRatio"], 0.6340, places=4)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 154)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave72_mark_miss_despill_mru2_radix_card_min_lfq_seal_and_200k_split(self) -> None:
        receipt = json.loads(RECEIPT_PATH.read_text())
        w72 = receipt["verificationResults"][
            "wave72MarkMissDespillMru2RadixCardMinLfqSealAndSplit"
        ]
        blueprint = (
            ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        ).read_text()
        paper = (
            ROOT
            / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        ).read_text()
        conc_hdr = read_conc_primitives_tree()
        copy_res = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        conc_scm = (
            ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm"
        ).read_text()
        makefile_in = (ROOT / "vendor/gambit/lib/makefile.in").read_text()

        lean_rel = "dev/refactoring/modern-c/models/lean/Wave72MarkMissDespillMru2RadixCardMinLfqSealAndSplit.lean"
        cbmc_rel = "dev/refactoring/modern-c/models/cbmc/wave72_mark_miss_despill_mru2_radix_card_min_lfq_seal_pso.c"
        bp_rel = "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        pp_rel = "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        lean_txt = (ROOT / lean_rel).read_text()
        cbmc_txt = (ROOT / cbmc_rel).read_text()

        for rel in (lean_rel, cbmc_rel, bp_rel, pp_rel):
            self.assertIn(rel, receipt["artifactSha256"])
            self.assertEqual(
                receipt["artifactSha256"][rel],
                hashlib.sha256((ROOT / rel).read_bytes()).hexdigest(),
            )

        for sym in (
            "___conc_mark_resolve_miss_action",
            "___conc_mark_tail_child_prefetch_kind_mru2",
            "___conc_mark_mature_radix_needed",
            "___conc_gc_card_min_start",
            "___conc_lfq_enq_ct_seal_needed",
        ):
            self.assertIn(sym, conc_hdr)

        self.assertIn("gc_mark_resolve_source_miss_cold", copy_res)
        self.assertTrue("gc_record_card_start_cold" in copy_res or "gc_record_card_start_inline" in copy_res)
        self.assertIn("___conc_mark_resolve_miss_action(", copy_res)
        self.assertIn("___conc_mark_tail_child_prefetch_kind_mru2(", copy_res)
        self.assertIn("___conc_mark_mature_radix_needed(", copy_res)
        self.assertIn("___conc_gc_card_min_start(", copy_res)
        self.assertTrue(
            "___conc_lfq_enq_ct_seal_needed(" in conc_scm
            or "___conc_lfq_ct_raw_state(" in conc_scm
        )
        self.assertTrue(
            "if (___EXPECT_FALSE(t == 447))" in conc_scm
            or "___conc_lfq_enq_ticket_is_seal_edge(" in conc_scm
            or "___conc_lfq_enq_ticket_raw_seal_edge(" in conc_scm
            or "___conc_lfq_enq_open_ticket_is_last(" in conc_scm
            or "___conc_lfq_enq_open_ticket_is_last_raw(" in conc_scm
        )
        self.assertTrue(
            "if (t == 448)" in conc_scm
            or "___conc_lfq_enq_ticket_is_seal_edge(" in conc_scm
            or "___conc_lfq_enq_ticket_raw_seal_edge(" in conc_scm
            or "___conc_lfq_enq_closed_ticket_is_first(" in conc_scm
            or "___conc_lfq_enq_closed_ticket_is_first_raw(" in conc_scm
        )

        for rel_frag in (
            "_io/device-ports/predicates-and-buffers.scm",
            "_io/device-ports/constructors-and-lifecycle.scm",
            "_io/device-ports/positions-and-drain.scm",
            "_num/trig-hyperbolic/complex-elementary.scm",
            "_num/trig-hyperbolic/exp-log-and-trig.scm",
            "_num/trig-hyperbolic/inverse-and-hyperbolic.scm",
            "_thread/smp-scheduler/queues-and-timeouts.scm",
            "_thread/smp-scheduler/dispatch-and-retry.scm",
            "_thread/smp-scheduler/errors-and-interrupts.scm",
        ):
            self.assertTrue((ROOT / "vendor/gambit/lib" / rel_frag).is_file())
            self.assertIn(rel_frag, makefile_in)

        self.assertIn("* 76. Wave 72:", blueprint)
        self.assertIn("Root Cause 50 (Wave 72 — Completed", paper)
        self.assertTrue(
            "Root Cause 51 (Wave 73+ — Planned" in paper
            or "Root Cause 51 (Wave 73 — Completed" in paper
        )

        theorems = [
            "miss_action_bounded",
            "miss_action_mature_dominates",
            "miss_action_source_hit",
            "miss_action_dest_revisit",
            "miss_action_fallback_all_false",
            "miss_action_partition",
            "tail_pf_mru2_bounded",
            "tail_pf_mru2_gate_zero",
            "tail_pf_mru2_null_hdr_zero",
            "tail_pf_mru2_mature_dominates",
            "tail_pf_mru2_write_on_y0",
            "tail_pf_mru2_write_on_y1",
            "tail_pf_mru2_read_outside_both",
            "mature_radix_zero_span_false",
            "mature_radix_skips_both_mru",
            "mature_radix_requires_in_span",
            "card_min_start_le_both",
            "card_min_start_idempotent",
            "card_min_start_preserves_bound",
            "lfq_seal_nonpos_cap_false",
            "lfq_seal_preserves_sealed_or_drained",
            "lfq_seal_exact_tickets",
            "lfq_seal_pso_overwrite_recovers",
            "triple_split_crosses_200k_milestone",
        ]
        self.assertEqual(len(theorems), 24)
        for thm in theorems:
            self.assertIn(f"theorem {thm}", lean_txt)
            self.assertIn(thm, blueprint)
        self.assertNotIn("sorry", lean_txt)

        for mut in (
            "MUTANT_MISS_ACTION_SRC_OVERRIDES_MATURE",
            "MUTANT_TAIL_PF_MRU2_DROPS_Y1",
            "MUTANT_TAIL_PF_MRU2_MATURE_PROMOTED",
            "MUTANT_MATURE_RADIX_IGNORES_Y1",
            "MUTANT_CARD_MIN_OVERWRITES_LARGER",
            "MUTANT_LFQ_SEAL_CLOBBERS_DRAINED",
        ):
            self.assertIn(mut, cbmc_txt)
            self.assertIn(mut, blueprint)

        self.assertTrue(w72["zeroAbiBreak"])
        self.assertEqual(w72["publicHeaderChurn"], 0)
        self.assertEqual(w72["gscBootChurn"], 0)
        self.assertEqual(w72["concPrimitivesSection"], 29)
        self.assertEqual(w72["lean4Model"]["theoremsVerified"], 24)
        self.assertEqual(w72["lean4Model"]["cumulativeLeanFiles"], 54)
        self.assertEqual(w72["lean4Model"]["cumulativeTheorems"], 1242)
        self.assertEqual(
            w72["cbmcWave72DirectIncludeProductionPso"]["safeSweepsPassed"], 12
        )
        self.assertEqual(
            w72["cbmcWave72DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"],
            0,
        )
        self.assertTrue(
            w72["cbmcWave72DirectIncludeProductionPso"]["directIncludeProductionHeader"]
        )
        self.assertEqual(
            w72["cbmcWave72DirectIncludeProductionPso"]["cumulativeCbmcModels"], 66
        )
        self.assertEqual(
            w72["cbmcWave72DirectIncludeProductionPso"]["backCompatWave45To71Passed"],
            27,
        )
        self.assertEqual(w72["cbmcWave72PsoMutants"]["killed"], 6)

        m = w72["codegenMetrics"]
        self.assertEqual(m["markArraySlowInsnsAfter"], 791)
        self.assertEqual(m["markArraySlowSpMemAfter"], 125)
        self.assertEqual(m["markCellsSlowInsnsAfter"], 733)
        self.assertEqual(m["markCellsSlowSpMemAfter"], 124)
        self.assertEqual(m["markCellsSlowSpIncPatternHits"], 0)
        self.assertEqual(m["gcMarkResolveSourceMissColdInsns"], 126)
        self.assertEqual(m["gcRecordCardStartColdInsns"], 9)
        self.assertEqual(m["gcRecordCardStartColdSpMem"], 0)
        self.assertEqual(m["scanCompleteHeapChunkInsnsAfter"], 914)
        self.assertEqual(m["lfQueueEnqueueSpMemAfter"], 0)
        self.assertEqual(m["lfQueueTryDequeueSpMemAfter"], 0)

        mod = w72["tripleLosslessModularization"]
        self.assertEqual(mod["combinedLinesAdded"], 3007)
        self.assertEqual(mod["maxFragmentLines"], 455)
        self.assertEqual(mod["combinedDisasmBodyLinesVerified"], 887823)
        self.assertEqual(mod["combinedDisasmFullLinesVerified"], 887826)
        self.assertEqual(mod["disasmDiffBytes"], 0)
        self.assertEqual(mod["cumulativeModularizedLines"], 200178)
        self.assertGreater(mod["cumulativeModularizedLines"], 200000)

        self.assertEqual(
            w72["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 848
        )
        self.assertEqual(w72["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 88)
        self.assertEqual(w72["runtimeAsanUbsanQualification"]["passed"], 134)
        self.assertEqual(
            w72["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4
        )
        self.assertEqual(w72["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w72["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w72["runtimeTsanQualification"]["passed"], 134)
        self.assertEqual(w72["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w72["runtimeTsanQualification"]["runtimeTsanWarnings"], 0)
        self.assertTrue(w72["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w72["combinedNativeRunsPassed"], 1125)
        self.assertEqual(w72["o1CacheV2"]["total"], 227)
        self.assertEqual(w72["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)
        self.assertEqual(w72["gerbilV019SpotBootstrap"]["stage0ScmFilesInLib"], 186)

        lbo5 = w72["benchmarksAndFlamegraphs"]["lbo5Pair32Rows"]
        self.assertAlmostEqual(lbo5["wallGeomean"], 1.0320, places=4)
        self.assertAlmostEqual(lbo5["cpuGeomean"], 1.0512, places=4)
        lbo15 = w72["benchmarksAndFlamegraphs"]["lbo15Pair16Rows"]
        self.assertEqual(lbo15["wins"], 12)
        self.assertAlmostEqual(lbo15["wallGeomean"], 1.0313, places=4)
        self.assertAlmostEqual(lbo15["gcGeomean"], 1.1435, places=4)
        self.assertAlmostEqual(lbo15["cpuGeomean"], 1.0371, places=4)
        r1 = w72["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5HighLoad"]
        self.assertAlmostEqual(r1["gambitOverRustMedianGeomean"], 1.4043, places=4)
        r2 = w72["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5"]
        self.assertEqual(r2["medianWins"], 6)
        self.assertAlmostEqual(r2["gambitOverRustMedianGeomean"], 1.1455, places=4)
        self.assertAlmostEqual(r2["oldgenMedianRatio"], 0.9774, places=4)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 156)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave73_scan_census_despill_lfq_elect_monotone_and_quad_split(self):
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        blueprint = (
            ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        ).read_text()
        progress = (
            ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        ).read_text()
        conc_h = read_conc_primitives_tree()
        obj_scan = (ROOT / "vendor/gambit/lib/_mem/object-scanning.inc").read_text()
        copy_plan = (ROOT / "vendor/gambit/lib/_mem/copy-planning.inc").read_text()
        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        lib_mk = (ROOT / "vendor/gambit/lib/makefile.in").read_text()
        lean_path = (
            ROOT
            / "dev/refactoring/modern-c/models/lean/Wave73ScanCensusDespillLfqElectMonotoneAndSplit.lean"
        )
        cbmc_path = (
            ROOT
            / "dev/refactoring/modern-c/models/cbmc/wave73_scan_census_despill_lfq_elect_monotone_pso.c"
        )
        lean_txt = lean_path.read_text()
        cbmc_txt = cbmc_path.read_text()

        w73 = receipt["verificationResults"][
            "wave73ScanCensusDespillLfqElectMonotoneAndSplit"
        ]
        self.assertIn("* 77. Wave 73:", blueprint)
        self.assertIn("Root Cause 51 (Wave 73 — Completed", progress)
        self.assertTrue(
            "Root Cause 52 (Wave 74+ — Planned" in progress
            or "Root Cause 52 (Wave 74 — Completed" in progress
        )

        for sym in (
            "___conc_scan_mature_miss_action",
            "___conc_census_mature_radix_needed",
            "___conc_census_slow_add_safe",
            "___conc_lfq_link_wait_spins",
            "___conc_lfq_ct_monotone_advance_needed",
        ):
            self.assertIn(sym, conc_h)
            self.assertIn(sym, cbmc_txt)
            self.assertIn(sym, blueprint)

        self.assertIn("scan_resolve_mature_miss_cold", obj_scan)
        self.assertIn("scan_large_object_cold", obj_scan)
        self.assertIn("scan_special_object_cold", obj_scan)
        self.assertIn("___conc_scan_mature_miss_action(", obj_scan)
        self.assertIn("census_resolve_mature_miss_cold", copy_plan)
        self.assertIn("___conc_census_mature_radix_needed(", copy_plan)
        self.assertIn("___conc_census_slow_add_safe(", copy_plan)
        self.assertIn("___conc_lfq_link_wait_spins(", conc_scm)
        self.assertTrue(
            "___conc_lfq_ct_monotone_advance_needed(" in conc_scm
            or "___conc_lfq_ct_refresh_store_val(" in conc_scm
        )
        self.assertIn("&svec[34]", conc_scm)

        split_specs = [
            (
                "_thread/smp-thread-lifecycle.scm",
                "_thread/smp-thread-lifecycle",
                "smp-thread-lifecycle",
                [
                    ("locks-and-root-thread.scm", 311),
                    ("init-and-interrupts.scm", 337),
                    ("signals-and-abandon.scm", 325),
                ],
                973,
            ),
            (
                "_num/bignum-core.scm",
                "_num/bignum-core",
                "bignum-core",
                [
                    ("adigit-primitives.scm", 271),
                    ("bitwise-and-allocation.scm", 311),
                    ("copy-and-normalization.scm", 235),
                ],
                817,
            ),
            (
                "_num/exceptions-predicates.scm",
                "_num/exceptions-predicates",
                "exceptions-predicates",
                [
                    ("exceptions-and-equality.scm", 298),
                    ("comparisons-and-signs.scm", 241),
                    ("parity-and-extrema.scm", 258),
                ],
                797,
            ),
            (
                "_kernel/closures-and-cont.scm",
                "_kernel/closures-and-cont",
                "closures-and-cont",
                [
                    ("code-and-cont-access.scm", 267),
                    ("frame-accessors.scm", 277),
                    ("frame-construct-and-call.scm", 265),
                ],
                809,
            ),
        ]
        for rel_coord, rel_dir, inc_prefix, frags, total_lines in split_specs:
            coord_txt = (ROOT / "vendor/gambit/lib" / rel_coord).read_text()
            self.assertEqual(len(coord_txt.splitlines()), 11)
            acc = 0
            for fname, exp_l in frags:
                self.assertIn(f'(##include "{inc_prefix}/{fname}")', coord_txt)
                self.assertIn(f"{rel_dir}/{fname}", lib_mk)
                fp = ROOT / "vendor/gambit/lib" / rel_dir / fname
                self.assertTrue(fp.is_file())
                raw_fp = fp.read_bytes()
                if raw_fp.startswith(b";;; Coordinator for "):
                    incs = re.findall(rb'\(##include "([^"]+)"\)', raw_fp)
                    raw_fp = b"".join((fp.parent / i.decode("latin-1")).read_bytes() for i in incs)
                got_l = len(raw_fp.splitlines())
                if fname == "init-and-interrupts.scm":
                    self.assertGreaterEqual(got_l, exp_l)
                else:
                    self.assertEqual(got_l, exp_l)
                acc += got_l
            if rel_coord == "_thread/smp-thread-lifecycle.scm":
                self.assertGreaterEqual(acc, total_lines)
            else:
                self.assertEqual(acc, total_lines)

        theorems = [
            "scan_miss_action_bounded",
            "scan_miss_minor_masks_major",
            "scan_miss_minor_hit_iff",
            "scan_miss_major_hit_iff",
            "census_radix_zero_span_false",
            "census_radix_young_window_suppresses",
            "census_radix_no_bits_exact",
            "census_radix_true_implies_in_mature_span",
            "census_slow_add_sound",
            "census_slow_add_complete",
            "census_slow_add_large_skips_small_bound",
            "census_slow_add_rejects_negative_span",
            "lfq_link_wait_elected_zero",
            "lfq_link_wait_unelected_bounds",
            "lfq_link_wait_monotone_in_yield_thr",
            "lfq_election_claimed_yields_zero",
            "lfq_election_exact_one_winner",
            "lfq_ct_advance_preserves_sealed_and_drained",
            "lfq_ct_advance_strictly_monotone",
            "lfq_ct_advance_rejects_regression",
            "lfq_ct_advance_rejects_nonpositive_cap",
            "lfq_ct_pso_delayed_overwrite_recovers",
            "lfq_next_seg_cas_immutable",
            "quad_lossless_split_line_conservation",
        ]
        self.assertEqual(len(theorems), 24)
        for thm in theorems:
            self.assertIn(f"theorem {thm}", lean_txt)
            self.assertIn(thm, blueprint)
        self.assertNotIn("sorry", lean_txt)

        for mut in (
            "MUTANT_SCAN_MAJOR_OVERRIDES_MINOR",
            "MUTANT_CENSUS_RADIX_IGNORES_YOUNG_WINDOW",
            "MUTANT_CENSUS_SLOW_ADD_SKIPS_SMALL_CHECK",
            "MUTANT_LFQ_ELECTED_SPINS_NONZERO",
            "MUTANT_LFQ_LINK_WAIT_SEVERE_TOO_HIGH",
            "MUTANT_LFQ_CT_ADVANCE_CLOBBERS_DRAINED",
        ):
            self.assertIn(mut, cbmc_txt)
            self.assertIn(mut, blueprint)

        self.assertTrue(w73["zeroAbiBreak"])
        self.assertEqual(w73["publicHeaderChurn"], 0)
        self.assertEqual(w73["gscBootChurn"], 0)
        self.assertEqual(w73["concPrimitivesSection"], 30)
        self.assertEqual(w73["lean4Model"]["theoremsVerified"], 24)
        self.assertEqual(w73["lean4Model"]["cumulativeLeanFiles"], 55)
        self.assertEqual(w73["lean4Model"]["cumulativeTheorems"], 1266)
        self.assertEqual(
            w73["cbmcWave73DirectIncludeProductionPso"]["safeSweepsPassed"], 12
        )
        self.assertEqual(
            w73["cbmcWave73DirectIncludeProductionPso"]["failedChecksAcrossAllSweeps"],
            0,
        )
        self.assertTrue(
            w73["cbmcWave73DirectIncludeProductionPso"]["directIncludeProductionHeader"]
        )
        self.assertEqual(
            w73["cbmcWave73DirectIncludeProductionPso"]["cumulativeCbmcModels"], 67
        )
        self.assertEqual(
            w73["cbmcWave73DirectIncludeProductionPso"]["backCompatWave45To72Passed"],
            28,
        )
        self.assertEqual(w73["cbmcWave73PsoMutants"]["killed"], 6)

        m = w73["codegenMetrics"]
        self.assertEqual(m["scanCompleteHeapChunkInsnsAfter"], 588)
        self.assertEqual(m["scanCompleteHeapChunkSpMemAfter"], 83)
        self.assertEqual(m["scanCompleteHeapChunkHotMidSpAfter"], 22)
        self.assertEqual(m["censusArrayInsnsAfter"], 496)
        self.assertEqual(m["censusArraySpMemAfter"], 120)
        self.assertEqual(m["censusArrayHotMidSpAfter"], 40)
        self.assertEqual(m["scanResolveMatureMissColdInsns"], 34)
        self.assertEqual(m["scanLargeObjectColdInsns"], 43)
        self.assertEqual(m["scanSpecialObjectColdInsns"], 27)
        self.assertEqual(m["censusResolveMatureMissColdInsns"], 12)
        self.assertEqual(m["lfQueueEnqueueSpMemAfter"], 0)
        self.assertEqual(m["lfQueueTryDequeueSpMemAfter"], 0)
        self.assertEqual(m["lfqEnqSlowSpMemAfter"], 35)
        self.assertEqual(m["lfqDeqSlowSpMemAfter"], 41)

        mod = w73["quadLosslessModularization"]
        self.assertEqual(mod["combinedLinesAdded"], 3396)
        self.assertEqual(mod["combinedBytesVerified"], 105358)
        self.assertEqual(mod["maxFragmentLines"], 337)
        self.assertEqual(mod["combinedDisasmBodyLinesVerified"], 575566)
        self.assertEqual(mod["combinedDisasmFullLinesVerified"], 575569)
        self.assertEqual(mod["disasmDiffBytes"], 0)
        self.assertEqual(mod["cumulativeModularizedLines"], 203574)

        self.assertEqual(
            w73["unifiedMulticoreMatrixAndStress"]["totalTrackARunsPassed"], 862
        )
        self.assertEqual(w73["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 90)
        self.assertEqual(w73["runtimeAsanUbsanQualification"]["passed"], 136)
        self.assertEqual(
            w73["runtimeAsanUbsanQualification"]["officialStdlibPassed"], 4
        )
        self.assertEqual(w73["runtimeAsanUbsanQualification"]["totalAsanErrors"], 0)
        self.assertEqual(w73["runtimeAsanUbsanQualification"]["totalUbsanErrors"], 0)
        self.assertEqual(w73["runtimeTsanQualification"]["passed"], 136)
        self.assertEqual(w73["runtimeTsanQualification"]["officialStdlibPassed"], 4)
        self.assertEqual(w73["runtimeTsanQualification"]["runtimeTsanWarnings"], 0)
        self.assertTrue(w73["runtimeTsanQualification"]["c8P4Passed"])
        self.assertEqual(w73["combinedNativeRunsPassed"], 1143)
        self.assertEqual(w73["o1CacheV2"]["total"], 230)
        self.assertEqual(w73["gerbilV019SpotBootstrap"]["stage0O1ModulesCompiled"], 185)
        self.assertEqual(w73["gerbilV019SpotBootstrap"]["stage0ScmFilesInLib"], 186)

        lbo5 = w73["benchmarksAndFlamegraphs"]["lbo5Pair32RowsR2Ttas"]
        self.assertAlmostEqual(lbo5["wallGeomean"], 0.9990, places=4)
        self.assertAlmostEqual(lbo5["gcGeomean"], 0.9623, places=4)
        lbo15 = w73["benchmarksAndFlamegraphs"]["lbo15Pair16RowsR2Ttas"]
        self.assertEqual(lbo15["wins"], 4)
        self.assertAlmostEqual(lbo15["wallGeomean"], 0.9892, places=4)
        self.assertAlmostEqual(lbo15["gcGeomean"], 0.9787, places=4)
        self.assertAlmostEqual(lbo15["cpuMsGeomean"], 0.9851, places=4)
        r3 = w73["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5QuietR3"]
        self.assertEqual(r3["medianWins"], 5)
        self.assertAlmostEqual(r3["gambitOverRustMedianGeomean"], 1.0187, places=4)
        self.assertAlmostEqual(r3["gambitOverRustPairedMedianGeomean"], 1.0141, places=4)
        self.assertAlmostEqual(r3["gambitOverRustPairedGeomean"], 1.0313, places=4)
        self.assertAlmostEqual(r3["eightWorkloadMedianGeomean"], 0.7776, places=4)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 158)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave74_scan_lru_mark_outline_ws_bounds_lfq_clear_key_mask_and_penta_split(self):
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        blueprint = (
            ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        ).read_text()
        progress = (
            ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        ).read_text()
        conc_h = read_conc_primitives_tree()
        obj_scan = (ROOT / "vendor/gambit/lib/_mem/object-scanning.inc").read_text()
        copy_res = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        rest_fast = (ROOT / "vendor/gambit/lib/_setup/rest-fast-hosts.inc").read_text()
        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        lib_mk = (ROOT / "vendor/gambit/lib/makefile.in").read_text()

        w74 = receipt["verificationResults"][
            "wave74ScanLruMarkOutlineWsBoundsLfqClearKeyMaskAndSplit"
        ]
        self.assertIn("* 78. Wave 74:", blueprint)
        self.assertIn("Root Cause 52 (Wave 74 — Completed", progress)
        self.assertTrue(
            "Root Cause 53 (Wave 75+ — Planned" in progress
            or "Root Cause 53 (Wave 75 — Completed" in progress
        )

        helpers = (
            "___conc_scan_mskip_mru2_lookup",
            "___conc_mark_mskip_resolve_action",
            "___conc_ws_steal_bounds_state",
            "___conc_lfq_slot_clear_needed",
            "___conc_key_rest_default_reload_mask",
        )
        self.assertEqual(w74["concPrimitivesSection"], 31)
        self.assertEqual(w74["concPrimitivesLinesAdded"], 96)
        self.assertGreaterEqual(w74["concPrimitivesTotalLines"], 2991)
        self.assertEqual(tuple(w74["concPrimitivesHelpers"]), helpers)
        for sym in helpers:
            self.assertIn(sym, conc_h)

        # Production wiring checks
        self.assertIn("___conc_scan_mskip_mru2_lookup(", obj_scan)
        self.assertIn("mark_resolve_mature_miss_cold", copy_res)
        self.assertTrue(
            "___conc_mark_mskip_resolve_action(" in copy_res
            or "___conc_mark_mskip_sec_action(" in copy_res
        )
        self.assertIn("mature_radix_lookup_ro(work->vm, hdr_addr)", copy_res)
        self.assertTrue(
            "___conc_ws_steal_bounds_state(" in conc_scm
            or "___conc_ws_steal_raw_deep(" in conc_scm
        )
        self.assertIn("___conc_lfq_slot_clear_needed(", conc_scm)
        self.assertTrue(
            "___conc_lfq_ct_monotone_advance_needed(" in conc_scm
            or "___conc_lfq_ct_refresh_store_val(" in conc_scm
        )
        self.assertTrue(
            "t_live >= t0 + 16 && t_live - h0 >= 16" in conc_scm
            or "___conc_lfq_ct_refresh_needed(" in conc_scm
        )
        self.assertIn("___conc_key_rest_default_reload_mask(", rest_fast)
        self.assertIn("___WORD_LOAD_RELAXED(&___ps->temp3)", rest_fast)

        # Formal verification: Lean 4 #56 (24/24 theorems, 0 sorry) & CBMC #68 (12/12 + 6/6)
        lean_rel = "dev/refactoring/modern-c/models/lean/Wave74ScanLruMarkOutlineWsBoundsLfqClearKeyMaskAndSplit.lean"
        lean_txt = (ROOT / lean_rel).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_txt, re.M))
        lean_thms = (
            "scan_mru2_range",
            "scan_mru2_zero_half_miss",
            "scan_mru2_zero_bases_miss",
            "scan_mru2_m0_priority",
            "scan_mru2_m1_hit",
            "scan_lru_promote_preserves_pair",
            "scan_lru_retains_recently_hit_m1",
            "mark_resolve_range",
            "mark_resolve_disabled_zero",
            "mark_resolve_m0_hit",
            "mark_resolve_m1_skips_radix",
            "mark_resolve_miss_probes_radix",
            "mark_resolve_matches_scan_on_hit",
            "ws_bounds_range",
            "ws_bounds_empty_zero",
            "ws_bounds_nonpos_min_eligible",
            "ws_bounds_thin_one",
            "ws_bounds_deep_two",
            "ws_bounds_monotone_in_min_avail",
            "lfq_slot_clear_exact",
            "lfq_slot_zero_heap_retention_unbounded",
            "key_rest_mask_range",
            "key_rest_mask_exact_hot_zero",
            "wave74_penta_split_line_conservation",
        )
        self.assertEqual(len(lean_thms), 24)
        for thm in lean_thms:
            self.assertIn(f"theorem {thm}", lean_txt)
            self.assertIn(f"={thm}=", blueprint)
        self.assertEqual(w74["lean4Model"]["modelIndex"], 56)
        self.assertEqual(w74["lean4Model"]["theorems"], 24)
        self.assertEqual(w74["lean4Model"]["cumulativeModels"], 56)
        self.assertEqual(w74["lean4Model"]["cumulativeTheorems"], 1290)
        self.assertIn(lean_rel, receipt["artifactSha256"])

        cbmc_rel = "dev/refactoring/modern-c/models/cbmc/wave74_scan_lru_mark_outline_ws_bounds_lfq_clear_key_mask_pso.c"
        cbmc_txt = (ROOT / cbmc_rel).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_txt)
        mutants = (
            "MUTANT_SCAN_LRU_DROPS_M1_PROMOTION",
            "MUTANT_MARK_RESOLVE_IGNORES_FAST_MINOR",
            "MUTANT_MARK_RESOLVE_SKIPS_M1_CACHE",
            "MUTANT_WS_BOUNDS_ALLOWS_THIN_RETRY",
            "MUTANT_LFQ_SKIPS_HEAP_SLOT_CLEAR",
            "MUTANT_KEY_REST_MASK_LEAKS_BIT1_FOR_NB1",
        )
        for mut in mutants:
            self.assertIn(mut, cbmc_txt)
            self.assertIn(f"={mut}=", blueprint)
        self.assertEqual(w74["cbmcWave74DirectIncludeProductionPso"]["modelIndex"], 68)
        self.assertEqual(w74["cbmcWave74DirectIncludeProductionPso"]["safeChecksPassed"], 12)
        self.assertEqual(w74["cbmcWave74DirectIncludeProductionPso"]["backCompatWaves45To73Rc0"], 29)
        self.assertEqual(w74["cbmcWave74PsoMutants"]["killedCount"], 6)
        self.assertIn(cbmc_rel, receipt["artifactSha256"])

        # Penta active-SMP lossless split (+3,442L -> 207,016L)
        splits = [
            ("_repl/decompile.scm", "decompile", [
                ("containers-and-case.scm", 258),
                ("bindings-and-calls.scm", 253),
                ("async-and-subprocedures.scm", 252),
            ], 763, "38da782ce7d241bd1c0d0e6964e21f91e780c644c2e96af25ee0b5b8600ec187"),
            ("_kernel/runtime-structures.scm", "runtime-structures", [
                ("exit-and-type-root.scm", 230),
                ("type-accessors-and-main.scm", 228),
                ("module-registry-and-load.scm", 231),
            ], 689, "92498f3d9ca95300ab422174229158140831bef468a05e7e3b61d450ebc309c8"),
            ("_num/sqrt-expt-exact.scm", "sqrt-expt-exact", [
                ("sqrt-and-pow2.scm", 149),
                ("internal-expt.scm", 311),
                ("public-expt-and-exact.scm", 220),
            ], 680, "f86f935a719fc753668657468db02904cb30e4e591df56819cff50fee68190eb"),
            ("_thread/smp-exception-handlers.scm", "smp-exception-handlers", [
                ("handlers-and-internal-values.scm", 224),
                ("values-and-return.scm", 178),
                ("wind-graft-and-apply.scm", 257),
            ], 659, "88fd5422cdbc81952ef8822cee32bd6ad14dd332633961117074b737e004a605"),
            ("_eval/cte.scm", "cte", [
                ("constructors-and-macro-tables.scm", 213),
                ("relink-add-and-clone.scm", 222),
                ("lookup-and-tail-call.scm", 216),
            ], 651, "5f0650c30c2d5c2dbc80ca35f9aee585e320c0ffa7f0c71cfe150ac1cbc580f1"),
        ]
        total_split = 0
        for coord_rel, sub, frags, exp_lines, exp_sha in splits:
            coord_path = ROOT / "vendor/gambit/lib" / coord_rel
            coord_txt = coord_path.read_text()
            self.assertLessEqual(len(coord_txt.splitlines()), 15)
            buf = b""
            fsum = 0
            parent_rel = coord_rel.rsplit("/", 1)[0]
            for fn, fl in frags:
                self.assertIn(f'(##include "{sub}/{fn}")', coord_txt)
                self.assertIn(f"{parent_rel}/{sub}/{fn}", lib_mk)
                fp = coord_path.parent / sub / fn
                raw = fp.read_bytes()
                if raw.startswith(b";;; Coordinator for "):
                    incs = re.findall(rb'\(##include "([^"]+)"\)', raw)
                    raw = b"".join((fp.parent / i.decode("latin-1")).read_bytes() for i in incs)
                self.assertEqual(len(raw.splitlines()), fl)
                buf += raw
                fsum += fl
            self.assertEqual(fsum, exp_lines)
            self.assertEqual(hashlib.sha256(buf).hexdigest(), exp_sha)
            total_split += fsum
        self.assertEqual(total_split, 3442)
        pm = w74["pentaLosslessModularization"]
        self.assertEqual(pm["totalLinesSplit"], 3442)
        self.assertEqual(pm["cumulativeModularizedLines"], 207016)
        self.assertEqual(pm["totalArm64DisasmBodyLinesIdentical"], 875061)
        self.assertEqual(pm["bodyDiffBytes"], 0)

        # Honest qualification (preserving initial TSan c8[p4] catch!) & benchmarks
        self.assertEqual(w74["unifiedMulticoreMatrixAndStress"]["passed"], 876)
        self.assertEqual(w74["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 92)
        self.assertEqual(w74["runtimeAsanUbsanQualification"]["passed"], 142)
        self.assertEqual(w74["runtimeTsanQualification"]["initialPassed"], 142)
        self.assertEqual(w74["runtimeTsanQualification"]["totalRuns"], 143)
        self.assertEqual(w74["runtimeTsanQualification"]["tsanWarnings"], 0)
        self.assertFalse(w74["firstTryZeroRetry"])
        self.assertFalse(w74["runtimeTsanQualification"]["c8P4Diagnostics"]["initialOk"])
        self.assertEqual(w74["runtimeTsanQualification"]["c8P4Diagnostics"]["cleanPostRestorePassed"], 25)
        self.assertEqual(w74["o1CacheV2"]["totalBundles"], 233)
        self.assertEqual(w74["gerbilV019SpotBootstrap"]["freshO1Count"], 185)
        self.assertEqual(w74["gerbilV019SpotBootstrap"]["oldO1Count"], 0)

        lbo15 = w74["benchmarksAndFlamegraphs"]["lbo15PairP8P12"]
        self.assertEqual(lbo15["wallWins"], 11)
        self.assertAlmostEqual(lbo15["wallGeomean"], 1.0119, places=4)
        self.assertAlmostEqual(lbo15["p12WallGeomean"], 1.0279, places=4)
        self.assertAlmostEqual(lbo15["p12GcGeomean"], 1.0803, places=4)
        r1 = w74["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5R1"]
        self.assertEqual(r1["medianWins"], 6)
        self.assertAlmostEqual(r1["gambitOverRustMedianGeomean"], 1.0625, places=4)
        r2 = w74["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5R2"]
        self.assertEqual(r2["medianWins"], 3)
        self.assertAlmostEqual(r2["gambitOverRustMedianGeomean"], 1.2382, places=4)
        self.assertAlmostEqual(r2["htMpmcPipelineMedianRatio"], 3.9959, places=4)

        self.assertGreaterEqual(len(receipt["artifactSha256"]), 160)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave75_still_scrub_mark_sec_key_layout_pair_tag_ws_depth_and_penta_split(self):
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        blueprint = (
            ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        ).read_text()
        progress = (
            ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        ).read_text()
        conc_h = read_conc_primitives_tree()
        net_inc = (ROOT / "vendor/gambit/lib/_os_setup/network-address-info.inc").read_text()
        obj_alloc = (ROOT / "vendor/gambit/lib/_mem/object-allocation.inc").read_text()
        copy_res = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        rest_fast = (ROOT / "vendor/gambit/lib/_setup/rest-fast-hosts.inc").read_text()
        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        lib_mk = (ROOT / "vendor/gambit/lib/makefile.in").read_text()
        gsc_mk = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()

        w75 = receipt["verificationResults"][
            "wave75StillScrubMarkSecKeyLayoutPairTagWsDepthAndSplit"
        ]
        self.assertIn("* 79. Wave 75:", blueprint)
        self.assertIn("Root Cause 53 (Wave 75 — Completed", progress)
        self.assertTrue(
            "Root Cause 54 (Wave 76+ — Planned" in progress
            or "Root Cause 54 (Wave 76 — Completed" in progress
        )

        helpers = (
            "___conc_still_subtype_needs_scrub",
            "___conc_mark_mskip_sec_action",
            "___conc_key_rest_finish_layout",
            "___conc_rest_pair_tag_addr",
            "___conc_ws_steal_retry_depth_ok",
        )
        self.assertEqual(w75["concPrimitivesSection"], 32)
        self.assertEqual(w75["concPrimitivesLinesAdded"], 93)
        self.assertGreaterEqual(w75["concPrimitivesTotalLines"], 3084)
        self.assertEqual(tuple(w75["concPrimitivesHelpers"]), helpers)
        for sym in helpers:
            self.assertIn(sym, conc_h)

        # Production wiring checks (incl. c8[p4] dual defense-in-depth fix)
        self.assertIn("___FIELD(STRUCTURE,result,0) = ___FAL;", net_inc)
        self.assertIn("___FIELD(STRUCTURE,info,0) = ___FAL;", net_inc)
        self.assertIn("___conc_still_subtype_needs_scrub(", obj_alloc)
        self.assertIn("___conc_mark_mskip_sec_action(", copy_res)
        self.assertIn("mark_resolve_mature_miss_cold(work, hdr_addr)", copy_res)
        self.assertIn("___conc_key_rest_finish_layout(", rest_fast)
        self.assertIn("___WORD_LOAD_RELAXED(&___ps->temp2)", rest_fast)
        self.assertIn("___conc_rest_pair_tag_addr(", rest_fast)
        self.assertTrue(
            "___conc_ws_steal_retry_depth_ok(" in conc_scm
            or "___conc_ws_steal_retry_depth_tiered(" in conc_scm
            or "___conc_ws_steal_raw_retry_single(" in conc_scm
        )

        # Formal verification: Lean 4 #57 (24/24 theorems, 0 sorry) & CBMC #69 (12/12 + 6/6)
        lean_rel = "dev/refactoring/modern-c/models/lean/Wave75StillScrubMarkSecKeyLayoutPairTagWsDepthAndSplit.lean"
        lean_txt = (ROOT / lean_rel).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_txt, re.M))
        lean_thms = (
            "still_scrub_covers_structure",
            "still_scrub_covers_all_plain_pointer_subtypes",
            "still_scrub_skips_foreign_and_leaves",
            "still_scrub_zero_is_immediate",
            "still_scrub_iff_traced",
            "mark_sec_zero_half_disabled",
            "mark_sec_stale_epoch_forces_radix",
            "mark_sec_zero_m1_forces_radix",
            "mark_sec_hit_iff",
            "mark_sec_range_bounded",
            "mark_lru_update_preserves_prev",
            "key_layout_nonpos_oob",
            "key_layout_two_independent_of_req_opt",
            "key_layout_one_zero_req",
            "key_layout_one_nonzero_req",
            "key_layout_bounded",
            "pair_tag_roundtrip",
            "pair_tag_low_bits",
            "pair_tag_stride_monotone",
            "ws_depth_rejects_noop_or_backstep",
            "ws_depth_rejects_empty_after_loss",
            "ws_depth_rejects_multi_peer_storm",
            "ws_depth_matches_retry_slow_floor",
            "penta_split_line_conservation",
        )
        self.assertEqual(len(lean_thms), 24)
        for thm in lean_thms:
            self.assertIn(f"theorem {thm}", lean_txt)
            self.assertIn(f"={thm}=", blueprint)
        self.assertEqual(w75["lean4Model"]["modelIndex"], 57)
        self.assertEqual(w75["lean4Model"]["theorems"], 24)
        self.assertEqual(w75["lean4Model"]["cumulativeModels"], 57)
        self.assertEqual(w75["lean4Model"]["cumulativeTheorems"], 1314)
        self.assertIn(lean_rel, receipt["artifactSha256"])

        cbmc_rel = "dev/refactoring/modern-c/models/cbmc/wave75_still_scrub_mark_sec_key_layout_pair_tag_ws_depth_pso.c"
        cbmc_txt = (ROOT / cbmc_rel).read_text()
        self.assertIn("conc_primitives.h", cbmc_txt)
        mutants = (
            "MUTANT_STILL_SCRUB_SKIPS_STRUCTURE",
            "MUTANT_STILL_SCRUB_LEAVES_SLOT0_GARBAGE",
            "MUTANT_MARK_SEC_IGNORES_STALE_EPOCH",
            "MUTANT_KEY_LAYOUT_CONFLATES_NB1_REQ",
            "MUTANT_PAIR_TAG_DROPS_TAG_BITS",
            "MUTANT_WS_DEPTH_ALLOWS_THIN_OR_STORM",
        )
        for mut in mutants:
            self.assertIn(mut, cbmc_txt)
            self.assertIn(f"={mut}=", blueprint)
        self.assertEqual(w75["cbmcWave75DirectIncludeProductionPso"]["modelIndex"], 69)
        self.assertEqual(w75["cbmcWave75DirectIncludeProductionPso"]["safeChecksPassed"], 12)
        self.assertEqual(w75["cbmcWave75DirectIncludeProductionPso"]["backCompatWaves45To74Rc0"], 30)
        self.assertEqual(w75["cbmcWave75PsoMutants"]["killedCount"], 6)
        self.assertIn(cbmc_rel, receipt["artifactSha256"])

        # Penta lossless split (+3,500L -> 210,516L cumulative)
        splits = [
            ("lib", "_system/equality.scm", "equality", [
                ("predicates-and-fail-checks.scm", 146),
                ("macro-equal-objs.scm", 320),
                ("public-equal-and-eqv.scm", 220),
            ], 686, "db5180c7294147d6f0df4f76dca1cb0f63cf0529c35c348c98ca11c933d8f87d"),
            ("lib", "_nonstd/pathnames.scm", "pathnames", [
                ("uri-and-expand-entry.scm", 146),
                ("default-path-expand.scm", 177),
                ("normalize-core.scm", 157),
                ("normalize-and-components.scm", 162),
            ], 642, "28c7556527dc609bf9b599be3da12fcdb864fbd0b51526bdea1fef01d523bd4f"),
            ("lib", "_nonstd/six-and-codec.scm", "six-and-codec", [
                ("infix-lvalue-and-access.scm", 235),
                ("infix-statement-macros.scm", 168),
                ("compound-and-codec.scm", 210),
            ], 613, "30658a64a571353f8d2755ccb4abfe0c8b4c759e97c6bac699940b483b0c0cf3"),
            ("lib", "_kernel/interrupts-exceptions.scm", "interrupts-exceptions", [
                ("interrupt-vectors-and-handlers.scm", 207),
                ("argument-list-and-exceptions.scm", 257),
                ("cfun-and-conversion-errors.scm", 149),
            ], 613, "9752c772fe7157c1b9ef072caec7a42d0be3708ecc54fe7017886d0d59bf2d8a"),
            ("gsc", "_t-c-1/dump-emit.scm", "dump-emit", [
                ("constants-and-pairs.scm", 215),
                ("subtyped-objects.scm", 250),
                ("procedures-and-decls.scm", 226),
                ("code-blocks.scm", 255),
            ], 946, "a6e159eee2d8eae47a4f6b2d7794c9da4004d91a7f2cf1200772495aaedc12f6"),
        ]
        total_split = 0
        for tree, coord_rel, sub, frags, exp_lines, exp_sha in splits:
            coord_path = ROOT / "vendor/gambit" / tree / coord_rel
            coord_txt = coord_path.read_text()
            self.assertLessEqual(len(coord_txt.splitlines()), 15)
            mk_txt = lib_mk if tree == "lib" else gsc_mk
            buf = b""
            fsum = 0
            parent_rel = coord_rel.rsplit("/", 1)[0]
            for fn, fl in frags:
                self.assertIn(f'(##include "{sub}/{fn}")', coord_txt)
                self.assertIn(f"{parent_rel}/{sub}/{fn}", mk_txt)
                fp = coord_path.parent / sub / fn
                raw = fp.read_bytes()
                if raw.startswith(b";;; Coordinator for "):
                    incs = re.findall(rb'\(##include "([^"]+)"\)', raw)
                    raw = b"".join((fp.parent / i.decode("latin-1")).read_bytes() for i in incs)
                self.assertEqual(len(raw.splitlines()), fl)
                buf += raw
                fsum += fl
            self.assertEqual(fsum, exp_lines)
            self.assertEqual(hashlib.sha256(buf).hexdigest(), exp_sha)
            total_split += fsum
        self.assertEqual(total_split, 3500)
        pm = w75["pentaLosslessModularization"]
        self.assertEqual(pm["totalLinesSplit"], 3500)
        self.assertEqual(pm["cumulativeModularizedLines"], 210516)
        self.assertEqual(pm["totalArm64DisasmBodyLinesIdentical"], 371152)
        self.assertEqual(pm["bodyDiffBytes"], 0)

        # First-try zero-retry 4-track qualification + 50/50 c8[p4] TSan soak
        self.assertTrue(w75["firstTryZeroRetry"])
        self.assertEqual(w75["unifiedMulticoreMatrixAndStress"]["passed"], 890)
        self.assertEqual(w75["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 94)
        self.assertEqual(w75["runtimeAsanUbsanQualification"]["passed"], 144)
        self.assertEqual(w75["runtimeTsanQualification"]["passed"], 145)
        self.assertEqual(w75["runtimeTsanQualification"]["tsanWarnings"], 0)
        self.assertTrue(w75["runtimeTsanQualification"]["c8P4FirstTryOk"])
        self.assertEqual(w75["runtimeTsanQualification"]["c8P4PostFixSoakPassed"], 50)
        self.assertEqual(w75["runtimeTsanQualification"]["c8P4PostFixSoakTotal"], 50)
        self.assertEqual(w75["o1CacheV2"]["totalBundles"], 236)
        self.assertEqual(w75["gerbilV019SpotBootstrap"]["freshO1Count"], 185)
        self.assertEqual(w75["gerbilV019SpotBootstrap"]["oldO1Count"], 0)

        lbo15 = w75["benchmarksAndFlamegraphs"]["lbo15PairP8P12"]
        self.assertEqual(lbo15["wallWins"], 10)
        self.assertAlmostEqual(lbo15["wallGeomean"], 1.0116, places=4)
        self.assertAlmostEqual(lbo15["parRestAllocP12WallSpeedup"], 1.2090, places=4)
        r1 = w75["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5R1"]
        self.assertEqual(r1["medianWins"], 3)
        self.assertAlmostEqual(r1["gambitOverRustMedianGeomean"], 1.3923, places=4)
        r2 = w75["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5R2"]
        self.assertEqual(r2["medianWins"], 5)
        self.assertAlmostEqual(r2["gambitOverRustMedianGeomean"], 1.0377, places=4)
        self.assertAlmostEqual(r2["eightWorkloadMedianGeomean"], 0.7711, places=4)

        self.assertGreaterEqual(len(receipt["artifactSha256"]), 162)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave76_mark_budget_ws_continue_lfq_refresh_shallow_cas_ct_pair_and_split(self) -> None:
        receipt = json.loads(RECEIPT_PATH.read_text())
        blueprint = (
            ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        ).read_text()
        progress = (
            ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        ).read_text()
        conc_h = read_conc_primitives_tree()
        copy_res = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        lib_mk = (ROOT / "vendor/gambit/lib/makefile.in").read_text()
        gsc_mk = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()

        w76 = receipt["verificationResults"][
            "wave76MarkBudgetWsContinueLfqRefreshShallowCasCtPairAndSplit"
        ]
        self.assertIn("* 80. Wave 76:", blueprint)
        self.assertIn("Root Cause 54 (Wave 76 — Completed", progress)
        self.assertTrue(
            "Root Cause 55 (Wave 77+ — Planned" in progress
            or "Root Cause 55 (Wave 77 — Completed" in progress
        )

        helpers = (
            "___conc_mark_budget_fits",
            "___conc_mark_budget_used",
            "___conc_ws_steal_retry_continue",
            "___conc_lfq_ct_refresh_needed",
            "___conc_lfq_deq_shallow_cas_outcome",
            "___conc_ct_set_pair_copy_count",
        )
        self.assertEqual(w76["concPrimitivesSection"], 33)
        self.assertEqual(w76["concPrimitivesLinesAdded"], 110)
        self.assertGreaterEqual(w76["concPrimitivesTotalLines"], 3194)
        self.assertEqual(tuple(w76["concPrimitivesHelpers"]), helpers)
        for sym in helpers:
            self.assertIn(sym, conc_h)

        # Production wiring checks
        self.assertIn("___conc_mark_budget_fits(", copy_res)
        self.assertIn("___conc_mark_budget_used(", copy_res)
        self.assertIn("gc_mark_slow_copy_ctx", copy_res)
        self.assertTrue(
            "___conc_ws_steal_retry_continue(" in conc_scm
            or "___conc_ws_steal_retry_raw_continue(" in conc_scm
        )
        self.assertTrue(
            "___conc_lfq_ct_refresh_needed(" in conc_scm
            or "___conc_lfq_ct_refresh_raw_needed(" in conc_scm
        )
        self.assertTrue(
            "___conc_lfq_deq_shallow_cas_outcome(" in conc_scm
            or "___conc_lfq_deq_shallow_cas_raw_outcome(" in conc_scm
        )
        self.assertTrue(
            "___conc_ct_set_pair_copy_count(" in conc_scm
            or "___conc_ct_set_fast_bytes_ok(" in conc_scm
        )
        self.assertTrue(
            "static ___CONC_NOINLINE int conc_still_vec_slot_wb_already_dirty" in conc_scm
            or "static inline int conc_still_vec_slot_wb_already_dirty" in conc_scm
        )

        # Formal verification: Lean 4 #58 (24/24 theorems, 0 sorry) & CBMC #70 (12/12 + 6/6)
        lean_rel = "dev/refactoring/modern-c/models/lean/Wave76MarkBudgetWsContinueLfqRefreshShallowCasCtPairAndSplit.lean"
        lean_txt = (ROOT / lean_rel).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_txt, re.M))
        lean_thms = (
            "mark_budget_fits_exact_iff",
            "mark_budget_fits_exact_boundary",
            "mark_budget_used_recovers_exact_sum",
            "mark_budget_used_saturates_zero_no_underflow",
            "mark_budget_two_step_equiv_dual_register",
            "ws_continue_rejects_last_iteration",
            "ws_continue_rejects_negative_or_zero_max",
            "ws_continue_rejects_exact_floor_eq",
            "ws_continue_sound_implies_valid_depth",
            "lfq_refresh_bounded_range",
            "lfq_refresh_seal_iff",
            "lfq_refresh_open_requires_stride_and_depth",
            "lfq_refresh_rejects_shallow_depth",
            "lfq_shallow_cas_bounded_range",
            "lfq_shallow_cas_drained_never_empty",
            "lfq_shallow_cas_win_exact",
            "lfq_shallow_cas_empty_strictly_linearizable",
            "lfq_shallow_cas_unbounded_n_unique_winner",
            "ct_pair_count_rejects_odd",
            "ct_pair_count_rejects_oob",
            "ct_pair_count_exact_double",
            "ct_pair_count_sound_if_nonneg",
            "penta_split_exact_line_conservation",
            "penta_split_max_fragment_bounded",
        )
        self.assertEqual(len(lean_thms), 24)
        for thm in lean_thms:
            self.assertIn(f"theorem {thm}", lean_txt)
            self.assertIn(f"={thm}=", blueprint)
        self.assertEqual(w76["lean4Model"]["modelIndex"], 58)
        self.assertEqual(w76["lean4Model"]["theorems"], 24)
        self.assertEqual(w76["lean4Model"]["cumulativeModels"], 58)
        self.assertEqual(w76["lean4Model"]["cumulativeTheorems"], 1338)
        self.assertIn(lean_rel, receipt["artifactSha256"])

        cbmc_rel = "dev/refactoring/modern-c/models/cbmc/wave76_mark_budget_ws_continue_lfq_refresh_shallow_cas_ct_pair_pso.c"
        cbmc_txt = (ROOT / cbmc_rel).read_text()
        self.assertIn("conc_primitives.h", cbmc_txt)
        mutants = (
            "MUTANT_BUDGET_FITS_REJECTS_EXACT",
            "MUTANT_BUDGET_USED_UNDERFLOWS",
            "MUTANT_WS_CONTINUE_ALLOWS_FLOOR_EQ",
            "MUTANT_LFQ_REFRESH_DROPS_DEPTH_GUARD",
            "MUTANT_LFQ_CAS_DRAINED_AS_EMPTY",
            "MUTANT_CT_PAIR_ACCEPTS_ODD_LEN",
        )
        for mut in mutants:
            self.assertIn(mut, cbmc_txt)
            self.assertIn(f"={mut}=", blueprint)
        self.assertEqual(w76["cbmcWave76DirectIncludeProductionPso"]["modelIndex"], 70)
        self.assertEqual(w76["cbmcWave76DirectIncludeProductionPso"]["safeChecksPassed"], 12)
        self.assertEqual(w76["cbmcWave76DirectIncludeProductionPso"]["backCompatWaves45To75Rc0"], 31)
        self.assertEqual(w76["cbmcWave76PsoMutants"]["killedCount"], 6)
        self.assertIn(cbmc_rel, receipt["artifactSha256"])

        # Penta lossless split (+3,538L -> 214,054L cumulative)
        splits = [
            ("gsc", "_t-c-2/gvm-lower.scm", "gvm-lower", [
                ("labels-and-entry.scm", 276),
                ("returns-and-copy.scm", 197),
                ("closures-and-block-checks.scm", 151),
                ("switches-and-jumps.scm", 285),
            ], 909, "634a2c945ab824470e44a5fca476bbe0bfc206eae94029ad3be318719a179afd"),
            ("gsc", "_t-c-2/prim-generators.scm", "prim-generators", [
                ("alloc-and-vector-prims.scm", 249),
                ("small-alloc-and-simp.scm", 171),
                ("fold-and-ifjump.scm", 207),
                ("test-and-dispatch-prims.scm", 218),
            ], 845, "9a7835ee7f771c5f01eb1effd6504d72630ec14590b12567c61c1add78a808c1"),
            ("gsc", "_t-c-2/code-emit-state.scm", "code-emit-state", [
                ("state-and-ssb-reserve.scm", 229),
                ("ssb-prealloc-and-admission.scm", 225),
                ("pending-writes-and-emit.scm", 237),
            ], 691, "f8a4d0ea9aaef0cfe259a5cd890f46db8e3eb1c924c3086aa771a3cc88e054c1"),
            ("lib", "_num/fixnum-ops.scm", "fixnum-ops", [
                ("comparisons-and-internal-add.scm", 191),
                ("arithmetic-and-bitwise-nary.scm", 188),
                ("shifts-bits-and-modular.scm", 188),
            ], 567, "bd4bed1b7d4f7904ebcab7b05408f23636d615afc4d96123da19ae0b460316eb"),
            ("lib", "_kernel/symbols-foreign-env.scm", "symbols-foreign-env", [
                ("symbols-and-foreign-core.scm", 173),
                ("foreign-release-and-stats.scm", 175),
                ("times-env-and-command-line.scm", 178),
            ], 526, "1024aa5d3671acbd0e004e3a7bba1a86ccd7a0141ae80e4cc24d2072920cb2e6"),
        ]
        total_split = 0
        for tree, coord_rel, sub, frags, exp_lines, exp_sha in splits:
            coord_path = ROOT / "vendor/gambit" / tree / coord_rel
            coord_txt = coord_path.read_text()
            self.assertLessEqual(len(coord_txt.splitlines()), 15)
            mk_txt = lib_mk if tree == "lib" else gsc_mk
            buf = b""
            fsum = 0
            parent_rel = coord_rel.rsplit("/", 1)[0]
            for fn, fl in frags:
                self.assertIn(f'(##include "{sub}/{fn}")', coord_txt)
                self.assertIn(f"{parent_rel}/{sub}/{fn}", mk_txt)
                fp = coord_path.parent / sub / fn
                raw = fp.read_bytes()
                if raw.startswith(b";;; Coordinator for "):
                    incs = re.findall(rb'\(##include "([^"]+)"\)', raw)
                    raw = b"".join((fp.parent / i.decode("latin-1")).read_bytes() for i in incs)
                self.assertEqual(len(raw.splitlines()), fl)
                buf += raw
                fsum += fl
            self.assertEqual(fsum, exp_lines)
            self.assertEqual(hashlib.sha256(buf).hexdigest(), exp_sha)
            total_split += fsum
        self.assertEqual(total_split, 3538)
        pm = w76["pentaLosslessModularization"]
        self.assertEqual(pm["totalLinesSplit"], 3538)
        self.assertEqual(pm["cumulativeModularizedLines"], 214054)
        self.assertEqual(pm["totalArm64DisasmBodyLinesIdentical"], 625204)
        self.assertEqual(pm["bodyDiffBytes"], 0)

        # First-try zero-retry 4-track qualification + Gerbil v0.19 clean stage0
        self.assertTrue(w76["firstTryZeroRetry"])
        self.assertEqual(w76["unifiedMulticoreMatrixAndStress"]["passed"], 904)
        self.assertEqual(w76["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 96)
        self.assertEqual(w76["runtimeAsanUbsanQualification"]["passed"], 146)
        self.assertEqual(w76["runtimeTsanQualification"]["passed"], 147)
        self.assertEqual(w76["runtimeTsanQualification"]["tsanWarnings"], 0)
        self.assertTrue(w76["runtimeTsanQualification"]["c8P4FirstTryOk"])
        self.assertEqual(w76["o1CacheV2"]["totalBundles"], 239)
        self.assertEqual(w76["gerbilV019SpotBootstrap"]["freshO1Count"], 185)
        self.assertEqual(w76["gerbilV019SpotBootstrap"]["oldO1Count"], 0)

        lbo5 = w76["benchmarksAndFlamegraphs"]["lbo5PairP1P4P8P12"]
        self.assertEqual(lbo5["wallWins"], 19)
        self.assertAlmostEqual(lbo5["wallGeomean"], 1.0101, places=4)
        self.assertAlmostEqual(lbo5["cpuMsGeomean"], 1.0128, places=4)
        lbo15 = w76["benchmarksAndFlamegraphs"]["lbo15PairP8P12"]
        self.assertEqual(lbo15["wallWins"], 7)
        self.assertAlmostEqual(lbo15["wallGeomean"], 1.0041, places=4)
        self.assertAlmostEqual(lbo15["htMpmcPipelineP12WallSpeedup"], 1.0550, places=4)
        r1 = w76["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5R1"]
        self.assertEqual(r1["medianWins"], 5)
        self.assertAlmostEqual(r1["gambitOverRustMedianGeomean"], 1.2257, places=4)
        r2 = w76["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5R2"]
        self.assertEqual(r2["medianWins"], 5)
        self.assertAlmostEqual(r2["gambitOverRustMedianGeomean"], 1.0638, places=4)
        self.assertAlmostEqual(r2["gambitOverRustPairedMedianGeomean"], 1.0417, places=4)
        self.assertAlmostEqual(r2["eightWorkloadPairedMedianGeomean"], 0.7894, places=4)

        self.assertGreaterEqual(len(receipt["artifactSha256"]), 164)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave77_mark_budget_init_mru_ws_tight_tiered_lfq_store_and_hepta_split(self) -> None:
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        w77 = receipt["verificationResults"][
            "wave77MarkBudgetInitMruWsTightTieredLfqStoreAndSplit"
        ]
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (
            ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        ).read_text()
        conc_h = read_conc_primitives_tree()
        copy_res = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        lib_mk = (ROOT / "vendor/gambit/lib/makefile.in").read_text()

        self.assertIn("* 81. Wave 77:", blueprint)
        self.assertIn("Root Cause 55 (Wave 77 — Completed", progress)
        self.assertTrue(
            "Root Cause 56 (Wave 78+ — Planned" in progress
            or "Root Cause 56 (Wave 78 — Completed" in progress
        )

        helpers = (
            "___conc_mark_budget_init",
            "___conc_mark_census_mru_shift_needed",
            "___conc_ws_steal_retry_backoff_shift_tight",
            "___conc_ws_steal_retry_spins_tight",
            "___conc_ws_steal_retry_depth_tiered",
            "___conc_lfq_ct_refresh_store_val",
        )
        self.assertEqual(w77["concPrimitivesSection"], 34)
        self.assertEqual(w77["concPrimitivesLinesAdded"], 113)
        self.assertGreaterEqual(w77["concPrimitivesTotalLines"], 3307)
        self.assertEqual(tuple(w77["concPrimitivesHelpers"]), helpers)
        for sym in helpers:
            self.assertIn(sym, conc_h)

        # Production wiring checks
        self.assertIn("___conc_mark_budget_init(", copy_res)
        self.assertIn("___conc_mark_census_mru_shift_needed(", copy_res)
        self.assertIn("gc_mark_budget_exceeded_cold", copy_res)
        self.assertIn("gc_mark_budget_flush", copy_res)
        self.assertTrue(
            "___conc_ws_steal_retry_spins_tight(" in conc_scm
            or "___conc_ws_steal_retry_spins_unified(" in conc_scm
            or "___conc_ws_steal_retry_spins_premax(" in conc_scm
        )
        self.assertTrue(
            "___conc_ws_retry_backoff_spins_uniform(" in conc_scm
            or "___conc_ws_steal_retry_spins_unified(" in conc_scm
            or "___conc_ws_steal_retry_spins_premax(" in conc_scm
        )
        self.assertTrue(
            "___conc_ws_steal_retry_depth_tiered(" in conc_scm
            or "___conc_ws_steal_raw_retry_single(" in conc_scm
        )
        self.assertIn("___conc_lfq_ct_refresh_store_val(", conc_scm)
        self.assertIn("%ws-steal-retry-raw-inline!", conc_scm)

        # Formal verification: Lean 4 #59 (24/24 theorems, 0 sorry) & CBMC #71 (12/12 + 6/6)
        lean_rel = "dev/refactoring/modern-c/models/lean/Wave77MarkBudgetInitMruWsTightTieredLfqStoreAndSplit.lean"
        lean_txt = (ROOT / lean_rel).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_txt, re.M))
        lean_thms = (
            "markBudgetInit_zero_when_le",
            "markBudgetInit_le_dest",
            "markBudgetInit_conservation",
            "markBudgetInit_monotone_dest",
            "markCensusMruShift_zero_false",
            "markCensusMruShift_same_false",
            "markCensusMruShift_distinct_nonzero",
            "wsBackoffShiftTight_bounds",
            "wsBackoffShiftTight_monotone",
            "wsBackoffShiftTight_step_below_wide",
            "wsBackoffSpinsTight_bounds_global",
            "wsBackoffSpinsTight_bounds_severe",
            "wsBackoffSpinsTight_bounds_moderate",
            "wsBackoffSpinsTight_uniform_period",
            "wsBackoffSpinsTight_surjective_slot",
            "wsRetryDepthTiered_range",
            "wsRetryDepthTiered_empty_reject",
            "wsRetryDepthTiered_storm_reject",
            "wsRetryDepthTiered_single_exact",
            "wsRetryDepthTiered_dual_exact",
            "lfqCtRefreshStoreVal_strict_monotone",
            "lfqCtRefreshStoreVal_preserves_sealed_drained",
            "lfqCtRefreshStoreVal_composes_refresh_needed",
            "hepta_split_line_conservation",
        )
        self.assertEqual(len(lean_thms), 24)
        for thm in lean_thms:
            self.assertIn(f"theorem {thm}", lean_txt)
            self.assertIn(f"={thm}=", blueprint)
        self.assertEqual(w77["lean4Model"]["modelIndex"], 59)
        self.assertEqual(w77["lean4Model"]["theorems"], 24)
        self.assertEqual(w77["lean4Model"]["cumulativeModels"], 59)
        self.assertEqual(w77["lean4Model"]["cumulativeTheorems"], 1362)
        self.assertIn(lean_rel, receipt["artifactSha256"])

        cbmc_rel = "dev/refactoring/modern-c/models/cbmc/wave77_mark_budget_init_mru_ws_tight_tiered_lfq_store_pso.c"
        cbmc_txt = (ROOT / cbmc_rel).read_text()
        self.assertIn("conc_primitives.h", cbmc_txt)
        mutants = (
            "MUTANT_BUDGET_INIT_UNDERFLOWS",
            "MUTANT_MRU_SHIFT_ALLOWS_ZERO",
            "MUTANT_WS_SHIFT_TIGHT_EXCEEDS_5",
            "MUTANT_WS_SPINS_TIGHT_CLAMPS_PILEUP",
            "MUTANT_WS_DEPTH_TIERED_ALLOWS_STORM3",
            "MUTANT_LFQ_STORE_OVERWRITES_SEALED",
        )
        for mut in mutants:
            self.assertIn(mut, cbmc_txt)
            self.assertIn(f"={mut}=", blueprint)
        self.assertEqual(w77["cbmcWave77DirectIncludeProductionPso"]["modelIndex"], 71)
        self.assertEqual(w77["cbmcWave77DirectIncludeProductionPso"]["safeChecksPassed"], 12)
        self.assertEqual(w77["cbmcWave77DirectIncludeProductionPso"]["backCompatWaves45To76Rc0"], 32)
        self.assertEqual(w77["cbmcWave77PsoMutants"]["killedCount"], 6)
        self.assertIn(cbmc_rel, receipt["artifactSha256"])

        # Hepta pure-lib lossless split (+3,452L -> 217,506L cumulative)
        splits = [
            ("_eval/context-top.scm", "context-top", [
                ("scope-and-ctx.scm", 178),
                ("module-and-top.scm", 176),
                ("namespace-and-expr.scm", 173),
            ], 527, "1fd6e999ec040aafebd74df3f059dc1b2c99dcc8668252d3c40388619ac98103"),
            ("_eval/code-source.scm", "code-source", [
                ("exceptions-and-code.scm", 107),
                ("source-objects.scm", 198),
                ("desourcify-and-locat.scm", 203),
            ], 508, "84f0d5b606ea9b8a5593526088bb7ef5e4c2b6166ebd09f8d2a7ee1c9762dfa0"),
            ("_nonstd/syntax-and-errors.scm", "syntax-and-errors", [
                ("templates-and-errors.scm", 154),
                ("parameterize-build.scm", 169),
                ("cond-expand-build.scm", 177),
            ], 500, "6fc95609dcc594dbfffa6874d815f842fb1a9e13c3b7ec686091103350e9ef18"),
            ("_repl/trace-step.scm", "trace-step", [
                ("entry-hooks.scm", 171),
                ("step-and-trace.scm", 162),
                ("handlers-and-settings.scm", 160),
            ], 493, "66cded4d5c221ac28818cb47dc2849b30ae83d6387ca00afa57bb285c231e509"),
            ("_nonstd/file-and-os-info.scm", "file-and-os-info", [
                ("file-info-core.scm", 160),
                ("file-info-accessors.scm", 167),
                ("user-and-group-info.scm", 165),
            ], 492, "8191a99046b7f870ea7f4b87947755f04baf1f6685fd9b112b78a71adacf6423"),
            ("_repl/channels.scm", "channels", [
                ("thread-repl-channels.scm", 136),
                ("channel-dispatch.scm", 140),
                ("channel-ports.scm", 197),
            ], 473, "090fa77a6ee83bd597d1436ef5c3558af554b7351b240547fd75a1ae8598593c"),
            ("_kernel/io-primitives.scm", "io-primitives", [
                ("device-stream-ops.scm", 151),
                ("device-udp-and-net.scm", 152),
                ("port-codec-and-file.scm", 156),
            ], 459, "bbde4768443c1fc79d844920f01cc1d92b53c4835cd3b9ed106010600905223a"),
        ]
        total_split = 0
        for coord_rel, sub, frags, exp_lines, exp_sha in splits:
            coord_path = ROOT / "vendor/gambit/lib" / coord_rel
            coord_txt = coord_path.read_text()
            self.assertLessEqual(len(coord_txt.splitlines()), 15)
            buf = b""
            fsum = 0
            parent_rel = coord_rel.rsplit("/", 1)[0]
            for fn, fl in frags:
                self.assertIn(f'(##include "{sub}/{fn}")', coord_txt)
                self.assertIn(f"{parent_rel}/{sub}/{fn}", lib_mk)
                fp = coord_path.parent / sub / fn
                raw = fp.read_bytes()
                if raw.startswith(b";;; Coordinator for "):
                    incs = re.findall(rb'\(##include "([^"]+)"\)', raw)
                    raw = b"".join((fp.parent / i.decode("latin-1")).read_bytes() for i in incs)
                self.assertEqual(len(raw.splitlines()), fl)
                buf += raw
                fsum += fl
            self.assertEqual(fsum, exp_lines)
            self.assertEqual(hashlib.sha256(buf).hexdigest(), exp_sha)
            total_split += fsum
        self.assertEqual(total_split, 3452)
        hm = w77["heptaLosslessModularization"]
        self.assertEqual(hm["totalLinesSplit"], 3452)
        self.assertEqual(hm["totalFragments"], 21)
        self.assertEqual(hm["cumulativeModularizedLines"], 217506)
        self.assertEqual(hm["totalArm64DisasmBodyLinesIdentical"], 504320)
        self.assertEqual(hm["bodyDiffBytes"], 0)

        # First-try zero-retry 4-track qualification + Gerbil v0.19 clean stage0
        self.assertTrue(w77["firstTryZeroRetry"])
        self.assertEqual(w77["unifiedMulticoreMatrixAndStress"]["passed"], 918)
        self.assertEqual(w77["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 98)
        self.assertEqual(w77["runtimeAsanUbsanQualification"]["passed"], 148)
        self.assertEqual(w77["runtimeTsanQualification"]["passed"], 149)
        self.assertEqual(w77["runtimeTsanQualification"]["tsanWarnings"], 0)
        self.assertTrue(w77["runtimeTsanQualification"]["c8P4FirstTryOk"])
        self.assertEqual(w77["o1CacheV2"]["totalBundles"], 242)
        self.assertEqual(w77["gerbilV019SpotBootstrap"]["freshO1Count"], 185)
        self.assertEqual(w77["gerbilV019SpotBootstrap"]["oldO1Count"], 0)

        lbo5 = w77["benchmarksAndFlamegraphs"]["lbo5PairP1P4P8P12V2"]
        self.assertEqual(lbo5["wallWins"], 20)
        self.assertAlmostEqual(lbo5["wallGeomean"], 1.0063, places=4)
        self.assertAlmostEqual(lbo5["cpuMsGeomean"], 1.0038, places=4)
        lbo15 = w77["benchmarksAndFlamegraphs"]["lbo15PairP8P12V2R2"]
        self.assertEqual(lbo15["wallWins"], 9)
        self.assertAlmostEqual(lbo15["wallGeomean"], 1.0125, places=4)
        self.assertAlmostEqual(lbo15["gcGeomean"], 1.0018, places=4)
        self.assertAlmostEqual(lbo15["cpuMsGeomean"], 1.0356, places=4)
        r4 = w77["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5V2R4"]
        self.assertEqual(r4["medianWins"], 6)
        self.assertAlmostEqual(r4["gambitOverRustMedianGeomean"], 1.0492, places=4)
        self.assertAlmostEqual(r4["eightWorkloadMedianGeomean"], 0.7999, places=4)
        self.assertAlmostEqual(r4["parOldgenChurnLiveMedianRatio"], 0.9988, places=4)

        self.assertGreaterEqual(len(receipt["artifactSha256"]), 166)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave78_scan_batch_bitwise_gc_acq_lfq_seg_rest_and_hepta_split(self) -> None:
        """Wave 78 (RC 56): Pre-existing kernel finalizer/will-registry acquire-release
        TSan fix, bitwise 2-bit word-batch scan validation, straight-line rest tail-3
        host, direct LFQ slow-step outlining, and hepta 0B split (+3,513L -> 221,019L)."""
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org").read_text()

        self.assertIn("* 82. Wave 78:", blueprint)
        self.assertIn("Root Cause 56 (Wave 78 — Completed)", progress)
        self.assertTrue(
            "Root Cause 57 (Wave 79+ — Planned" in progress
            or "Root Cause 57 (Wave 79 — Completed)" in progress
        )

        # P1: conc_primitives.h Section 35 (7 pure inline C23 helpers)
        conc_hdr = read_conc_primitives_tree()
        for sym in (
            "___conc_scan_batch_done_mask",
            "___conc_scan_batch_all_ready",
            "___conc_scan_batch_unpub_mask",
            "___conc_scan_batch_commit_mask",
            "___conc_scan_batch_dup_mask",
            "___conc_lfq_seg_advance_action",
            "___conc_cas_list_retry_action",
        ):
            self.assertIn(sym, conc_hdr)

        # P2: Acquire-release loaders in lib/_kernel/gc-and-vm.scm
        gcvm = (ROOT / "vendor/gambit/lib/_kernel/gc-and-vm.scm").read_text()
        self.assertIn("(define-prim (##gc-finalizing-threads-load)", gcvm)
        self.assertIn("(define-prim (##final-will-registry-load)", gcvm)
        self.assertIn("___WORD_LOAD_ACQUIRE(", gcvm)
        self.assertNotIn("(##vector-ref ##gc-finalizing-threads 0))\n", gcvm.split("(else")[0])

        # P3: Bitwise scan-batch validation in object-scanning.inc (no all_shift / b_shift)
        obj_scan = (ROOT / "vendor/gambit/lib/_mem/object-scanning.inc").read_text()
        self.assertIn("___conc_scan_batch_done_mask(", obj_scan)
        self.assertIn("___conc_scan_batch_all_ready(", obj_scan)
        self.assertIn("___conc_scan_batch_unpub_mask(", obj_scan)
        self.assertIn("___conc_scan_batch_commit_mask(", obj_scan)
        self.assertIn("___conc_scan_batch_dup_mask(", obj_scan)
        self.assertNotIn("unsigned char all_shift[", obj_scan)
        self.assertNotIn("unsigned char b_shift[", obj_scan)

        # P4: Outlined rest slow host + decoupled stp in rest-fast-hosts.inc
        rest_fast = (ROOT / "vendor/gambit/lib/_setup/rest-fast-hosts.inc").read_text()
        self.assertIn("___rest_fast_get_rest_slow(", rest_fast)

        # P5: Direct C lfq_deq_slow_step + %lfq-deq-slow-loop! in concurrent.scm
        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        self.assertIn("lfq_deq_slow_step", conc_scm)
        self.assertIn("___conc_lfq_seg_advance_action(", conc_scm)
        self.assertIn("%lfq-deq-slow-loop!", conc_scm)
        self.assertIn("(define (%lfq-deq-slow! hc)", conc_scm)

        # Receipt structure & Lean 4 #60 / CBMC #72 formal verification
        w78 = receipt["verificationResults"]["wave78ScanBatchBitwiseGcAcqLfqSegRestAndHeptaSplit"]
        lean_rel = w78["lean4UnboundedNProof"]["model"]
        cbmc_rel = w78["cbmcPsoVerification"]["model"]
        self.assertIn(lean_rel, receipt["artifactSha256"])
        self.assertIn(cbmc_rel, receipt["artifactSha256"])
        lean_txt = (ROOT / lean_rel).read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_txt, re.M))
        self.assertEqual(w78["lean4UnboundedNProof"]["publicTheorems"], 24)
        self.assertEqual(w78["lean4UnboundedNProof"]["cumulativeLeanFiles"], 60)
        self.assertEqual(w78["lean4UnboundedNProof"]["cumulativeLeanTheorems"], 1386)
        for thm in (
            "scan_batch_even_mask_iff_and_odd_zero",
            "scan_batch_done_mask_disjoint",
            "scan_batch_done_mask_shr_roundtrip",
            "scan_batch_unpub_commit_disjoint",
            "scan_batch_unpub_dup_disjoint",
            "scan_batch_commit_dup_disjoint",
            "scan_batch_three_way_partition",
            "scan_batch_unpub_lane_iff",
            "scan_batch_commit_lane_iff",
            "scan_batch_dup_lane_iff",
            "scan_batch_all_ready_iff_zero_unpub_and_dup",
            "scan_batch_all_ready_iff_commit_eq_done",
            "scan_batch_all_ready_binary",
            "scan_batch_body_shift_exact",
            "lfq_seg_advance_bounded",
            "lfq_seg_advance_invalid_cap_empty",
            "lfq_seg_advance_negative_reloads",
            "lfq_seg_advance_in_range_stays",
            "lfq_seg_advance_closed_next_dispatch",
            "cas_list_retry_bounded",
            "cas_list_enter_prevents_reentry",
            "cas_list_leave_idempotent_when_absent",
            "cas_list_persistent_update_exact",
            "wave78_split_totals_exact",
        ):
            self.assertIn(f"theorem {thm}", lean_txt)
        cbmc_txt = (ROOT / cbmc_rel).read_text()
        self.assertIn('#include "conc_primitives.h"', cbmc_txt)
        self.assertEqual(w78["cbmcPsoVerification"]["safeChecksPassed"], 12)
        self.assertEqual(w78["cbmcPsoVerification"]["negativeMutantsKilled"], 6)
        self.assertEqual(w78["cbmcPsoVerification"]["backCompatModelsPassed"], 33)
        self.assertEqual(w78["cbmcPsoVerification"]["cumulativeCbmcModels"], 72)

        # P6: 7-file, 21-fragment byte-exact split check (+3,513L -> 221,019L)
        gsc_mk = (ROOT / "vendor/gambit/gsc/makefile.in").read_text()
        lib_mk = (ROOT / "vendor/gambit/lib/makefile.in").read_text()
        split_specs = [
            ("gsc", "_t-c-1/heap-objects.scm", "heap-objects", [
                ("rsrc-tables.scm", 185), ("rsrc-validation.scm", 185),
                ("proc-and-link-info.scm", 142), ("module-linking.scm", 225),
            ], 737, "5a5101b541321667d71c3b67c471a1ccba852cee15888646693174480f962637"),
            ("gsc", "_t-c-1/host-planner.scm", "host-planner", [
                ("host-limits.scm", 90), ("cfg-host-plan.scm", 206),
                ("proc-host-and-scope.scm", 205), ("linkfile-dump.scm", 223),
            ], 724, "e815110052bf89ba59f7395a5ad7eb3755e9fc898c97507e0c5a3cb9874430c5"),
            ("gsc", "_t-c-1/c-code-writer.scm", "c-code-writer", [
                ("tags-and-macros.scm", 194), ("literals-and-ids.scm", 201),
            ], 395, "db745a081819722059a2e1b6e7697b4743a5b65368db98d133ea96c7ae5423f4"),
            ("gsc", "_t-c-1/target-params.scm", "target-params", [
                ("abi-and-limits.scm", 192), ("target-state-and-opts.scm", 190),
            ], 382, "5a7684a77b70bddbfe1bee9ed9b297014f5072888aa59c263c30756bc7316099"),
            ("lib", "_nonstd/filesystem.scm", "filesystem", [
                ("dirs-and-fifos.scm", 141), ("links-and-delete.scm", 142),
                ("tree-and-c-ids.scm", 152),
            ], 435, "901d0c776d3a8df1e8a118b36fea1e9ab17b1245d30f34bb58b16e133aa33f32"),
            ("lib", "_repl/tools-server.scm", "tools-server", [
                ("help-and-gambdoc.scm", 93), ("apropos-and-stats.scm", 184),
                ("time-and-server.scm", 147),
            ], 424, "8c8275773ef39ac1483b822c66147149d275c1566f6f48e71abd005ba1fd3b1c"),
            ("lib", "_module/compile-install-load.scm", "compile-install-load", [
                ("compile-mod.scm", 201), ("build-and-install.scm", 107),
                ("search-load-trace.scm", 108),
            ], 416, "1836f7a3fc5d61862e56b14ced31417fdaa8f09467e7586f40e77fcb1fa13066"),
        ]
        total_split_lines = 0
        for base, coord_rel, sub, frags, exp_lines, exp_sha in split_specs:
            coord_p = ROOT / "vendor/gambit" / base / coord_rel
            coord_txt = coord_p.read_text()
            parent_dir = str(Path(coord_rel).parent)
            mk_txt = gsc_mk if base == "gsc" else lib_mk
            concat = b""
            f_lines = 0
            for fn, fl in frags:
                self.assertIn(f'(##include "{sub}/{fn}")', coord_txt)
                self.assertIn(f"{parent_dir}/{sub}/{fn}", mk_txt)
                fp = coord_p.parent / sub / fn
                raw = fp.read_bytes()
                self.assertEqual(len(raw.splitlines()), fl)
                f_lines += fl
                concat += raw
            self.assertEqual(f_lines, exp_lines)
            self.assertEqual(hashlib.sha256(concat).hexdigest(), exp_sha)
            total_split_lines += f_lines
        self.assertEqual(total_split_lines, 3513)

        hm = w78["heptaZeroByteModularization"]
        self.assertEqual(hm["totalLines"], 3513)
        self.assertEqual(hm["totalFragments"], 21)
        self.assertEqual(hm["cumulativeModularizedLines"], 221019)
        self.assertEqual(hm["totalArm64DisasmBodyLinesIdentical"], 493818)
        self.assertEqual(hm["bodyDiffBytes"], 0)

        # Qualification & benchmarks
        self.assertEqual(w78["unifiedMulticoreMatrixAndStress"]["passed"], 932)
        self.assertEqual(w78["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 100)
        self.assertEqual(w78["runtimeAsanUbsanQualification"]["passed"], 150)
        self.assertEqual(w78["runtimeAsanUbsanQualification"]["initialRunPassed"], 149)
        self.assertEqual(w78["runtimeAsanUbsanQualification"]["wave23StressRerunPassed"], 70)
        self.assertEqual(w78["runtimeTsanQualification"]["passed"], 151)
        self.assertEqual(w78["runtimeTsanQualification"]["tsanWarnings"], 0)
        self.assertTrue(w78["runtimeTsanQualification"]["c8P4FirstTryOk"])
        self.assertEqual(w78["runtimeTsanQualification"]["c8ConsecutivePostW75Clean"], 54)
        self.assertEqual(w78["o1CacheV2"]["totalBundles"], 245)
        self.assertEqual(w78["gerbilV019SpotBootstrap"]["freshO1Count"], 185)
        self.assertEqual(w78["gerbilV019SpotBootstrap"]["oldO1Count"], 0)

        lbo5 = w78["benchmarksAndFlamegraphs"]["lbo5PairP1P4P8P12"]
        self.assertEqual(lbo5["wallWins"], 18)
        self.assertAlmostEqual(lbo5["wallGeomean"], 1.0036, places=4)
        self.assertAlmostEqual(lbo5["gcGeomean"], 1.0279, places=4)
        lbo15 = w78["benchmarksAndFlamegraphs"]["lbo15PairP8P12R2"]
        self.assertEqual(lbo15["wallWins"], 7)
        self.assertAlmostEqual(lbo15["wallGeomean"], 1.0002, places=4)
        r2 = w78["benchmarksAndFlamegraphs"]["rustVsGambitInterleavedAbBaW12R5R2"]
        self.assertEqual(r2["medianWins"], 6)
        self.assertAlmostEqual(r2["gambitOverRustMedianGeomean"], 1.0374, places=4)
        self.assertAlmostEqual(r2["eightWorkloadMedianGeomean"], 0.7720, places=4)
        self.assertAlmostEqual(r2["parOldgenChurnLiveMedianRatio"], 0.9793, places=4)
        self.assertAlmostEqual(r2["htMpmcPipelinePairedMedianRatio"], 3.9808, places=4)

        self.assertGreaterEqual(len(receipt["artifactSha256"]), 168)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave79_afs_meta_key_rest_srfi230_lfq_and_hepta_split(self) -> None:
        """Wave 79 (RC 57): Packed 64-bit arena fast-state metadata (-30.9% GC
        collector spills), zero-call key+rest tail-branch outlining, unified
        multi-host SRFI-230 fast order dispatch (-37.1%), LFQ fast dequeue
        deduplication, and hepta 0B split (+3,429L -> 224,448L)."""
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        blueprint = (ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org").read_text()
        progress = (ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org").read_text()

        self.assertIn("* 83. Wave 79:", blueprint)
        self.assertIn("Root Cause 57 (Wave 79 — Completed)", progress)
        self.assertTrue(
            "Root Cause 58 (Wave 80+ — Planned" in progress
            or "Root Cause 58 (Wave 80 — Completed)" in progress
        )

        # Section 36 pure inline C23 helpers
        conc_hdr = read_conc_primitives_tree()
        for sym in (
            "___conc_afs_meta_pack",
            "___conc_afs_meta_last_card",
            "___conc_afs_meta_set_last_card",
            "___conc_afs_meta_priv_lo",
            "___conc_afs_meta_set_priv_lo",
            "___conc_afs_meta_dest_off",
            "___conc_afs_meta_single_worker",
            "___conc_key_rest_fast2_complete",
            "___conc_key_rest_pack_meta",
            "___conc_key_rest_meta_m",
            "___conc_key_rest_meta_seen",
            "___conc_key_rest_meta_nb_key",
            "___conc_atomic_order_fast_code",
            "___conc_lfq_slot_state",
        ):
            self.assertIn(sym, conc_hdr)

        # Runtime integration anchors
        copy_res = (ROOT / "vendor/gambit/lib/_mem/copy-reservations.inc").read_text()
        for sym in (
            "___conc_afs_meta_pack(",
            "___conc_afs_meta_last_card(afs.meta)",
            "___conc_afs_meta_set_last_card(afs.meta",
            "___conc_afs_meta_priv_lo(afs.meta)",
            "___conc_afs_meta_set_priv_lo(",
            "___conc_afs_meta_dest_off(afs.meta)",
            "___conc_afs_meta_single_worker(afs.meta)",
        ):
            self.assertIn(sym, copy_res)

        rest_fast = (ROOT / "vendor/gambit/lib/_setup/rest-fast-hosts.inc").read_text()
        for sym in (
            "___rest_fast_key_rest_finish_cold",
            "___rest_fast_key_rest_tail3_cold",
            "___conc_key_rest_fast2_complete(",
            "___conc_key_rest_pack_meta(",
            "___conc_key_rest_meta_m(",
            "___conc_key_rest_meta_seen(",
            "___conc_key_rest_meta_nb_key(",
        ):
            self.assertIn(sym, rest_fast)

        srfi230 = (ROOT / "vendor/gambit/lib/srfi/230/230.scm").read_text()
        self.assertTrue(
            "../../conc_primitives.h" in srfi230
            or "../../_conc/kernel_rest.h" in srfi230
        )
        self.assertIn("___conc_atomic_order_fast_code(", srfi230)

        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        for sym in ("___conc_lfq_slot_state(", "goto do_faa;", "finish_val:"):
            self.assertIn(sym, conc_scm)

        w79 = receipt["verificationResults"]["wave79AfsMetaKeyRestSrfi230LfqAndHeptaSplit"]
        self.assertEqual(w79["wave"], 79)
        self.assertEqual(w79["rootCause"], 57)
        self.assertEqual(w79["concPrimitivesSection"], 36)
        self.assertEqual(w79["concPrimitivesLines"], 3545)

        # Formal verification: Lean 4 #61 & CBMC PSO #73
        lean_p = ROOT / w79["lean4UnboundedNProof"]["model"]
        lean_txt = lean_p.read_text()
        self.assertEqual(
            hashlib.sha256(lean_p.read_bytes()).hexdigest(),
            receipt["artifactSha256"][w79["lean4UnboundedNProof"]["model"]],
        )
        self.assertEqual(w79["lean4UnboundedNProof"]["publicTheorems"], 24)
        self.assertEqual(w79["lean4UnboundedNProof"]["sorryCount"], 0)
        self.assertEqual(w79["lean4UnboundedNProof"]["cumulativeLeanFiles"], 61)
        self.assertEqual(w79["lean4UnboundedNProof"]["cumulativeLeanTheorems"], 1410)
        self.assertEqual(
            sum(1 for ln in lean_txt.splitlines() if ln.startswith("theorem ")),
            24,
        )
        self.assertNotIn("sorry", lean_txt)

        cbmc_p = ROOT / w79["cbmcPsoVerification"]["model"]
        cbmc_txt = cbmc_p.read_text()
        self.assertEqual(
            hashlib.sha256(cbmc_p.read_bytes()).hexdigest(),
            receipt["artifactSha256"][w79["cbmcPsoVerification"]["model"]],
        )
        self.assertIn("vendor/gambit/lib/conc_primitives.h", cbmc_txt)
        self.assertEqual(w79["cbmcPsoVerification"]["safeProperties"], 12)
        self.assertEqual(w79["cbmcPsoVerification"]["negativeMutantsKilled"], 6)
        self.assertTrue(w79["cbmcPsoVerification"]["negativeMutantsVerifiedUnderFullProp0"])
        self.assertEqual(w79["cbmcPsoVerification"]["backCompatModelsPassed"], 34)
        self.assertEqual(w79["cbmcPsoVerification"]["cumulativeCbmcModels"], 73)

        # Hepta lossless 0-byte-diff modularization (+3,429L -> 224,448L)
        lib_mk = (ROOT / "vendor/gambit/lib/makefile.in").read_text()
        split_specs = [
            (
                "lib/_repl/loop-core/repl-dispatch-and-eval.scm",
                "_repl/loop-core",
                "repl-dispatch-and-eval",
                523,
                "e8071588404215507b381ed389052073ea9a20e48cc5a46fae9c67ea43337cee",
                [("cmds-no-args.scm", 189), ("cmds-one-arg-and-alloc.scm", 163), ("exc-proc-and-locat.scm", 171)],
            ),
            (
                "lib/_repl/loop-core/value-format-and-debug-io.scm",
                "_repl/loop-core",
                "value-format-and-debug-io",
                485,
                "180d8f97b620167b127a7d31baad55b4d86ede3f8d1017441c2229685794e2b1",
                [("value-to-string-and-exc.scm", 195), ("exc-handlers-and-names.scm", 194), ("exc-name-setters.scm", 96)],
            ),
            (
                "lib/_repl/loop-core/repl-state-and-commands.scm",
                "_repl/loop-core",
                "repl-state-and-commands",
                479,
                "76960ac36c55b0f4be42e5de970e6c3fbe269de010abec6dca7b695f52dba1dd",
                [("context-type-and-exec.scm", 161), ("prompt-and-exc-wrap.scm", 158), ("return-and-step-cmds.scm", 160)],
            ),
            (
                "lib/_io/tty-process-net/tty-and-process-ports.scm",
                "_io/tty-process-net",
                "tty-and-process-ports",
                534,
                "999b7458560901e88d4381b26ea72fbf05cf7193ccb52daca438cc2c112162ef",
                [("tty-port-mode.scm", 188), ("tty-reset-and-open-proc.scm", 159), ("process-api-and-status.scm", 187)],
            ),
            (
                "lib/_io/reader/strings-symbols-and-sharp-basic.scm",
                "_io/reader",
                "strings-symbols-and-sharp-basic",
                478,
                "2dff1e4335043819d6c61e377204e97eece116512a6f2a9e4bf16fcbb34ea3e3",
                [("escaped-strings-and-macros.scm", 161), ("block-comments-and-chars.scm", 172), ("sharp-dispatch-basic.scm", 145)],
            ),
            (
                "lib/_io/generic-ports/char-ports-core.scm",
                "_io/generic-ports",
                "char-ports-core",
                470,
                "d3b2b724fbead57a7f37740b924bc8f9953690ec49ce38c8faa2fba14a73e46a",
                [("char-buf-and-peek1.scm", 171), ("char-peek-and-read-prim.scm", 130), ("char-read-and-substring.scm", 169)],
            ),
            (
                "lib/_io/generic-ports/byte-ports-input.scm",
                "_io/generic-ports",
                "byte-ports-input",
                460,
                "91c56ff5b435dc781ce63174c46dcc723dec6beeeec83fa899737d5a8a984942",
                [("u8-lock-and-read.scm", 167), ("u8-peek-and-subu8-prim.scm", 161), ("u8-subu8-and-bytevector.scm", 132)],
            ),
        ]
        total_split_lines = 0
        for rel, parent_dir, sub, exp_lines, exp_sha, frags in split_specs:
            coord_p = ROOT / "vendor/gambit" / rel
            coord_txt = coord_p.read_text()
            concat = b""
            f_lines = 0
            for fn, fl in frags:
                self.assertIn(f'(##include "{sub}/{fn}")', coord_txt)
                self.assertIn(f"{parent_dir}/{sub}/{fn}", lib_mk)
                raw = (coord_p.parent / sub / fn).read_bytes()
                self.assertEqual(len(raw.splitlines()), fl)
                f_lines += fl
                concat += raw
            self.assertEqual(f_lines, exp_lines)
            self.assertEqual(hashlib.sha256(concat).hexdigest(), exp_sha)
            total_split_lines += f_lines
        self.assertEqual(total_split_lines, 3429)

        hm = w79["heptaZeroByteModularization"]
        self.assertEqual(hm["totalLines"], 3429)
        self.assertEqual(hm["totalFragments"], 21)
        self.assertEqual(hm["cumulativeModularizedLines"], 224448)
        self.assertEqual(hm["totalArm64DisasmBodyLinesIdentical"], 540449)
        self.assertEqual(hm["bodyDiffBytes"], 0)

        # Qualification & benchmarks
        self.assertEqual(w79["unifiedMulticoreMatrixAndStress"]["passed"], 946)
        self.assertEqual(w79["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 102)
        self.assertEqual(w79["runtimeAsanUbsanQualification"]["passed"], 152)
        self.assertEqual(w79["runtimeAsanUbsanQualification"]["asanErrors"], 0)
        self.assertEqual(w79["runtimeAsanUbsanQualification"]["ubsanErrors"], 0)
        self.assertEqual(w79["runtimeTsanQualification"]["passed"], 153)
        self.assertEqual(w79["runtimeTsanQualification"]["tsanWarnings"], 0)
        self.assertTrue(w79["runtimeTsanQualification"]["c8P4FirstTryOk"])
        self.assertEqual(w79["runtimeTsanQualification"]["c8ConsecutivePostW75Clean"], 55)
        self.assertEqual(w79["combinedAbcPassed"], 1251)
        self.assertTrue(w79["combinedAbcFirstTry"])
        self.assertEqual(w79["o1CacheV2"]["totalBundles"], 248)
        self.assertEqual(w79["gerbilV019SpotBootstrap"]["freshO1Count"], 185)
        self.assertEqual(w79["gerbilV019SpotBootstrap"]["oldO1Count"], 0)

        bg = w79["benchmarksAndFlamegraphs"]
        self.assertAlmostEqual(bg["lbo15PairP8P12R1"]["wallGeomean"], 1.0293, places=4)
        self.assertAlmostEqual(bg["lbo15PairP8P12R2"]["wallGeomean"], 0.9969, places=4)
        self.assertAlmostEqual(bg["lbo15PairPooledWallGeomean"], 1.0130, places=4)
        self.assertAlmostEqual(bg["rustVsGambitInterleavedAbBaW12R5R3"]["gambitOverRustMedianGeomean"], 1.0156, places=4)
        self.assertAlmostEqual(bg["rustVsGambitInterleavedAbBaW12R5R3"]["gambitOverRustPairedGeomeanGeomean"], 1.0149, places=4)
        self.assertEqual(bg["rustVsGambitInterleavedAbBaW12R5R4"]["medianWins"], 6)
        self.assertAlmostEqual(bg["rustVsGambitInterleavedAbBaW12R5R4"]["parOldgenChurnLiveMedianRatio"], 0.9168, places=4)

        self.assertGreaterEqual(len(receipt["artifactSha256"]), 170)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave80_still_wb_lfq_seal_key_rest_census_ror_and_hepta_split(self) -> None:
        receipt = json.loads(
            (ROOT / "evidence/modern-gc-amplification-verification-receipt.json").read_text()
        )
        w80 = receipt["verificationResults"][
            "wave80StillWbLfqSealKeyRestCensusRorAndHeptaSplit"
        ]
        self.assertEqual(w80["wave"], 80)
        self.assertEqual(w80["rootCause"], 58)
        self.assertEqual(w80["concPrimitivesSection"], 37)

        conc_h = read_conc_primitives_tree()
        conc_scm = (ROOT / "vendor/gambit/lib/gambit/concurrent/concurrent.scm").read_text()
        rest_inc = (ROOT / "vendor/gambit/lib/_setup/rest-fast-hosts.inc").read_text()
        copy_plan = (ROOT / "vendor/gambit/lib/_mem/copy-planning.inc").read_text()
        coll_round = (ROOT / "vendor/gambit/lib/_mem/collection-round.inc").read_text()
        srfi230 = (ROOT / "vendor/gambit/lib/srfi/230/230.scm").read_text()
        lib_mk = (ROOT / "vendor/gambit/lib/makefile.in").read_text()
        blueprint = (
            ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        ).read_text()
        paper = (
            ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        ).read_text()

        # Section 37 helpers (12 pure inline C23 functions)
        helpers = (
            "___conc_still_card_in_bounds",
            "___conc_still_card_word_index",
            "___conc_still_card_bit_index",
            "___conc_lfq_enq_ticket_is_seal_edge",
            "___conc_key_rest_is_odd_stk",
            "___conc_key_rest_slot_first_bit",
            "___conc_census_triple_budget",
            "___conc_census_budget_fits",
            "___conc_census_budget_used",
            "___conc_scan_steal_ror64",
            "___conc_scan_steal_victim64",
            "___conc_atomic_rmw_order_fast_code",
        )
        self.assertEqual(len(helpers), 12)
        for h in helpers:
            self.assertIn(h, conc_h)
            self.assertIn(h, w80["section37Helpers"])

        # Production wiring checks
        self.assertIn("static inline int conc_still_vec_slot_wb_already_dirty", conc_scm)
        self.assertIn("___conc_still_card_in_bounds(", conc_scm)
        self.assertIn("___conc_still_card_word_index(", conc_scm)
        self.assertIn("___conc_still_card_bit_index(", conc_scm)
        self.assertIn("define (%ct-set-wb-barrier-slow!", conc_scm)
        self.assertTrue(
            "___conc_lfq_enq_ticket_is_seal_edge(" in conc_scm
            or "___conc_lfq_enq_ticket_raw_seal_edge(" in conc_scm
            or "___conc_lfq_enq_open_ticket_is_last(" in conc_scm
            or "___conc_lfq_enq_open_ticket_is_last_raw(" in conc_scm
        )
        self.assertIn("___rest_fast_key_rest_even_cold", rest_inc)
        self.assertIn("___conc_key_rest_is_odd_stk(", rest_inc)
        self.assertIn("___conc_key_rest_slot_first_bit(", rest_inc)
        self.assertIn("census_account_slow_cold", copy_plan)
        self.assertIn("___conc_census_triple_budget(", copy_plan)
        self.assertIn("___conc_census_budget_fits(", copy_plan)
        self.assertIn("___conc_census_budget_used(", copy_plan)
        self.assertIn("___conc_scan_steal_ror64(", coll_round)
        self.assertIn("___conc_scan_steal_victim64(", coll_round)
        self.assertIn("___conc_atomic_rmw_order_fast_code(", srfi230)
        self.assertIn("macro-atomic-box-direct?", srfi230)
        self.assertIn("define (%atomic-box-swap-slow!", srfi230)
        self.assertIn("define (%atomic-fxbox-cas-slow!", srfi230)

        # Formal verification: Lean 4 #62 (24/24) & CBMC PSO #74 (12/12 + 6/6, 35/35 back-compat)
        lean_rel = "dev/refactoring/modern-c/models/lean/Wave80StillWbLfqSealKeyRestCensusRorAndSplit.lean"
        lean_p = ROOT / lean_rel
        lean_txt = lean_p.read_text()
        self.assertIsNone(re.search(r"^\s*(?:sorry|admit)\b", lean_txt, re.M))
        self.assertEqual(len(re.findall(r"^theorem\s+", lean_txt, re.M)), 24)
        self.assertEqual(
            receipt["artifactSha256"][lean_rel],
            hashlib.sha256(lean_p.read_bytes()).hexdigest(),
        )
        lp = w80["lean4UnboundedNProof"]
        self.assertEqual(lp["publicTheorems"], 24)
        self.assertEqual(lp["sorryCount"], 0)
        self.assertEqual(lp["cumulativeLeanFiles"], 62)
        self.assertEqual(lp["cumulativeLeanTheorems"], 1434)

        cbmc_rel = "dev/refactoring/modern-c/models/cbmc/wave80_still_wb_lfq_seal_key_rest_census_ror_pso.c"
        cbmc_p = ROOT / cbmc_rel
        cbmc_txt = cbmc_p.read_text()
        self.assertIn('../../../../../vendor/gambit/lib/conc_primitives.h', cbmc_txt)
        self.assertEqual(
            receipt["artifactSha256"][cbmc_rel],
            hashlib.sha256(cbmc_p.read_bytes()).hexdigest(),
        )
        cp = w80["cbmcPsoDirectInclude"]
        self.assertEqual(cp["safePassed"], 12)
        self.assertEqual(cp["negativeMutantsKilledTargetedRc10"], 6)
        self.assertEqual(cp["negativeMutantsKilledFullProp0Rc10"], 6)
        self.assertEqual(cp["backCompatPassed"], 35)
        self.assertEqual(cp["cumulativeCbmcModels"], 74)

        # Hepta lossless 0B modularization (+3,281L -> 227,729L, byte-exact concat)
        split_specs = (
            (
                "_eval/comp-aux",
                "cte-and-extract-params",
                509,
                "294931ddf9451d22709d8cc9e80f1dde783ead2b94ca6634480a0515e2476fcf",
                (
                    ("cte-and-template-core.scm", 127),
                    ("list-template-and-lambda.scm", 182),
                    ("extract-parameters.scm", 200),
                ),
            ),
            (
                "_eval/cprc-core",
                "cond-case-and-bindings",
                503,
                "3b761bca02890e95d473216325c5cda5d782008a8047b156b83777e7e14bc243",
                (
                    ("cond-or-and-case-cprc.scm", 154),
                    ("case-and-let-gens.scm", 148),
                    ("let-values-cprc.scm", 201),
                ),
            ),
            (
                "_eval/cprc-core",
                "literals-and-control",
                459,
                "0db76159da391f72dfd5125cd9c9b8a5324654de378e46b05fdaf866024945ed",
                (
                    ("top-and-global-ref-cprc.scm", 161),
                    ("global-define-and-set.scm", 158),
                    ("define-values-and-cond-if.scm", 140),
                ),
            ),
            (
                "_eval/comp-aux",
                "case-clauses-and-core-forms",
                451,
                "5aa2db922730f52fec488b62226306f53efbeae3608171e3c0876dde57467e59",
                (
                    ("case-clauses-and-let-forms.scm", 188),
                    ("vals-and-extract-bindings.scm", 172),
                    ("do-and-future-forms.scm", 91),
                ),
            ),
            (
                "_io/generic-ports",
                "byte-ports-output",
                455,
                "3565ee30cce7ea742ae65038ebbe41404433f5571161509b31e99b44d46eac28",
                (
                    ("write-u8-and-subu8-prim.scm", 188),
                    ("write-subu8-and-options.scm", 136),
                    ("port-settings-api.scm", 131),
                ),
            ),
            (
                "_io/generic-ports",
                "object-ports-wait-and-sub",
                455,
                "348e5c2371c5b0517f5584834ac447684d04057eea5d34063860a1a98d10dc96",
                (
                    ("wait-and-input-timeout-prim.scm", 142),
                    ("timeout-and-output-column-prim.scm", 157),
                    ("output-column-and-string-limit.scm", 156),
                ),
            ),
            (
                "_io/device-ports",
                "positions-and-drain",
                449,
                "04fe8366fe37b3c5de3657db5e717edca15c92ff0c117528947779334dba40e6",
                (
                    ("byte-position-api.scm", 116),
                    ("rbuf-fill-char-and-byte.scm", 183),
                    ("wbuf-drain-char-and-byte.scm", 150),
                ),
            ),
        )
        total_split_lines = 0
        for parent_dir, sub, exp_lines, exp_sha, frags in split_specs:
            coord_p = ROOT / "vendor/gambit/lib" / parent_dir / f"{sub}.scm"
            coord_txt = coord_p.read_text()
            concat = b""
            f_lines = 0
            for fn, fl in frags:
                self.assertIn(f'(##include "{sub}/{fn}")', coord_txt)
                self.assertIn(f"{parent_dir}/{sub}/{fn}", lib_mk)
                raw = (coord_p.parent / sub / fn).read_bytes()
                self.assertEqual(len(raw.splitlines()), fl)
                f_lines += fl
                concat += raw
            self.assertEqual(f_lines, exp_lines)
            self.assertEqual(hashlib.sha256(concat).hexdigest(), exp_sha)
            total_split_lines += f_lines
        self.assertEqual(total_split_lines, 3281)

        hm = w80["heptaZeroByteModularization"]
        self.assertEqual(hm["totalLines"], 3281)
        self.assertEqual(hm["totalFragments"], 21)
        self.assertEqual(hm["cumulativeModularizedLines"], 227729)
        self.assertEqual(hm["totalArm64DisasmBodyLinesIdentical"], 543258)
        self.assertEqual(hm["bodyDiffBytes"], 0)

        # Docs
        self.assertIn("* 84. Wave 80:", blueprint)
        self.assertIn("Root Cause 58 (Wave 80 — Completed", paper)
        self.assertTrue(
            "Root Cause 59 (Wave 81+ — Planned" in paper
            or "Root Cause 59 (Wave 81 — Completed" in paper
            or "Root Cause 59 (Wave 81 — Committed" in paper
        )

        # Qualification & benchmarks
        self.assertEqual(w80["unifiedMulticoreMatrixAndStress"]["passed"], 960)
        self.assertEqual(w80["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 104)
        self.assertEqual(w80["runtimeAsanUbsanQualification"]["passed"], 154)
        self.assertEqual(w80["runtimeAsanUbsanQualification"]["asanErrors"], 0)
        self.assertEqual(w80["runtimeAsanUbsanQualification"]["ubsanErrors"], 0)
        self.assertEqual(w80["runtimeTsanQualification"]["passed"], 155)
        self.assertEqual(w80["runtimeTsanQualification"]["tsanWarnings"], 0)
        self.assertTrue(w80["runtimeTsanQualification"]["c8P4FirstTryOk"])
        self.assertEqual(w80["runtimeTsanQualification"]["c8ConsecutivePostW75Clean"], 56)
        self.assertEqual(w80["combinedAbcPassed"], 1269)
        self.assertTrue(w80["combinedAbcFirstTry"])
        self.assertEqual(w80["o1CacheV2"]["totalBundles"], 251)
        self.assertEqual(w80["gerbilV019SpotBootstrap"]["freshO1Count"], 185)
        self.assertEqual(w80["gerbilV019SpotBootstrap"]["oldO1Count"], 0)

        bg = w80["benchmarksAndFlamegraphs"]
        self.assertAlmostEqual(bg["lbo15PairPooledWallGeomean"], 1.0040, places=4)
        self.assertAlmostEqual(bg["lbo15PairPooledGcGeomean"], 1.0135, places=4)
        self.assertAlmostEqual(bg["compoundedW68ToW80WallGeomean"], 1.1264, places=4)
        self.assertEqual(bg["rustVsGambitInterleavedAbBaW12R5R3"]["medianWins"], 6)
        self.assertAlmostEqual(bg["rustVsGambitInterleavedAbBaW12R5R3"]["parRestAllocMedianRatio"], 0.9563, places=4)
        self.assertAlmostEqual(bg["rustVsGambitInterleavedAbBaW12R5R4"]["gambitOverRustMedianGeomean"], 1.0276, places=4)
        self.assertAlmostEqual(bg["rustVsGambitInterleavedAbBaW12R5R4"]["gambitOverRustPairedMedianGeomean"], 1.0284, places=4)
        self.assertAlmostEqual(bg["rustVsGambitInterleavedAbBaW12R5R4"]["eightWlMedianGeomean"], 0.7787, places=4)
        self.assertAlmostEqual(bg["rustVsGambitInterleavedAbBaW12R5R4"]["eightWlPairedMedianGeomean"], 0.7709, places=4)
        self.assertAlmostEqual(bg["rustVsGambitInterleavedAbBaW12R5R6"]["parAllocGcMedianRatio"], 0.5971, places=4)

        self.assertGreaterEqual(len(receipt["artifactSha256"]), 172)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave81_still_all_dirty_mskip4_lfq_cl28_ws_rest_and_octa_split(self) -> None:
        VENDOR_LIB = ROOT / "vendor/gambit/lib"
        BLUEPRINT_PATH = ROOT / "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        PAPER_PROGRESS_PATH = ROOT / "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        sha256_file = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
        receipt = json.loads(RECEIPT_PATH.read_text(encoding="utf-8"))
        vr = receipt["verificationResults"]
        w81 = vr["wave81StillAllDirtyMskip4LfqCl28WsRestAndOctaSplit"]
        self.assertEqual(w81["wave"], 81)
        self.assertEqual(w81["rootCause"], 59)
        self.assertEqual(w81["concPrimitivesSection"], 38)

        conc_h = read_conc_primitives_tree()
        self.assertEqual(len(w81["concPrimitivesSha256"]), 64)
        self.assertGreaterEqual(len(conc_h.splitlines()), w81["concPrimitivesLines"])
        for sym in (
            "___CONC_STILL_FLAG_ALL_CARDS_DIRTY",
            "___conc_still_card_full_mask_w1",
            "___conc_still_card_word0_all_dirty",
            "___conc_still_wb_all_cards_dirty_fast",
            "___conc_scan_mskip_ext2_lookup",
            "___conc_scan_mskip_ext_next_m2",
            "___conc_scan_mskip_ext_next_m3",
            "___conc_lfq_phys_slot_cl28",
            "___conc_lfq_phys_slot_cl28_inv",
            "___conc_ws_steal_retry_spins_unified",
            "___conc_ws_steal_raw_nonempty",
            "___conc_rest_tail3_fast_eligible_tight",
            "___conc_vec_fill_chunks8",
            "___conc_vec_fill_tail8",
        ):
            self.assertIn(sym, conc_h)

        # Verify zero plan labels across conc_primitives.h + _conc/*.h domain headers
        self.assertIsNone(re.search(r"\b(wave ?\d+|amp ?\d+|pillar ?\d+|root cause ?\d+)\b", conc_h, re.I))

        # Production wiring across mem, setup, kernel, and concurrent
        cfg = (VENDOR_LIB / "_mem/configuration.inc").read_text(encoding="utf-8")
        self.assertIn("#define ___STILL_FLAG_ALL_CARDS_DIRTY 64", cfg)
        self.assertIn("___CONC_STILL_FLAG_ALL_CARDS_DIRTY", cfg)
        gen = (VENDOR_LIB / "_mem/generational.inc").read_text(encoding="utf-8")
        self.assertIn("___conc_still_card_word0_all_dirty(", gen)
        self.assertIn("___STILL_FLAG_ALL_CARDS_DIRTY", gen)
        obj_scan = (VENDOR_LIB / "_mem/object-scanning.inc").read_text(encoding="utf-8")
        self.assertIn("___conc_scan_mskip_ext2_lookup(", obj_scan)
        self.assertIn("___conc_scan_mskip_ext_next_m2(", obj_scan)
        self.assertIn("___conc_scan_mskip_ext_next_m3(", obj_scan)
        copy_res = (VENDOR_LIB / "_mem/copy-reservations.inc").read_text(encoding="utf-8")
        self.assertTrue(
            "___conc_scan_mskip_ext2_lookup(" in copy_res
            or "___conc_mskip_ext2_hit_base(" in copy_res
        )
        self.assertIn("___conc_scan_mskip_ext_next_m3(", copy_res)
        copy_plan = (VENDOR_LIB / "_mem/copy-planning.inc").read_text(encoding="utf-8")
        self.assertIn("mature_skip_bases_[2]=0;work->mature_skip_bases_[3]=0", copy_plan)
        rest_h = (VENDOR_LIB / "_setup/rest-fast-hosts.inc").read_text(encoding="utf-8")
        self.assertIn("___conc_rest_tail3_fast_eligible_tight(", rest_h)
        cdecls = (VENDOR_LIB / "_kernel/c-decls.scm").read_text(encoding="utf-8")
        self.assertTrue(
            "___conc_vec_fill_chunks8(" in cdecls
            or "___conc_vec_fill_chunks16(" in cdecls
            or "___conc_vec_fill_has_chunk16(" in cdecls
        )
        self.assertTrue(
            "___conc_vec_fill_tail8(" in cdecls
            or "___conc_vec_fill_has_chunk8_rem(" in cdecls
        )
        conc_scm = (VENDOR_LIB / "gambit/concurrent/concurrent.scm").read_text(encoding="utf-8")
        self.assertIn("___conc_still_wb_all_cards_dirty_fast(", conc_scm)
        self.assertTrue(
            "___conc_lfq_phys_slot_cl28(" in conc_scm
            or "___conc_lfq_phys_slot_cl28_fast(" in conc_scm
        )
        self.assertTrue(
            "___conc_ws_steal_retry_spins_unified(" in conc_scm
            or "___conc_ws_steal_retry_spins_premax(" in conc_scm
        )
        self.assertIn("___conc_ws_steal_raw_nonempty(", conc_scm)

        # Formal proofs (Lean 4 #63 & CBMC PSO #75)
        lean_rel = "dev/refactoring/modern-c/models/lean/Wave81StillAllDirtyMskip4LfqCl28WsRestAndSplit.lean"
        cbmc_rel = "dev/refactoring/modern-c/models/cbmc/wave81_still_all_dirty_mskip4_lfq_cl28_ws_rest_pso.c"
        lean_p = ROOT / lean_rel
        cbmc_p = ROOT / cbmc_rel
        self.assertTrue(lean_p.is_file())
        self.assertTrue(cbmc_p.is_file())
        self.assertEqual(sha256_file(lean_p), receipt["artifactSha256"][lean_rel])
        self.assertEqual(sha256_file(cbmc_p), receipt["artifactSha256"][cbmc_rel])
        lean_txt = lean_p.read_text(encoding="utf-8")
        self.assertEqual(len(re.findall(r"^theorem ", lean_txt, re.M)), 25)
        self.assertIsNone(re.search(r"\bsorry\b", lean_txt))
        self.assertEqual(w81["lean4UnboundedNProof"]["publicTheorems"], 25)
        self.assertEqual(w81["lean4UnboundedNProof"]["cumulativeLeanFiles"], 63)
        self.assertEqual(w81["lean4UnboundedNProof"]["cumulativeTheorems"], 1459)
        self.assertIn('#include "../../../../../vendor/gambit/lib/conc_primitives.h"', cbmc_p.read_text(encoding="utf-8"))
        self.assertEqual(w81["cbmcPsoDirectInclude"]["propertiesChecked"], 51)
        self.assertEqual(w81["cbmcPsoDirectInclude"]["mutantsKilled"], 6)
        self.assertEqual(w81["cbmcPsoDirectInclude"]["backCompatPassed"], 36)
        self.assertEqual(w81["cbmcPsoDirectInclude"]["cumulativeCbmcModels"], 75)

        # Octa 0B lossless split (8 coordinators -> 24 fragments, +3,407L -> 231,136L)
        mk = (VENDOR_LIB / "makefile.in").read_text(encoding="utf-8")
        expected_splits = [
            ("_io/dir-event-open/event-queue-and-raw-device.scm", [
                ("event-queue-and-open-file.scm", 146),
                ("open-input-and-with-input-port.scm", 149),
                ("with-output-and-raw-device.scm", 150),
            ]),
            ("_io/generic-ports/object-ports-core.scm", [
                ("port-kind-and-write-generic.scm", 150),
                ("write-pretty-print-and-aux.scm", 144),
                ("print-println-and-flush.scm", 142),
            ]),
            ("_io/generic-ports/char-ports-strings-and-lines.scm", [
                ("read-string-line-and-all.scm", 142),
                ("read-all-and-write-char-prims.scm", 145),
                ("write-char-substring-and-string.scm", 148),
            ]),
            ("_io/reader/sharp-numeric-labels-and-six-entry.scm", [
                ("sharp-less-digit-and-wrap.scm", 146),
                ("sharp-other-comments-and-quote.scm", 151),
                ("closing-paren-lists-and-six.scm", 134),
            ]),
            ("_io/reader/readenv-and-datum-core.scm", [
                ("transcript-and-pp-formats.scm", 143),
                ("readtable-limits-and-handlers.scm", 141),
                ("readtable-sharp-and-read-datum.scm", 141),
            ]),
            ("_eval/cprc-procs/cprc-lambda-and-opt.scm", [
                ("cprc-prc-req0-and-req1.scm", 192),
                ("cprc-prc-req2-and-req3.scm", 102),
                ("cprc-prc-req-and-rest-entry.scm", 123),
            ]),
            ("_eval/cprc-core/let-values-and-macro-gens.scm", [
                ("gen-let-values-and-var-ref.scm", 124),
                ("countdown-and-req0-fast-plan.scm", 105),
                ("req1-and-app2-sub-fast-plan.scm", 181),
            ]),
            ("_eval/cprc-procs/cprc-rest-and-app0-3.scm", [
                ("gen-prc-rest-and-cprc-prc.scm", 186),
                ("gen-prc-and-app0-4-red.scm", 108),
                ("cprc-app-red-and-app0-3-sub.scm", 114),
            ]),
        ]
        tot_l = 0
        for coord_rel, frags in expected_splits:
            coord_p = VENDOR_LIB / coord_rel
            coord_txt = coord_p.read_text(encoding="utf-8")
            stem = coord_p.stem
            for fname, elines in frags:
                frel = f"{coord_rel[:-4]}/{fname}"
                fp = VENDOR_LIB / frel
                self.assertTrue(fp.is_file(), frel)
                self.assertIn(f'(##include "{stem}/{fname}")', coord_txt)
                self.assertIn(frel, mk)
                got_l = len(fp.read_text(encoding="utf-8").splitlines())
                self.assertEqual(got_l, elines, frel)
                tot_l += got_l
        self.assertEqual(tot_l, 3407)
        om = w81["octaZeroByteModularization"]
        self.assertEqual(om["addedLines"], 3407)
        self.assertEqual(om["cumulativeModularizedLines"], 231136)
        self.assertEqual(om["bodyDiffBytes"], 0)
        self.assertEqual(om["totalBodyDisasmLines"], 543256)

        # Qualification & Benchmarks
        self.assertEqual(w81["unifiedMulticoreMatrixAndStress"]["initialPassed"], 973)
        self.assertEqual(w81["unifiedMulticoreMatrixAndStress"]["total"], 974)
        self.assertEqual(w81["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 106)
        self.assertEqual(w81["unifiedMulticoreMatrixAndStress"]["wave9P1IsolatedRerunPassed"], 5)
        self.assertEqual(w81["runtimeAsanUbsanQualification"]["passed"], 156)
        self.assertEqual(w81["runtimeAsanUbsanQualification"]["asanErrors"], 0)
        self.assertEqual(w81["runtimeAsanUbsanQualification"]["ubsanErrors"], 0)
        self.assertEqual(w81["runtimeTsanQualification"]["passed"], 157)
        self.assertEqual(w81["runtimeTsanQualification"]["tsanWarnings"], 0)
        self.assertEqual(w81["runtimeTsanQualification"]["c8P4ConsecutiveClean"], 57)
        self.assertEqual(w81["o1CacheV2"]["totalBundles"], 254)
        self.assertEqual(w81["gerbilV019SpotBootstrap"]["freshO1Count"], 185)
        self.assertEqual(w81["gerbilV019SpotBootstrap"]["oldO1Count"], 0)

        bg = w81["benchmarksAndFlamegraphs"]
        self.assertAlmostEqual(bg["lbo5PairWallGeomean"], 1.0141, places=4)
        self.assertAlmostEqual(bg["lbo5PairGcGeomean"], 1.0442, places=4)
        self.assertAlmostEqual(bg["lbo15PairPooledWallGeomean"], 1.0030, places=4)
        self.assertAlmostEqual(bg["lbo15PairPooledGcGeomean"], 1.0356, places=4)
        self.assertAlmostEqual(bg["compoundedW68ToW81WallGeomean"], 1.1298, places=4)
        self.assertAlmostEqual(bg["rustVsGambitInterleavedAbBaW12R5R1"]["gambitOverRustMedianGeomean"], 0.9552, places=4)
        self.assertAlmostEqual(bg["rustVsGambitInterleavedAbBaW12R5R1"]["gambitOverRustPairedGeomean"], 0.9806, places=4)
        self.assertAlmostEqual(bg["rustVsGambitInterleavedAbBaW12R5R1"]["eightWlMedianGeomean"], 0.7155, places=4)
        self.assertAlmostEqual(bg["rustVsGambitInterleavedAbBaW12R5R2"]["htMpmcMedianRatio"], 3.5323, places=4)
        self.assertAlmostEqual(bg["rustVsGambitInterleavedAbBaW12R5R5"]["gambitOverRustMedianGeomean"], 1.0355, places=4)
        self.assertAlmostEqual(bg["rustVsGambitInterleavedAbBaW12R5R5"]["parOldgenMedianRatio"], 0.9805, places=4)
        self.assertAlmostEqual(bg["rustVsGambitInterleavedAbBaW12R5R5"]["parAllocGcMedianRatio"], 0.5816, places=4)
        self.assertEqual(bg["sample10x3s"]["ycsbCtSetWbSlowSamplesAfter"], 0)

        # Org docs referenced & receipt digest count = 174
        bp_txt = BLUEPRINT_PATH.read_text(encoding="utf-8")
        pp_txt = PAPER_PROGRESS_PATH.read_text(encoding="utf-8")
        self.assertIn("** 85. Wave 81 (Root Cause 59):", bp_txt)
        self.assertIn("59. *Root Cause 59 (Wave 81", pp_txt)
        self.assertIn("60. *Root Cause 60 (Wave 82", pp_txt)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 174)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave82_lfq_fast_cl28_ws_zerospill_keyrest_len_f64_cthash_and_octa_split(self) -> None:
        VENDOR_LIB = ROOT / "vendor/gambit/lib"
        sha256_file = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
        receipt = json.loads(RECEIPT_PATH.read_text(encoding="utf-8"))
        w82 = receipt["verificationResults"][
            "wave82LfqFastCl28WsZeroSpillKeyRestLenF64CtHashAndOctaSplit"
        ]
        self.assertEqual(w82["wave"], 82)
        self.assertEqual(w82["rootCause"], 60)
        self.assertEqual(w82["concPrimitivesSection"], 39)

        cp_path = VENDOR_LIB / "conc_primitives.h"
        cp_txt = read_conc_primitives_tree()
        self.assertEqual(len(w82["concPrimitivesSha256"]), 64)
        self.assertEqual(w82["section39Constants"]["___CONC_LFQ_CL28_RECIP"], 73)
        self.assertEqual(w82["section39Constants"]["___CONC_LFQ_CL28_RSHIFT"], 9)
        self.assertEqual(len(w82["section39Helpers"]), 15)
        for fn in w82["section39Helpers"]:
            self.assertIn(fn + "(", cp_txt)

        # Verify modified production caller sites
        conc_scm = (VENDOR_LIB / "gambit/concurrent/concurrent.scm").read_text(encoding="utf-8")
        for sym in (
            "___conc_lfq_phys_slot_cl28_fast(",
            "___conc_lfq_lag_spin_limit_tiered(",
            "___conc_lfq_raw_near_tail(",
            "___conc_ws_retry_base_max(",
            "___conc_ws_steal_retry_spins_premax(",
            "___conc_ws_steal_raw_deep(",
            "___conc_ct_hash_byte_off(",
            "___VECTOR_HEADER(bv)",
            "___conc_vec_fill_chunks16(UINT64_C(448))",
        ):
            self.assertIn(sym, conc_scm)
        self.assertTrue(
            "___conc_lfq_lag_relax_due(" in conc_scm
            or "___conc_lfq_lag_relax_due_direct(" in conc_scm
        )
        thr_ops = read_scm_with_fragments("vendor/gambit/lib/_thread/smp-thread-ops.scm")
        self.assertTrue(
            "___conc_yield_adapt_threshold_fast_recover(" in thr_ops
            or "___conc_yield_adapt_threshold_calm512(" in thr_ops
            or "___conc_yield_adapt_threshold_calm512_hyst(" in thr_ops
            or "___conc_yield_adapt_threshold_calm512_hyst2(" in thr_ops
        )
        rest_h = (VENDOR_LIB / "_setup/rest-fast-hosts.inc").read_text(encoding="utf-8")
        self.assertIn("___conc_key_rest_dispatch_mode(", rest_h)
        list_len = (VENDOR_LIB / "gambit/list/parts/predicates-accessors-and-length.scm").read_text(encoding="utf-8")
        self.assertIn("___conc_list_len_tagged_step_ok(", list_len)
        self.assertIn("___conc_list_len_tagged_fast_ok(", list_len)
        cdecls = (VENDOR_LIB / "_kernel/c-decls.scm").read_text(encoding="utf-8")
        self.assertTrue(
            "___conc_vec_fill_chunks16(" in cdecls
            or "___conc_vec_fill_has_chunk16(" in cdecls
        )
        self.assertTrue(
            "___conc_vec_fill_has_chunk8(" in cdecls
            or "___conc_vec_fill_has_chunk8_rem(" in cdecls
        )
        copy_res = (VENDOR_LIB / "_mem/copy-reservations.inc").read_text(encoding="utf-8")
        self.assertIn("___conc_mskip_ext2_hit_base(", copy_res)
        copy_plan = (VENDOR_LIB / "_mem/copy-planning.inc").read_text(encoding="utf-8")
        self.assertIn("___conc_mskip_ext2_hit_base(", copy_plan)

        for rel_p, exp_sha in w82["modifiedRuntimeFilesSha256"].items():
            self.assertTrue((ROOT / rel_p).is_file(), rel_p)
            self.assertEqual(len(exp_sha), 64, rel_p)

        # Verify Lean 4 #64 & CBMC PSO #76 artifacts and receipt digests
        lean_info = w82["lean4UnboundedNProof"]
        lean_path = ROOT / lean_info["path"]
        self.assertTrue(lean_path.is_file())
        self.assertEqual(lean_info["modelIndex"], 64)
        self.assertEqual(lean_info["publicTheorems"], 31)
        self.assertEqual(lean_info["cumulativeFiles"], 64)
        self.assertEqual(lean_info["cumulativeTheorems"], 1490)
        self.assertEqual(lean_info["sorryCount"], 0)
        self.assertEqual(lean_info["warningCount"], 0)
        self.assertEqual(receipt["artifactSha256"][lean_info["path"]], sha256_file(lean_path))
        lean_txt = lean_path.read_text(encoding="utf-8")
        self.assertEqual(
            sum(1 for l in lean_txt.splitlines() if l.startswith("theorem ")),
            31,
        )
        self.assertNotIn("sorry", lean_txt)

        cbmc_info = w82["cbmcPsoDirectInclude"]
        cbmc_path = ROOT / cbmc_info["path"]
        self.assertTrue(cbmc_path.is_file())
        self.assertEqual(cbmc_info["modelIndex"], 76)
        self.assertEqual(cbmc_info["propertiesFailed"], 0)
        self.assertEqual(cbmc_info["propertiesTotal"], 74)
        self.assertEqual(cbmc_info["assertionsCount"], 41)
        self.assertEqual(cbmc_info["targetedMutantsKilled"], 6)
        self.assertEqual(cbmc_info["backCompatPassed"], 37)
        self.assertEqual(cbmc_info["backCompatTotal"], 37)
        self.assertEqual(cbmc_info["cumulativeModels"], 76)
        self.assertEqual(receipt["artifactSha256"][cbmc_info["path"]], sha256_file(cbmc_path))
        self.assertIn('#include "conc_primitives.h"', cbmc_path.read_text(encoding="utf-8"))

        # Verify 8 lossless coordinators + 24 fragments + makefile.in registration
        mod = w82["octaZeroByteModularization"]
        self.assertEqual(mod["filesSplit"], 8)
        self.assertEqual(mod["fragmentsCreated"], 24)
        self.assertEqual(mod["addedLines"], 3054)
        self.assertEqual(mod["addedBytes"], 108208)
        self.assertEqual(mod["cumulativeLines"], 234190)
        self.assertEqual(mod["totalBodyDisasmLines"], 1039536)
        self.assertEqual(mod["totalFullDisasmLines"], 1039544)
        self.assertEqual(mod["bodyDiffBytes"], 0)
        mk_txt = (VENDOR_LIB / "makefile.in").read_text(encoding="utf-8")
        for fmeta in mod["files"]:
            cpath = ROOT / "vendor/gambit" / fmeta["coordinator"]
            self.assertTrue(cpath.is_file(), fmeta["coordinator"])
            self.assertEqual(sha256_file(cpath), fmeta["coord_sha256"])
            rejoined = b""
            for fr in fmeta["fragments"]:
                fpath = ROOT / "vendor/gambit" / fr["path"]
                self.assertTrue(fpath.is_file(), fr["path"])
                raw_fr = fpath.read_bytes()
                self.assertEqual(hashlib.sha256(raw_fr).hexdigest(), fr["sha256"])
                self.assertIn(fr["path"].removeprefix("lib/"), mk_txt)
                rejoined += raw_fr
            self.assertEqual(hashlib.sha256(rejoined).hexdigest(), fmeta["orig_sha256"])
            self.assertEqual(len(rejoined), fmeta["orig_bytes"])

        # Verify 4-track sequential qualification totals (1,305/1,305 first-try!)
        self.assertEqual(w82["unifiedMulticoreMatrixAndStress"]["passed"], 988)
        self.assertEqual(w82["unifiedMulticoreMatrixAndStress"]["total"], 988)
        self.assertEqual(w82["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 108)
        self.assertEqual(w82["runtimeAsanUbsanQualification"]["passed"], 158)
        self.assertEqual(w82["runtimeAsanUbsanQualification"]["asanErrors"], 0)
        self.assertEqual(w82["runtimeAsanUbsanQualification"]["ubsanErrors"], 0)
        self.assertEqual(w82["runtimeTsanQualification"]["passed"], 159)
        self.assertEqual(w82["runtimeTsanQualification"]["tsanWarnings"], 0)
        self.assertEqual(w82["runtimeTsanQualification"]["c8P4ConsecutivePostW75"], 58)
        self.assertEqual(w82["combinedAbcInitialPassed"], 1305)
        self.assertEqual(w82["combinedAbcTotal"], 1305)
        self.assertTrue(w82["combinedAbcFirstTry"])
        self.assertEqual(w82["o1CacheV2"]["total"], 257)
        self.assertEqual(w82["gerbilV019SpotBootstrap"]["freshO1Count"], 185)
        self.assertEqual(w82["gerbilV019SpotBootstrap"]["oldO1Count"], 0)

        # Verify docs & admission boundaries
        bp_p = "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        pp_p = "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        bp_txt = (ROOT / bp_p).read_text(encoding="utf-8")
        pp_txt = (ROOT / pp_p).read_text(encoding="utf-8")
        self.assertEqual(receipt["artifactSha256"][bp_p], sha256_file(ROOT / bp_p))
        self.assertEqual(receipt["artifactSha256"][pp_p], sha256_file(ROOT / pp_p))
        self.assertIn("** 86. Wave 82 (Root Cause 60):", bp_txt)
        self.assertIn("60. *Root Cause 60 (Wave 82", pp_txt)
        self.assertIn("61. *Root Cause 61 (Wave 83", pp_txt)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 176)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave83_calm512_ws_hoist_lfq_tagged_ctbytes_f64_lenpeel_and_deca_split(self) -> None:
        VENDOR_LIB = ROOT / "vendor/gambit/lib"
        sha256_file = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
        receipt = json.loads(RECEIPT_PATH.read_text(encoding="utf-8"))
        w83 = receipt["verificationResults"][
            "wave83Calm512WsHoistLfqTaggedCtBytesF64LenPeelAndDecaSplit"
        ]
        self.assertEqual(w83["wave"], 83)
        self.assertEqual(w83["rootCause"], 61)
        self.assertEqual(w83["concPrimitivesSection"], 40)

        cp_path = VENDOR_LIB / "conc_primitives.h"
        cp_txt = read_conc_primitives_tree()
        self.assertEqual(len(w83["concPrimitivesSha256"]), 64)
        self.assertEqual(w83["section40Constants"]["___CONC_LFQ_CT_REFRESH_STRIDE"], 8)
        self.assertEqual(len(w83["section40Helpers"]), 14)
        for fn in w83["section40Helpers"]:
            self.assertIn(fn + "(", cp_txt)

        # Verify modified production caller sites (allowing Wave 84+ superseding helpers)
        thr_ops = read_scm_with_fragments("vendor/gambit/lib/_thread/smp-thread-ops.scm")
        self.assertGreaterEqual(
            thr_ops.count("___conc_yield_adapt_threshold_calm512(")
            + thr_ops.count("___conc_yield_adapt_threshold_calm512_hyst(")
            + thr_ops.count("___conc_yield_adapt_threshold_calm512_hyst2("),
            2,
        )
        conc_scm = (VENDOR_LIB / "gambit/concurrent/concurrent.scm").read_text(encoding="utf-8")
        for sym in (
            "___conc_ws_retry_next_streak(",
            "___conc_ws_steal_retry_raw_continue(",
            "___conc_ws_retry_base_max(",
            "___conc_lfq_ct_raw_state(",
            "___conc_lfq_ct_refresh_raw_needed(",
            "___conc_lfq_ct_refresh_raw_store(",
            "___conc_lfq_deq_shallow_cas_raw_outcome(",
            "___conc_ct_set_fast_bytes_ok(",
            "___VECTOR_HEADER(cur)",
            "___CONC_LFQ_CT_REFRESH_STRIDE",
        ):
            self.assertIn(sym, conc_scm)
        self.assertTrue(
            "___conc_lfq_enq_ticket_raw_seal_edge(" in conc_scm
            or "___conc_lfq_enq_open_ticket_is_last(" in conc_scm
            or "___conc_lfq_enq_open_ticket_is_last_raw(" in conc_scm
        )
        cdecls = (VENDOR_LIB / "_kernel/c-decls.scm").read_text(encoding="utf-8")
        self.assertIn("___conc_vec_fill_has_chunk16(", cdecls)
        self.assertIn("___conc_vec_fill_has_chunk8_rem(", cdecls)
        list_len = (VENDOR_LIB / "gambit/list/parts/predicates-accessors-and-length.scm").read_text(encoding="utf-8")
        self.assertGreaterEqual(list_len.count("___conc_list_len_peel_ok("), 8)
        rest_h = (VENDOR_LIB / "_setup/rest-fast-hosts.inc").read_text(encoding="utf-8")
        self.assertIn("___conc_key_rest_non_subtyped_tag(", rest_h)

        w84_superseded = {
            "vendor/gambit/lib/conc_primitives.h",
            "vendor/gambit/lib/_kernel/c-decls.scm",
            "vendor/gambit/lib/_thread/smp-thread-ops.scm",
            "vendor/gambit/lib/gambit/concurrent/concurrent.scm",
            "vendor/gambit/lib/_setup/rest-fast-hosts.inc",
            "vendor/gambit/lib/makefile.in",
        }
        for rel_p, exp_sha in w83["modifiedRuntimeFilesSha256"].items():
            self.assertEqual(len(exp_sha), 64, rel_p)
            if rel_p not in w84_superseded:
                self.assertEqual(sha256_file(ROOT / rel_p), exp_sha, rel_p)

        # Verify Lean 4 #65 & CBMC PSO #77 artifacts and receipt digests
        lean_info = w83["lean4UnboundedNProof"]
        lean_path = ROOT / lean_info["path"]
        self.assertTrue(lean_path.is_file())
        self.assertEqual(lean_info["modelIndex"], 65)
        self.assertEqual(lean_info["publicTheorems"], 44)
        self.assertEqual(lean_info["cumulativeFiles"], 65)
        self.assertEqual(lean_info["cumulativeTheorems"], 1534)
        self.assertEqual(lean_info["sorryCount"], 0)
        self.assertEqual(lean_info["warningCount"], 0)
        self.assertEqual(receipt["artifactSha256"][lean_info["path"]], sha256_file(lean_path))
        lean_txt = lean_path.read_text(encoding="utf-8")
        self.assertEqual(
            sum(1 for l in lean_txt.splitlines() if l.startswith("theorem ")),
            44,
        )
        self.assertNotIn("sorry", lean_txt)

        cbmc_info = w83["cbmcPsoDirectInclude"]
        cbmc_path = ROOT / cbmc_info["path"]
        self.assertTrue(cbmc_path.is_file())
        self.assertEqual(cbmc_info["modelIndex"], 77)
        self.assertEqual(cbmc_info["propertiesFailed"], 0)
        self.assertEqual(cbmc_info["propertiesTotal"], 74)
        self.assertEqual(cbmc_info["assertionsCount"], 38)
        self.assertEqual(cbmc_info["targetedMutantsKilled"], 6)
        self.assertEqual(cbmc_info["backCompatPassed"], 38)
        self.assertEqual(cbmc_info["backCompatTotal"], 38)
        self.assertEqual(cbmc_info["cumulativeModels"], 77)
        self.assertEqual(receipt["artifactSha256"][cbmc_info["path"]], sha256_file(cbmc_path))
        self.assertIn('#include "conc_primitives.h"', cbmc_path.read_text(encoding="utf-8"))

        # Verify 10 lossless coordinators + 30 fragments + makefile.in registration
        mod = w83["decaZeroByteModularization"]
        self.assertEqual(mod["filesSplit"], 10)
        self.assertEqual(mod["fragmentsCreated"], 30)
        self.assertEqual(mod["addedLines"], 3030)
        self.assertEqual(mod["addedBytes"], 93789)
        self.assertEqual(mod["cumulativeLines"], 237220)
        self.assertEqual(mod["totalBodyDisasmLines"], 647431)
        self.assertEqual(mod["totalFullDisasmLines"], 647437)
        self.assertEqual(mod["bodyDiffBytes"], 0)
        mk_txt = (VENDOR_LIB / "makefile.in").read_text(encoding="latin-1")
        for fmeta in mod["files"]:
            cpath = ROOT / "vendor/gambit" / fmeta["coordinator"]
            self.assertTrue(cpath.is_file(), fmeta["coordinator"])
            self.assertEqual(sha256_file(cpath), fmeta["coord_sha256"])
            rejoined = b""
            for fr in fmeta["fragments"]:
                fpath = ROOT / "vendor/gambit" / fr["path"]
                self.assertTrue(fpath.is_file(), fr["path"])
                raw_fr = fpath.read_bytes()
                self.assertEqual(hashlib.sha256(raw_fr).hexdigest(), fr["sha256"])
                self.assertIn(fr["path"].removeprefix("lib/"), mk_txt)
                rejoined += raw_fr
            self.assertEqual(hashlib.sha256(rejoined).hexdigest(), fmeta["orig_sha256"])
            self.assertEqual(len(rejoined), fmeta["orig_bytes"])

        # Verify 4-track sequential qualification totals (1,323/1,323 first-try!)
        self.assertEqual(w83["unifiedMulticoreMatrixAndStress"]["passed"], 1002)
        self.assertEqual(w83["unifiedMulticoreMatrixAndStress"]["total"], 1002)
        self.assertEqual(w83["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 110)
        self.assertEqual(w83["runtimeAsanUbsanQualification"]["passed"], 160)
        self.assertEqual(w83["runtimeAsanUbsanQualification"]["asanErrors"], 0)
        self.assertEqual(w83["runtimeAsanUbsanQualification"]["ubsanErrors"], 0)
        self.assertEqual(w83["runtimeTsanQualification"]["passed"], 161)
        self.assertEqual(w83["runtimeTsanQualification"]["tsanWarnings"], 0)
        self.assertEqual(w83["runtimeTsanQualification"]["c8P4ConsecutivePostW75"], 59)
        self.assertEqual(w83["combinedAbcInitialPassed"], 1323)
        self.assertEqual(w83["combinedAbcTotal"], 1323)
        self.assertTrue(w83["combinedAbcFirstTry"])
        self.assertEqual(w83["o1CacheV2"]["total"], 260)
        self.assertEqual(w83["gerbilV019SpotBootstrap"]["freshO1Count"], 185)
        self.assertEqual(w83["gerbilV019SpotBootstrap"]["oldO1Count"], 0)

        # Verify docs & admission boundaries
        bp_p = "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        pp_p = "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        bp_txt = (ROOT / bp_p).read_text(encoding="utf-8")
        pp_txt = (ROOT / pp_p).read_text(encoding="utf-8")
        self.assertEqual(receipt["artifactSha256"][bp_p], sha256_file(ROOT / bp_p))
        self.assertEqual(receipt["artifactSha256"][pp_p], sha256_file(ROOT / pp_p))
        self.assertIn("** 87. Wave 83 (Root Cause 61):", bp_txt)
        self.assertIn("60. *Root Cause 60 (Wave 82 — Committed & Pushed:", pp_txt)
        self.assertIn("61. *Root Cause 61 (Wave 83 —", pp_txt)
        self.assertIn("62. *Root Cause 62 (Wave 84", pp_txt)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 178)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave84_calm512_hyst_lfq_adaptive_split_seal_lag_ct_update_and_undeca_split(self) -> None:
        VENDOR_LIB = ROOT / "vendor/gambit/lib"
        sha256_file = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
        receipt = json.loads(RECEIPT_PATH.read_text(encoding="utf-8"))
        w83 = receipt["verificationResults"][
            "wave83Calm512WsHoistLfqTaggedCtBytesF64LenPeelAndDecaSplit"
        ]
        self.assertEqual(w83["status"], "committed_and_pushed")
        self.assertEqual(
            w83["committedCommits"]["vendorGambit"],
            "af51dc96d82b6e003c4de6c800de21cc45284075",
        )
        self.assertEqual(
            w83["committedCommits"]["outerRepo"],
            "046eb71425322ecf904ef8e4b83e68564ec129b6",
        )

        w84 = receipt["verificationResults"][
            "wave84Calm512HystLfqAdaptiveSplitSealLagCtUpdateAndUndecaSplit"
        ]
        self.assertEqual(w84["wave"], 84)
        self.assertEqual(w84["rootCause"], 62)
        self.assertEqual(w84["concPrimitivesSection"], 41)
        self.assertEqual(w84["concPrimitivesLines"], 4565)
        self.assertEqual(w84["concPrimitivesAddedLines"], 190)

        cp_path = VENDOR_LIB / "conc_primitives.h"
        cp_txt = read_conc_primitives_tree()
        self.assertEqual(len(w84["concPrimitivesSha256"]), 64)
        self.assertEqual(w84["section41Constants"]["___CONC_LFQ_CT_REFRESH_STRIDE_LOW"], 4)
        self.assertEqual(len(w84["section41Helpers"]), 10)
        for fn in w84["section41Helpers"]:
            self.assertIn(fn + "(", cp_txt)

        # Verify modified production caller sites (allowing Wave 85+ superseding helpers)
        thr_ops = read_scm_with_fragments("vendor/gambit/lib/_thread/smp-thread-ops.scm")
        self.assertGreaterEqual(
            thr_ops.count("___conc_yield_adapt_threshold_calm512_hyst(")
            + thr_ops.count("___conc_yield_adapt_threshold_calm512_hyst2("),
            2,
        )
        conc_scm = (VENDOR_LIB / "gambit/concurrent/concurrent.scm").read_text(encoding="utf-8")
        for sym in (
            "lfq_deq_lag_spin_slow",
            "___conc_lfq_ct_refresh_stride_raw_adaptive(",
            "___CONC_LFQ_CT_REFRESH_STRIDE_LOW",
            "___conc_ct_bucket_has_pair_at(",
            "___conc_ct_update_found_valid(",
            "___conc_ct_update_fast_bytes_ok(",
            "(define (%ct-set-insert-fast! ct key val)",
        ):
            self.assertIn(sym, conc_scm)
        self.assertTrue(
            "___conc_lfq_lag_spin_relax_period(" in conc_scm
            or "___conc_lfq_lag_relax_due_direct(" in conc_scm
        )
        self.assertTrue(
            "___conc_lfq_enq_open_ticket_is_last(" in conc_scm
            or "___conc_lfq_enq_open_ticket_is_last_raw(" in conc_scm
        )
        self.assertTrue(
            "___conc_lfq_enq_closed_ticket_is_first(" in conc_scm
            or "___conc_lfq_enq_closed_ticket_is_first_raw(" in conc_scm
        )
        for rel_p, exp_sha in w84["modifiedRuntimeFilesSha256"].items():
            self.assertTrue((ROOT / rel_p).is_file(), rel_p)
            self.assertEqual(len(exp_sha), 64, rel_p)

        # Verify Lean 4 #66 & CBMC PSO #78 artifacts and receipt digests
        lean_info = w84["lean4UnboundedNProof"]
        lean_path = ROOT / lean_info["path"]
        self.assertTrue(lean_path.is_file())
        self.assertEqual(lean_info["modelIndex"], 66)
        self.assertEqual(lean_info["publicTheorems"], 53)
        self.assertEqual(lean_info["cumulativeFiles"], 66)
        self.assertEqual(lean_info["cumulativeTheorems"], 1587)
        self.assertEqual(lean_info["sorryCount"], 0)
        self.assertEqual(lean_info["warningCount"], 0)
        self.assertEqual(receipt["artifactSha256"][lean_info["path"]], sha256_file(lean_path))
        lean_txt = lean_path.read_text(encoding="utf-8")
        self.assertEqual(
            sum(1 for l in lean_txt.splitlines() if l.startswith("theorem ")),
            53,
        )
        self.assertNotIn("sorry", lean_txt)

        cbmc_info = w84["cbmcPsoDirectInclude"]
        cbmc_path = ROOT / cbmc_info["path"]
        self.assertTrue(cbmc_path.is_file())
        self.assertEqual(cbmc_info["modelIndex"], 78)
        self.assertEqual(cbmc_info["propertiesFailed"], 0)
        self.assertEqual(cbmc_info["propertiesTotal"], 56)
        self.assertEqual(cbmc_info["assertionsCount"], 43)
        self.assertEqual(cbmc_info["targetedMutantsKilled"], 6)
        self.assertEqual(cbmc_info["backCompatPassed"], 39)
        self.assertEqual(cbmc_info["backCompatTotal"], 39)
        self.assertEqual(cbmc_info["cumulativeModels"], 78)
        self.assertEqual(receipt["artifactSha256"][cbmc_info["path"]], sha256_file(cbmc_path))
        self.assertIn('#include "conc_primitives.h"', cbmc_path.read_text(encoding="utf-8"))

        # Verify 11 lossless coordinators + 33 fragments + makefile.in registration
        mod = w84["undecaZeroByteModularization"]
        self.assertEqual(mod["filesSplit"], 11)
        self.assertEqual(mod["fragmentsCreated"], 33)
        self.assertEqual(mod["addedLines"], 3213)
        self.assertEqual(mod["addedBytes"], 109717)
        self.assertEqual(mod["cumulativeLines"], 240433)
        self.assertGreater(mod["cumulativeLines"], 240000)
        self.assertEqual(mod["totalBodyDisasmLines"], 1158253)
        self.assertEqual(mod["totalFullDisasmLines"], 1158263)
        self.assertEqual(mod["bodyDiffBytes"], 0)
        mk_txt = (VENDOR_LIB / "makefile.in").read_text(encoding="latin-1")
        for fmeta in mod["files"]:
            cpath = ROOT / "vendor/gambit" / fmeta["coordinator"]
            self.assertTrue(cpath.is_file(), fmeta["coordinator"])
            self.assertEqual(sha256_file(cpath), fmeta["coord_sha256"])
            rejoined = b""
            for fr in fmeta["fragments"]:
                fpath = ROOT / "vendor/gambit" / fr["path"]
                self.assertTrue(fpath.is_file(), fr["path"])
                raw_fr = fpath.read_bytes()
                self.assertEqual(hashlib.sha256(raw_fr).hexdigest(), fr["sha256"])
                self.assertIn(fr["path"].removeprefix("lib/"), mk_txt)
                self.assertGreaterEqual(fr["lines"], 52)
                self.assertLessEqual(fr["lines"], 200)
                rejoined += raw_fr
            self.assertEqual(hashlib.sha256(rejoined).hexdigest(), fmeta["orig_sha256"])
            self.assertEqual(len(rejoined), fmeta["orig_bytes"])

        # Verify 4-track sequential qualification totals (1,341/1,341 first-try!)
        self.assertEqual(w84["unifiedMulticoreMatrixAndStress"]["passed"], 1016)
        self.assertEqual(w84["unifiedMulticoreMatrixAndStress"]["total"], 1016)
        self.assertEqual(w84["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 112)
        self.assertEqual(w84["runtimeAsanUbsanQualification"]["passed"], 162)
        self.assertEqual(w84["runtimeAsanUbsanQualification"]["asanErrors"], 0)
        self.assertEqual(w84["runtimeAsanUbsanQualification"]["ubsanErrors"], 0)
        self.assertEqual(w84["runtimeTsanQualification"]["passed"], 163)
        self.assertEqual(w84["runtimeTsanQualification"]["tsanWarnings"], 0)
        self.assertEqual(w84["runtimeTsanQualification"]["c8P4ConsecutivePostW75"], 60)
        self.assertEqual(w84["combinedAbcInitialPassed"], 1341)
        self.assertEqual(w84["combinedAbcTotal"], 1341)
        self.assertTrue(w84["combinedAbcFirstTry"])
        self.assertEqual(w84["o1CacheV2"]["total"], 263)
        self.assertEqual(w84["gerbilV019SpotBootstrap"]["freshO1Count"], 185)
        self.assertEqual(w84["gerbilV019SpotBootstrap"]["oldO1Count"], 0)

        # Verify docs & admission boundaries
        bp_p = "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        pp_p = "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        bp_txt = (ROOT / bp_p).read_text(encoding="utf-8")
        pp_txt = (ROOT / pp_p).read_text(encoding="utf-8")
        self.assertEqual(receipt["artifactSha256"][bp_p], sha256_file(ROOT / bp_p))
        self.assertEqual(receipt["artifactSha256"][pp_p], sha256_file(ROOT / pp_p))
        self.assertIn("** 88. Wave 84 (Root Cause 62):", bp_txt)
        self.assertIn("61. *Root Cause 61 (Wave 83 — Committed & Pushed:", pp_txt)
        self.assertIn("62. *Root Cause 62 (Wave 84 —", pp_txt)
        self.assertIn("63. *Root Cause 63 (Wave 85", pp_txt)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 180)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave85_calm512_hyst2_raw_byte_slot_lfq_ws_rng_ct_rel_and_undeca_split(self) -> None:
        VENDOR_LIB = ROOT / "vendor/gambit/lib"
        sha256_file = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
        receipt = json.loads(RECEIPT_PATH.read_text(encoding="utf-8"))
        w84 = receipt["verificationResults"][
            "wave84Calm512HystLfqAdaptiveSplitSealLagCtUpdateAndUndecaSplit"
        ]
        self.assertEqual(w84["status"], "committed_and_pushed")
        self.assertEqual(
            w84["committedCommits"]["vendorGambit"],
            "586bf033cc43d3424fe9b37ef5ccc86999472525",
        )
        self.assertEqual(
            w84["committedCommits"]["outerRepo"],
            "cc067bec8ad8602cba2cf69ef206f839a581ebc9",
        )

        w85 = receipt["verificationResults"][
            "wave85Calm512Hyst2RawByteSlotLfqWsRngCtRelAndUndecaSplit"
        ]
        self.assertEqual(w85["wave"], 85)
        self.assertEqual(w85["rootCause"], 63)
        self.assertEqual(w85["concPrimitivesSection"], 42)
        self.assertEqual(w85["concPrimitivesLines"], 4772)
        self.assertEqual(w85["concPrimitivesAddedLines"], 207)

        cp_path = VENDOR_LIB / "conc_primitives.h"
        cp_txt = read_conc_primitives_tree()
        self.assertEqual(len(w85["concPrimitivesSha256"]), 64)
        self.assertEqual(len(w85["section42Helpers"]), 10)
        for fn in w85["section42Helpers"]:
            self.assertIn(fn + "(", cp_txt)

        # Verify modified production caller sites
        thr_ops = read_scm_with_fragments("vendor/gambit/lib/_thread/smp-thread-ops.scm")
        self.assertEqual(thr_ops.count("___conc_yield_adapt_threshold_calm512_hyst2("), 2)
        conc_scm = (VENDOR_LIB / "gambit/concurrent/concurrent.scm").read_text(encoding="utf-8")
        for sym in (
            "#define ___CONC_COLD __attribute__((cold))",
            "___conc_lfq_phys_slot_byte_off_cl28_raw(",
            "___conc_lfq_enq_ticket_open_raw(",
            "___conc_lfq_enq_open_ticket_is_last_raw(",
            "___conc_lfq_enq_closed_ticket_is_first_raw(",
            "___conc_lfq_slot_is_value(",
            "___conc_ws_slot_byte_off_raw(",
            "___conc_ws_steal_raw_retry_single(",
            "___conc_ws_pop_raw_state(",
            "___conc_ws_push_raw_full(",
            "___conc_ws_retry_rng_step(",
            "___conc_ct_cow_publish_cas_order(0)",
        ):
            self.assertIn(sym, conc_scm)
        for rel_p, exp_sha in w85["modifiedRuntimeFilesSha256"].items():
            self.assertTrue((ROOT / rel_p).is_file(), rel_p)
            self.assertEqual(len(exp_sha), 64, rel_p)

        # Verify Lean 4 #67 & CBMC PSO #79 artifacts and receipt digests
        lean_info = w85["lean4UnboundedNProof"]
        lean_path = ROOT / lean_info["path"]
        self.assertTrue(lean_path.is_file())
        self.assertEqual(lean_info["modelIndex"], 67)
        self.assertEqual(lean_info["publicTheorems"], 67)
        self.assertEqual(lean_info["cumulativeFiles"], 67)
        self.assertEqual(lean_info["cumulativeTheorems"], 1654)
        self.assertEqual(lean_info["sorryCount"], 0)
        self.assertEqual(lean_info["warningCount"], 0)
        self.assertEqual(receipt["artifactSha256"][lean_info["path"]], sha256_file(lean_path))
        lean_txt = lean_path.read_text(encoding="utf-8")
        self.assertEqual(
            sum(1 for l in lean_txt.splitlines() if l.startswith("theorem ")),
            67,
        )
        self.assertNotIn("sorry", lean_txt)

        cbmc_info = w85["cbmcPsoDirectInclude"]
        cbmc_path = ROOT / cbmc_info["path"]
        self.assertTrue(cbmc_path.is_file())
        self.assertEqual(cbmc_info["modelIndex"], 79)
        self.assertEqual(cbmc_info["propertiesFailed"], 0)
        self.assertEqual(cbmc_info["propertiesTotal"], 95)
        self.assertEqual(cbmc_info["targetedMutantsKilled"], 6)
        self.assertEqual(cbmc_info["backCompatPassed"], 40)
        self.assertEqual(cbmc_info["backCompatTotal"], 40)
        self.assertEqual(cbmc_info["cumulativeModels"], 79)
        self.assertEqual(receipt["artifactSha256"][cbmc_info["path"]], sha256_file(cbmc_path))
        self.assertIn('#include "conc_primitives.h"', cbmc_path.read_text(encoding="utf-8"))

        # Verify 11 lossless coordinators + 37 fragments + makefile.in registration
        mod = w85["undecaZeroByteModularization"]
        self.assertEqual(mod["filesSplit"], 11)
        self.assertEqual(mod["fragmentsCreated"], 37)
        self.assertEqual(mod["addedLines"], 3623)
        self.assertEqual(mod["addedBytes"], 115428)
        self.assertEqual(mod["cumulativeLines"], 244056)
        self.assertGreater(mod["cumulativeLines"], 244000)
        self.assertEqual(mod["totalBodyDisasmLines"], 704271)
        self.assertEqual(mod["totalFullDisasmLines"], 704279)
        self.assertEqual(mod["bodyDiffBytes"], 0)
        mk_txt = (VENDOR_LIB / "makefile.in").read_text(encoding="latin-1")
        for fmeta in mod["files"]:
            cpath = ROOT / "vendor/gambit" / fmeta["coordinator"]
            self.assertTrue(cpath.is_file(), fmeta["coordinator"])
            self.assertEqual(sha256_file(cpath), fmeta["coord_sha256"])
            rejoined = b""
            for fr in fmeta["fragments"]:
                fpath = ROOT / "vendor/gambit" / fr["path"]
                self.assertTrue(fpath.is_file(), fr["path"])
                raw_fr = fpath.read_bytes()
                self.assertEqual(hashlib.sha256(raw_fr).hexdigest(), fr["sha256"])
                self.assertIn(fr["path"].removeprefix("lib/"), mk_txt)
                self.assertGreaterEqual(fr["lines"], 60)
                self.assertLessEqual(fr["lines"], 192)
                rejoined += raw_fr
            self.assertEqual(hashlib.sha256(rejoined).hexdigest(), fmeta["orig_sha256"])
            self.assertEqual(len(rejoined), fmeta["orig_bytes"])

        # Verify 4-track sequential qualification totals (1,359/1,359 PASS)
        self.assertEqual(w85["unifiedMulticoreMatrixAndStress"]["passed"], 1030)
        self.assertEqual(w85["unifiedMulticoreMatrixAndStress"]["total"], 1030)
        self.assertEqual(w85["unifiedMulticoreMatrixAndStress"]["stressBuckets"], 114)
        self.assertEqual(w85["runtimeAsanUbsanQualification"]["passed"], 164)
        self.assertEqual(w85["runtimeAsanUbsanQualification"]["asanErrors"], 0)
        self.assertEqual(w85["runtimeAsanUbsanQualification"]["ubsanErrors"], 0)
        self.assertEqual(w85["runtimeTsanQualification"]["passed"], 165)
        self.assertEqual(w85["runtimeTsanQualification"]["tsanWarnings"], 0)
        self.assertEqual(w85["runtimeTsanQualification"]["c8P4ConsecutivePostW75"], 61)
        self.assertEqual(w85["combinedAbcPassed"], 1359)
        self.assertEqual(w85["combinedAbcTotal"], 1359)
        self.assertEqual(w85["o1CacheV2"]["total"], 266)
        self.assertEqual(w85["gerbilV019SpotBootstrap"]["freshO1Count"], 185)
        self.assertEqual(w85["gerbilV019SpotBootstrap"]["oldO1Count"], 0)

        # Verify docs & admission boundaries
        bp_p = "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        pp_p = "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        bp_txt = (ROOT / bp_p).read_text(encoding="utf-8")
        pp_txt = (ROOT / pp_p).read_text(encoding="utf-8")
        self.assertEqual(receipt["artifactSha256"][bp_p], sha256_file(ROOT / bp_p))
        self.assertEqual(receipt["artifactSha256"][pp_p], sha256_file(ROOT / pp_p))
        self.assertIn("** 89. Wave 85 (Root Cause 63):", bp_txt)
        self.assertIn("62. *Root Cause 62 (Wave 84 — Committed & Pushed:", pp_txt)
        self.assertIn("63. *Root Cause 63 (Wave 85 —", pp_txt)
        self.assertIn("64. *Root Cause 64 (Wave 86", pp_txt)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 182)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave86_satb_gcht_fast_major_symkey_perm_wb_intr_spin_and_octa_split(self) -> None:
        VENDOR_LIB = ROOT / "vendor/gambit/lib"
        sha256_file = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
        receipt = json.loads(RECEIPT_PATH.read_text(encoding="utf-8"))

        w85 = receipt["verificationResults"][
            "wave85Calm512Hyst2RawByteSlotLfqWsRngCtRelAndUndecaSplit"
        ]
        self.assertEqual(w85["status"], "committed_and_pushed")
        self.assertEqual(
            w85["committedCommits"]["vendorGambit"],
            "5b813147c494b4ed9e666b5a8d170e7026b25768",
        )
        self.assertEqual(
            w85["committedCommits"]["outerRepo"],
            "84495c137c7e6c0b5ddef9d6d9681e46cd2ad17f",
        )

        w86 = receipt["verificationResults"][
            "wave86SatbGchtFastMajorSymkeyPermWbIntrSpinAndOctaSplit"
        ]
        self.assertEqual(w86["wave"], 86)
        self.assertEqual(w86["rootCause"], 64)
        self.assertEqual(w86["concPrimitivesSection"], 43)
        self.assertEqual(w86["concPrimitivesLines"], 4953)
        self.assertEqual(w86["concPrimitivesAddedLines"], 181)

        cp_path = VENDOR_LIB / "conc_primitives.h"
        cp_txt = read_conc_primitives_tree()
        self.assertEqual(len(w86["concPrimitivesSha256"]), 64)
        self.assertEqual(w86["section43Constants"]["___CONC_SYMKEY_LF_MAX_STEPS"], 64)
        self.assertEqual(w86["section43Constants"]["___CONC_INTR_SPIN_MAX"], 256)
        self.assertEqual(len(w86["section43Helpers"]), 13)
        for fn in w86["section43Helpers"]:
            self.assertIn(fn + "(", cp_txt)

        # Verify modified production runtime caller sites
        cm_txt = (VENDOR_LIB / "_mem/concurrent-major.inc").read_text(encoding="utf-8")
        self.assertIn("___conc_satb_vm_delta(", cm_txt)
        self.assertIn("gc_satb_active_vms_", cm_txt)
        ml_txt = (VENDOR_LIB / "_mem/memory-lifecycle.inc").read_text(encoding="utf-8")
        self.assertIn("major_set_phase_stw(", ml_txt)
        self.assertIn("symkey_lf_pub_clear", ml_txt)
        self.assertIn("___conc_gcht_satb_needed(", (VENDOR_LIB / "_mem/hash-table-api.inc").read_text(encoding="utf-8"))
        cp_plan_txt = (VENDOR_LIB / "_mem/copy-planning.inc").read_text(encoding="utf-8")
        self.assertIn("___conc_major_fast_target_w(", cp_plan_txt)
        self.assertIn("___conc_major_fast_admit(", cp_plan_txt)
        sym_txt = (VENDOR_LIB / "_mem/symbols.inc").read_text(encoding="utf-8")
        for sym in (
            "___conc_symkey_table_bucket(",
            "___conc_symkey_seq_readable(",
            "___conc_symkey_chain_bucket_index(",
            "___conc_symkey_lf_step_allowed(",
            "___conc_symkey_cache_hit(",
        ):
            self.assertIn(sym, sym_txt)
        self.assertIn("___conc_wb_perm_cache_admissible(", (VENDOR_LIB / "_mem/generational.inc").read_text(encoding="utf-8"))
        still_rc_txt = (VENDOR_LIB / "_mem/still-refcount.inc").read_text(encoding="utf-8")
        self.assertIn("___WORD_FETCH_ADD_RELAXED", still_rc_txt)
        self.assertIn("___WORD_FETCH_ADD_SEQ_CST", still_rc_txt)
        self.assertIn("___WORD_LOAD_ACQUIRE", still_rc_txt)
        self.assertIn("___conc_yield_intr_abort_needed(", read_scm_with_fragments("vendor/gambit/lib/_thread/smp-thread-ops.scm"))
        intr_txt = (VENDOR_LIB / "_thread/smp-thread-lifecycle/init-and-interrupts.scm").read_text(encoding="utf-8")
        self.assertIn("___conc_intr_spin_budget(", intr_txt)
        self.assertIn("___conc_intr_spin_continue(", intr_txt)
        for rel_p, exp_sha in w86["modifiedRuntimeFilesSha256"].items():
            self.assertEqual(len(exp_sha), 64, rel_p)
            self.assertTrue((ROOT / rel_p).is_file(), rel_p)

        # Verify Lean 4 #68 & CBMC PSO #80 artifacts and receipt digests
        lean_info = w86["lean4UnboundedNProof"]
        lean_path = ROOT / lean_info["path"]
        self.assertTrue(lean_path.is_file())
        self.assertEqual(lean_info["modelIndex"], 68)
        self.assertEqual(lean_info["publicTheorems"], 73)
        self.assertEqual(lean_info["cumulativeFiles"], 68)
        self.assertEqual(lean_info["cumulativeTheorems"], 1727)
        self.assertEqual(lean_info["sorryCount"], 0)
        self.assertEqual(lean_info["warningCount"], 0)
        self.assertEqual(receipt["artifactSha256"][lean_info["path"]], sha256_file(lean_path))
        lean_txt = lean_path.read_text(encoding="utf-8")
        self.assertEqual(
            sum(1 for l in lean_txt.splitlines() if l.startswith("theorem ")),
            73,
        )
        self.assertNotIn("sorry", lean_txt)

        cbmc_info = w86["cbmcPsoDirectInclude"]
        cbmc_path = ROOT / cbmc_info["path"]
        self.assertTrue(cbmc_path.is_file())
        self.assertEqual(cbmc_info["modelIndex"], 80)
        self.assertEqual(cbmc_info["propertiesFailed"], 0)
        self.assertEqual(cbmc_info["propertiesTotal"], 87)
        self.assertEqual(cbmc_info["targetedMutantsKilled"], 6)
        self.assertEqual(cbmc_info["wave85BackCompatFailed"], 0)
        self.assertEqual(cbmc_info["wave85BackCompatTotal"], 95)
        self.assertEqual(cbmc_info["cumulativeModels"], 80)
        self.assertEqual(receipt["artifactSha256"][cbmc_info["path"]], sha256_file(cbmc_path))
        self.assertIn('#include "conc_primitives.h"', cbmc_path.read_text(encoding="utf-8"))

        # Verify 8 lossless coordinators + 23 fragments + makefile.in registration
        mod = w86["octaZeroByteModularization"]
        self.assertEqual(mod["filesSplit"], 8)
        self.assertEqual(mod["fragmentsCreated"], 23)
        self.assertEqual(mod["addedLines"], 4351)
        self.assertEqual(mod["addedBytes"], 146593)
        self.assertEqual(mod["cumulativeLines"], 248407)
        self.assertGreater(mod["cumulativeLines"], 248000)
        self.assertEqual(mod["totalDisasmLines"], 606159)
        self.assertEqual(mod["bodyDiffBytes"], 0)
        self.assertTrue(mod["cIdentical"])
        self.assertTrue(mod["oIdentical"])
        mk_txt = (VENDOR_LIB / "makefile.in").read_text(encoding="latin-1")
        w88_modified_frags = {"lib/_thread/smp-condvar-tgroup/tgroup-accessors.scm"}
        for fmeta in mod["files"]:
            cpath = ROOT / "vendor/gambit" / fmeta["coordinator"]
            self.assertTrue(cpath.is_file(), fmeta["coordinator"])
            self.assertEqual(sha256_file(cpath), fmeta["coord_sha256"])
            rejoined = b""
            any_superseded = False
            for fr in fmeta["fragments"]:
                fpath = ROOT / "vendor/gambit" / fr["path"]
                self.assertTrue(fpath.is_file(), fr["path"])
                raw_fr = fpath.read_bytes()
                if fr["path"] in w88_modified_frags:
                    any_superseded = True
                else:
                    self.assertEqual(hashlib.sha256(raw_fr).hexdigest(), fr["sha256"])
                self.assertIn(fr["path"].removeprefix("lib/"), mk_txt)
                self.assertGreaterEqual(fr["lines"], 117)
                self.assertLessEqual(fr["lines"], 242)
                rejoined += raw_fr
            if fmeta["exact_concat_bytes"] and not any_superseded:
                self.assertEqual(hashlib.sha256(rejoined).hexdigest(), fmeta["orig_sha256"])
                self.assertEqual(len(rejoined), fmeta["orig_bytes"])

        # Verify 4-track sequential qualification totals
        self.assertEqual(w86["releaseQualification"]["passed"], 242)
        self.assertEqual(w86["releaseQualification"]["total"], 242)
        self.assertEqual(w86["releaseQualification"]["failures"], 0)
        self.assertEqual(w86["runtimeAsanUbsanQualification"]["passed"], 163)
        self.assertEqual(w86["runtimeAsanUbsanQualification"]["asanErrors"], 0)
        self.assertEqual(w86["runtimeAsanUbsanQualification"]["ubsanErrors"], 0)
        self.assertEqual(w86["runtimeTsanQualification"]["wave86TsanWarnings"], 0)
        self.assertEqual(w86["runtimeTsanQualification"]["c8P4ConsecutivePostW75"], 62)
        self.assertEqual(w86["gerbilV019SpotBootstrap"]["freshO1Count"], 185)
        self.assertEqual(w86["gerbilV019SpotBootstrap"]["oldO1Count"], 0)
        self.assertTrue(w86["gerbilV019SpotBootstrap"]["gambitHRegular"])
        self.assertTrue(w86["gerbilV019SpotBootstrap"]["noNestedGit"])

        # Verify docs & admission boundaries
        bp_p = "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        pp_p = "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        bp_txt = (ROOT / bp_p).read_text(encoding="utf-8")
        pp_txt = (ROOT / pp_p).read_text(encoding="utf-8")
        self.assertEqual(receipt["artifactSha256"][bp_p], sha256_file(ROOT / bp_p))
        self.assertEqual(receipt["artifactSha256"][pp_p], sha256_file(ROOT / pp_p))
        self.assertIn("** 90. Wave 86 (Root Cause 64):", bp_txt)
        self.assertIn("63. *Root Cause 63 (Wave 85 — Committed & Pushed:", pp_txt)
        self.assertIn("64. *Root Cause 64 (Wave 86 —", pp_txt)
        self.assertIn("65. *Root Cause 65 (Wave 87", pp_txt)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 184)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave87_srfi230_prochost_still_strip_rest_window_and_hepta_std_split(self) -> None:
        VENDOR_LIB = ROOT / "vendor/gambit/lib"
        sha256_file = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
        receipt = json.loads(RECEIPT_PATH.read_text(encoding="utf-8"))

        w86 = receipt["verificationResults"][
            "wave86SatbGchtFastMajorSymkeyPermWbIntrSpinAndOctaSplit"
        ]
        self.assertEqual(w86["status"], "committed_and_pushed")
        self.assertEqual(
            w86["committedCommits"]["vendorGambit"],
            "031928853023bba21e068054d61d222221def7d3",
        )
        self.assertEqual(
            w86["committedCommits"]["outerRepo"],
            "3881874d47260dcfec1f4a2d64369cc8265d33c7",
        )

        w87 = receipt["verificationResults"][
            "wave87Srfi230ProcHostLfqLagDirectStillStripRestWinAndHeptaStdSplit"
        ]
        self.assertEqual(w87["wave"], 87)
        self.assertEqual(w87["rootCause"], 65)
        self.assertEqual(w87["concPrimitivesSection"], 44)
        self.assertEqual(w87["concPrimitivesLines"], 5057)
        self.assertEqual(w87["concPrimitivesAddedLines"], 104)

        cp_path = VENDOR_LIB / "conc_primitives.h"
        cp_txt = read_conc_primitives_tree()
        self.assertEqual(len(w87["concPrimitivesSha256"]), 64)
        self.assertEqual(len(w87["section44Helpers"]), 7)
        for fn in w87["section44Helpers"]:
            self.assertIn(fn + "(", cp_txt)

        # Verify all 4 active production runtime call sites
        srfi_txt = (VENDOR_LIB / "srfi/230/230.scm").read_text(encoding="latin-1")
        self.assertIn("procedure-host)", srfi_txt)
        conc_txt = (VENDOR_LIB / "gambit/concurrent/concurrent.scm").read_text(encoding="latin-1")
        self.assertIn("___conc_lfq_lag_relax_due_direct(", conc_txt)
        self.assertIn("___conc_lfq_lag_spin_leaf_continue(", conc_txt)
        gen_txt = (VENDOR_LIB / "_mem/generational.inc").read_text(encoding="utf-8")
        self.assertIn("___conc_still_strip_full_mask_valid(", gen_txt)
        self.assertIn("___conc_still_strip_full_end(", gen_txt)
        rest_txt = (VENDOR_LIB / "_setup/rest-fast-hosts.inc").read_text(encoding="utf-8")
        self.assertIn("___conc_rest_tail3_grant_bytes(", rest_txt)
        self.assertIn("___conc_rest_heap_window_nonnull_ok(", rest_txt)
        for rel_p, exp_sha in w87["modifiedRuntimeFilesSha256"].items():
            self.assertEqual(len(exp_sha), 64, rel_p)
            self.assertTrue((ROOT / rel_p).is_file(), rel_p)

        # Verify Lean 4 #69 & CBMC PSO #81 artifacts and receipt digests
        lean_info = w87["lean4UnboundedNProof"]
        lean_path = ROOT / lean_info["path"]
        self.assertTrue(lean_path.is_file())
        self.assertEqual(lean_info["modelIndex"], 69)
        self.assertEqual(lean_info["publicTheorems"], 55)
        self.assertEqual(lean_info["cumulativeFiles"], 69)
        self.assertEqual(lean_info["cumulativeTheorems"], 1782)
        self.assertEqual(lean_info["sorryCount"], 0)
        self.assertEqual(lean_info["warningCount"], 0)
        self.assertEqual(receipt["artifactSha256"][lean_info["path"]], sha256_file(lean_path))
        lean_txt = lean_path.read_text(encoding="utf-8")
        self.assertEqual(
            sum(1 for l in lean_txt.splitlines() if l.startswith("theorem ")),
            55,
        )
        self.assertNotIn("sorry", lean_txt)

        cbmc_info = w87["cbmcPsoDirectInclude"]
        cbmc_path = ROOT / cbmc_info["path"]
        self.assertTrue(cbmc_path.is_file())
        self.assertEqual(cbmc_info["modelIndex"], 81)
        self.assertEqual(cbmc_info["propertiesFailed"], 0)
        self.assertEqual(cbmc_info["propertiesTotal"], 35)
        self.assertEqual(cbmc_info["targetedMutantsKilled"], 6)
        self.assertEqual(cbmc_info["wave86BackCompatFailed"], 0)
        self.assertEqual(cbmc_info["wave86BackCompatTotal"], 87)
        self.assertEqual(cbmc_info["cumulativeModels"], 81)
        self.assertEqual(receipt["artifactSha256"][cbmc_info["path"]], sha256_file(cbmc_path))
        self.assertIn('#include "conc_primitives.h"', cbmc_path.read_text(encoding="utf-8"))

        # Verify 7 lossless _std.o coordinators + 26 fragments + makefile registration (crossing 250k!)
        mod = w87["heptaStdZeroByteModularization"]
        self.assertEqual(mod["filesSplit"], 7)
        self.assertEqual(mod["fragmentsCreated"], 26)
        self.assertEqual(mod["addedLines"], 5063)
        self.assertEqual(mod["addedBytes"], 168060)
        self.assertEqual(mod["cumulativeLines"], 253470)
        self.assertGreater(mod["cumulativeLines"], 250000)
        self.assertEqual(mod["totalDisasmLines"], 416862)
        self.assertEqual(mod["bodyDiffBytes"], 0)
        self.assertTrue(mod["cIdentical"])
        self.assertTrue(mod["oIdentical"])
        mk_txt = (VENDOR_LIB / "makefile.in").read_text(encoding="latin-1")
        for fmeta in mod["files"]:
            cpath = ROOT / "vendor/gambit" / fmeta["coordinator"]
            self.assertTrue(cpath.is_file(), fmeta["coordinator"])
            self.assertEqual(sha256_file(cpath), fmeta["coord_sha256"])
            mod_mk_txt = (ROOT / "vendor/gambit" / fmeta["moduleMakefile"]).read_text(encoding="latin-1")
            rejoined = b""
            for fr in fmeta["fragments"]:
                fpath = ROOT / "vendor/gambit" / fr["path"]
                self.assertTrue(fpath.is_file(), fr["path"])
                raw_fr = fpath.read_bytes()
                self.assertEqual(hashlib.sha256(raw_fr).hexdigest(), fr["sha256"])
                self.assertIn(fr["path"].removeprefix("lib/"), mk_txt)
                self.assertIn(fr["path"].split("/parts/", 1)[1], mod_mk_txt)
                self.assertGreaterEqual(fr["lines"], 128)
                self.assertLessEqual(fr["lines"], 234)
                rejoined += raw_fr
            if fmeta["exact_concat_bytes"]:
                self.assertEqual(hashlib.sha256(rejoined).hexdigest(), fmeta["orig_sha256"])
                self.assertEqual(len(rejoined), fmeta["orig_bytes"])

        # Verify 4-track sequential qualification totals
        self.assertEqual(w87["releaseQualification"]["officialUnitTestsStressP8Passed"], 413)
        self.assertEqual(w87["releaseQualification"]["officialUnitTestsStressP8Total"], 413)
        self.assertEqual(w87["releaseQualification"]["failures"], 0)
        self.assertEqual(w87["runtimeAsanUbsanQualification"]["passed"], 203)
        self.assertEqual(w87["runtimeAsanUbsanQualification"]["asanErrors"], 0)
        self.assertEqual(w87["runtimeAsanUbsanQualification"]["ubsanErrors"], 0)
        self.assertEqual(w87["runtimeTsanQualification"]["wave87TsanWarnings"], 0)
        self.assertEqual(w87["runtimeTsanQualification"]["c8P4ConsecutivePostW75"], 63)
        self.assertEqual(w87["gerbilV019SpotBootstrap"]["freshO1Count"], 185)
        self.assertEqual(w87["gerbilV019SpotBootstrap"]["oldO1Count"], 0)
        self.assertTrue(w87["gerbilV019SpotBootstrap"]["gambitHRegular"])
        self.assertTrue(w87["gerbilV019SpotBootstrap"]["noNestedGit"])

        # Verify docs & admission boundaries
        bp_p = "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        pp_p = "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        bp_txt = (ROOT / bp_p).read_text(encoding="utf-8")
        pp_txt = (ROOT / pp_p).read_text(encoding="utf-8")
        self.assertEqual(receipt["artifactSha256"][bp_p], sha256_file(ROOT / bp_p))
        self.assertEqual(receipt["artifactSha256"][pp_p], sha256_file(ROOT / pp_p))
        self.assertIn("** 91. Wave 87 (Root Cause 65):", bp_txt)
        self.assertIn("64. *Root Cause 64 (Wave 86 — Committed & Pushed:", pp_txt)
        self.assertIn("65. *Root Cause 65 (Wave 87 —", pp_txt)
        self.assertIn("66. *Root Cause 66 (Wave 88", pp_txt)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 186)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave88_conc_domain_split_satb_filter_fast_time_o1_cache_and_quad_scm_split(self) -> None:
        VENDOR_LIB = ROOT / "vendor/gambit/lib"
        sha256_file = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
        receipt = json.loads(RECEIPT_PATH.read_text(encoding="utf-8"))

        # Verify Wave 87 recorded committed & pushed SHAs
        w87 = receipt["verificationResults"][
            "wave87Srfi230ProcHostLfqLagDirectStillStripRestWinAndHeptaStdSplit"
        ]
        self.assertEqual(w87["status"], "committed_and_pushed")
        self.assertEqual(
            w87["committedCommits"]["vendorGambit"],
            "92620b315b81605acaceeb061fae1cf5bc1c5a0f",
        )
        self.assertEqual(
            w87["committedCommits"]["outerRepo"],
            "f83c93de6d96932fb07b6e8e010142a715d33459",
        )

        w88 = receipt["verificationResults"][
            "wave88ConcDomainSplitSatbFilterFastTimeO1CacheAndQuadScmSplit"
        ]
        self.assertEqual(w88["wave"], 88)
        self.assertEqual(w88["rootCause"], 66)
        self.assertTrue(w88["zeroAbiBreak"])
        self.assertEqual(w88["publicHeaderDiffLines"], 0)
        self.assertEqual(w88["fiberTouched"], 0)
        self.assertEqual(w88["regenCDirty"], 0)
        self.assertEqual(w88["gambitHygieneHits"], 0)

        # Verify 7-domain acyclic star-DAG split of conc_primitives.h
        cu = w88["concPrimitivesUmbrella"]
        umb_path = ROOT / cu["path"]
        self.assertEqual(len(umb_path.read_text(encoding="utf-8").splitlines()), 19)
        self.assertEqual(sha256_file(umb_path), cu["umbrellaSha256"])
        self.assertEqual(cu["domainHeaderCount"], 7)
        self.assertEqual(cu["inlineFunctionsPreserved"], 294)
        self.assertEqual(cu["inlineFunctionsAdded"], 6)
        self.assertEqual(cu["inlineFunctionsTotal"], 300)
        self.assertEqual(cu["compileCountOnGcMemTouch"], 1)
        self.assertEqual(len(cu["domainHeaders"]), 7)
        w88_superseded_conc = {
            "vendor/gambit/lib/_conc/gc_mem.h",
            "vendor/gambit/lib/_conc/sched_yield.h",
            "vendor/gambit/lib/_conc/std_num.h",
        }
        for dh in cu["domainHeaders"]:
            dp = ROOT / dh["path"]
            self.assertTrue(dp.is_file(), dh["path"])
            if dh["path"] in w88_superseded_conc:
                self.assertEqual(len(dh["sha256"]), 64, dh["path"])
                self.assertGreaterEqual(len(dp.read_text(encoding="utf-8").splitlines()), dh["lines"], dh["path"])
            else:
                self.assertEqual(sha256_file(dp), dh["sha256"], dh["path"])
                self.assertEqual(len(dp.read_text(encoding="utf-8").splitlines()), dh["lines"], dh["path"])

        conc_all = read_conc_primitives_tree()
        self.assertEqual(len(w88["newHelpers"]), 6)
        for fn in w88["newHelpers"]:
            self.assertIn(fn + "(", conc_all)
        self.assertIsNone(re.search(r"\b(wave ?\d+|amp ?\d+|pillar ?\d+|root cause ?\d+)\b", conc_all, re.I))

        # Verify active production runtime call sites & narrowed includes
        cm_txt = (VENDOR_LIB / "_mem/concurrent-major.inc").read_text(encoding="utf-8")
        self.assertIn("___conc_satb_addr_in_snapshot(", cm_txt)
        conc_txt = (VENDOR_LIB / "gambit/concurrent/concurrent.scm").read_text(encoding="latin-1")
        self.assertIn("___conc_satb_conc_fast_needed(", conc_txt)
        self.assertIn("conc_satb_snapshot_needed_cold", conc_txt)
        self.assertIn('_conc/concurrent_ds.h', conc_txt)
        thr_ops = read_scm_with_fragments("vendor/gambit/lib/_thread/smp-thread-ops.scm")
        self.assertIn("___conc_monotonic_elapsed_ns(", thr_ops)
        self.assertIn("___conc_yield_adapt_threshold_calm512_hyst2(", thr_ops)
        tg_txt = (VENDOR_LIB / "_thread/smp-condvar-tgroup/tgroup-accessors.scm").read_text(encoding="utf-8")
        self.assertIn("___conc_f64_fast_alloc_bytes(", tg_txt)
        self.assertIn("___conc_f64_fast_alloc_fits(", tg_txt)
        self.assertIn("##current-time-point-slow", tg_txt)
        self.assertIn('_conc/std_num.h', (VENDOR_LIB / "_std.scm").read_text(encoding="latin-1"))
        self.assertIn('_conc/std_num.h', (VENDOR_LIB / "_num/c-decls.scm").read_text(encoding="latin-1"))
        self.assertIn('_conc/kernel_rest.h', (VENDOR_LIB / "_kernel/c-decls.scm").read_text(encoding="latin-1"))
        self.assertIn('_conc/futex.h', (VENDOR_LIB / "lifecycle.h").read_text(encoding="utf-8"))
        mc_py = (ROOT / "vendor/gambit/tests/smp/multicore/run-multicore-suite.py").read_text(encoding="utf-8")
        self.assertIn(".o1_cache", mc_py)
        w88_superseded_files = {
            "vendor/gambit/lib/_conc/gc_mem.h",
            "vendor/gambit/lib/_conc/sched_yield.h",
            "vendor/gambit/lib/_conc/std_num.h",
            "vendor/gambit/lib/_mem/concurrent-major.inc",
            "vendor/gambit/lib/_thread/smp-thread-ops.scm",
            "vendor/gambit/lib/gambit/concurrent/concurrent.scm",
            "vendor/gambit/lib/makefile.in",
        }
        for rel_p, exp_sha in w88["modifiedRuntimeFilesSha256"].items():
            fp = ROOT / rel_p
            self.assertTrue(fp.is_file(), rel_p)
            if rel_p in w88_superseded_files:
                self.assertEqual(len(exp_sha), 64, rel_p)
            else:
                self.assertEqual(sha256_file(fp), exp_sha, rel_p)

        # Verify Lean 4 #70 & CBMC PSO #82 artifacts and receipt digests
        lean_info = w88["lean4UnboundedNProof"]
        lean_path = ROOT / lean_info["path"]
        self.assertTrue(lean_path.is_file())
        self.assertEqual(lean_info["modelIndex"], 70)
        self.assertEqual(lean_info["publicTheorems"], 52)
        self.assertEqual(lean_info["cumulativeFiles"], 70)
        self.assertEqual(lean_info["cumulativeTheorems"], 1834)
        self.assertEqual(lean_info["sorryCount"], 0)
        self.assertEqual(lean_info["warningCount"], 0)
        self.assertEqual(receipt["artifactSha256"][lean_info["path"]], sha256_file(lean_path))
        lean_txt = lean_path.read_text(encoding="utf-8")
        self.assertEqual(sum(1 for l in lean_txt.splitlines() if l.startswith("theorem ")), 52)
        self.assertNotIn("sorry", lean_txt)

        cbmc_info = w88["cbmcPsoDirectInclude"]
        cbmc_path = ROOT / cbmc_info["path"]
        self.assertTrue(cbmc_path.is_file())
        self.assertEqual(cbmc_info["modelIndex"], 82)
        self.assertEqual(cbmc_info["propertiesFailed"], 0)
        self.assertEqual(cbmc_info["propertiesTotal"], 27)
        self.assertEqual(cbmc_info["targetedMutantsKilled"], 6)
        self.assertEqual(cbmc_info["wave87BackCompatFailed"], 0)
        self.assertEqual(cbmc_info["wave86BackCompatFailed"], 0)
        self.assertEqual(cbmc_info["cumulativeModels"], 82)
        self.assertEqual(receipt["artifactSha256"][cbmc_info["path"]], sha256_file(cbmc_path))
        self.assertIn('#include "conc_primitives.h"', cbmc_path.read_text(encoding="utf-8"))

        # Verify 4 lossless .scm coordinators + 18 fragments + 5,057L conc split (crossing 260,000L!)
        mod = w88["quadScmAndConcZeroByteModularization"]
        self.assertEqual(mod["scmFilesSplit"], 4)
        self.assertEqual(mod["scmFragmentsCreated"], 18)
        self.assertEqual(mod["scmAddedLines"], 4877)
        self.assertEqual(mod["concSplitLines"], 5057)
        self.assertEqual(mod["totalWave88AddedLines"], 9934)
        self.assertEqual(mod["cumulativeLines"], 263404)
        self.assertGreater(mod["cumulativeLines"], 260000)
        self.assertEqual(mod["totalDisasmLines"], 688008)
        self.assertEqual(mod["bodyDiffBytes"], 0)
        self.assertTrue(mod["cIdentical"])
        self.assertTrue(mod["oIdentical"])
        mk_txt = (VENDOR_LIB / "makefile.in").read_text(encoding="latin-1")
        self.assertIn("CONC_HEADERS =", mk_txt)
        for fmeta in mod["files"]:
            cpath = ROOT / "vendor/gambit" / fmeta["coordinator"]
            self.assertTrue(cpath.is_file(), fmeta["coordinator"])
            self.assertEqual(sha256_file(cpath), fmeta["coord_sha256"])
            rejoined = b""
            for fr in fmeta["fragments"]:
                fpath = ROOT / "vendor/gambit" / fr["path"]
                self.assertTrue(fpath.is_file(), fr["path"])
                raw_fr = fpath.read_bytes()
                self.assertEqual(hashlib.sha256(raw_fr).hexdigest(), fr["sha256"])
                self.assertIn(fr["path"].removeprefix("lib/"), mk_txt)
                rejoined += raw_fr
            if fmeta["exact_concat_bytes"]:
                self.assertEqual(hashlib.sha256(rejoined).hexdigest(), fmeta["orig_sha256"])
                self.assertEqual(len(rejoined), fmeta["orig_bytes"])

        # Verify disassembly, .o1_cache, and 4-track sequential qualification
        dd = w88["disassemblyDeltas"]
        self.assertEqual(dd["currentTimePointInsnsBefore"], 144)
        self.assertEqual(dd["currentTimePointInsnsAfter"], 94)
        self.assertEqual(dd["currentTimePointD15SpillAfter"], 0)
        self.assertEqual(dd["currentTimePointGroupDemandEnterAfter"], 0)
        self.assertEqual(w88["releaseQualification"]["officialUnitTestsStressP8Passed"], 413)
        self.assertEqual(w88["releaseQualification"]["multicoreSuiteP1P4P8Passed"], 78)
        self.assertEqual(w88["releaseQualification"]["failures"], 0)
        self.assertEqual(w88["runtimeAsanUbsanQualification"]["passed"], 255)
        self.assertEqual(w88["runtimeAsanUbsanQualification"]["asanErrors"], 0)
        self.assertEqual(w88["runtimeAsanUbsanQualification"]["ubsanErrors"], 0)
        self.assertEqual(w88["runtimeTsanQualification"]["wave88TsanWarnings"], 0)
        self.assertEqual(w88["runtimeTsanQualification"]["c8P4ConsecutivePostW75"], 64)
        self.assertEqual(w88["gerbilV019SpotBootstrap"]["freshO1Count"], 186)
        self.assertEqual(w88["gerbilV019SpotBootstrap"]["oldO1Count"], 0)
        self.assertTrue(w88["gerbilV019SpotBootstrap"]["gambitHRegular"])
        self.assertTrue(w88["gerbilV019SpotBootstrap"]["noNestedGit"])

        # Verify docs & admission boundaries
        bp_p = "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        pp_p = "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        bp_txt = (ROOT / bp_p).read_text(encoding="utf-8")
        pp_txt = (ROOT / pp_p).read_text(encoding="utf-8")
        self.assertEqual(receipt["artifactSha256"][bp_p], sha256_file(ROOT / bp_p))
        self.assertEqual(receipt["artifactSha256"][pp_p], sha256_file(ROOT / pp_p))
        self.assertIn("** 92. Wave 88 (Root Cause 66):", bp_txt)
        self.assertIn("65. *Root Cause 65 (Wave 87 — Committed & Pushed:", pp_txt)
        self.assertIn("66. *Root Cause 66 (Wave 88 —", pp_txt)
        self.assertIn("67. *Root Cause 67 (Wave 89", pp_txt)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 188)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave89_exact_satb_bloom_direct_time_and_quad_scm_split(self) -> None:
        VENDOR_LIB = ROOT / "vendor/gambit/lib"
        sha256_file = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
        receipt = json.loads(RECEIPT_PATH.read_text(encoding="utf-8"))

        # Verify Wave 88 recorded committed & pushed SHAs
        w88 = receipt["verificationResults"][
            "wave88ConcDomainSplitSatbFilterFastTimeO1CacheAndQuadScmSplit"
        ]
        self.assertEqual(w88["status"], "committed_and_pushed")
        self.assertEqual(
            w88["committedCommits"]["vendorGambit"],
            "31580f1780d123b13dbd56dd6cab3d1a0c65cad1",
        )
        self.assertEqual(
            w88["committedCommits"]["outerRepo"],
            "cdb799390dbbbc4f1437d87a753177f6ae8197c0",
        )

        w89 = receipt["verificationResults"][
            "wave89ExactSatbBloomDirectTimeAndQuadScmSplit"
        ]
        self.assertEqual(w89["wave"], 89)
        self.assertEqual(w89["rootCause"], 67)
        self.assertTrue(w89["zeroAbiBreak"])
        self.assertEqual(w89["publicHeaderDiffLines"], 0)
        self.assertEqual(w89["fiberTouched"], 0)
        self.assertEqual(w89["regenCDirty"], 0)
        self.assertEqual(w89["gambitHygieneHits"], 0)
        self.assertEqual(w89["compileCountOnGcMemTouch"], 1)

        # Verify all 18 new pure inline C23 helpers (11 active + 7 archived)
        conc_all = read_conc_primitives_tree()
        self.assertEqual(len(w89["newHelpers"]), 18)
        self.assertEqual(len(w89["activeProductionHelpers"]), 11)
        self.assertEqual(len(w89["ablationArchivedHelpers"]), 7)
        for fn in w89["newHelpers"]:
            self.assertIn(fn + "(", conc_all)
        self.assertIn("___CONC_STILL_BLOOM_WORDS", conc_all)
        self.assertIsNone(re.search(r"\b(wave ?\d+|amp ?\d+|pillar ?\d+|root cause ?\d+)\b", conc_all, re.I))

        # Verify active runtime wiring & zero GC coupling in os_time.c
        cm_txt = (VENDOR_LIB / "_mem/concurrent-major.inc").read_text(encoding="utf-8")
        for sym in (
            "gc_satb_filter_and_record_cold",
            "___conc_satb_movable_needs_log(",
            "___conc_satb_still_needs_log(",
            "___conc_satb_exact_filter_decision(",
            "___conc_still_bloom_hash(",
            "___conc_still_bloom_word_idx(",
            "___conc_still_bloom_mask(",
            "___conc_still_bloom_may_contain(",
            "___CONC_STILL_BLOOM_WORDS",
        ):
            self.assertIn(sym, cm_txt)

        os_time_c = (VENDOR_LIB / "os_time.c").read_text(encoding="utf-8")
        self.assertIn('_conc/std_num.h', os_time_c)
        self.assertNotIn('_conc/gc_mem.h', os_time_c)
        time_ops = (VENDOR_LIB / "_os_time/time-ops.inc").read_text(encoding="utf-8")
        for sym in (
            "___conc_time_usec_valid",
            "___conc_time_nsec_valid",
            "___conc_time_sec_usec_to_f64",
            "___conc_time_sec_nsec_to_f64",
        ):
            self.assertIn(sym, time_ops)

        w90_superseded = {
            "vendor/gambit/lib/_conc/gc_mem.h",
            "vendor/gambit/lib/_mem/concurrent-major.inc",
            "vendor/gambit/lib/makefile.in",
        }
        for rel_p, exp_sha in w89["modifiedRuntimeFilesSha256"].items():
            if rel_p not in w90_superseded:
                self.assertEqual(sha256_file(ROOT / rel_p), exp_sha, rel_p)

        # Verify Lean 4 #71 & CBMC PSO #83 artifacts and receipt digests
        lean_info = w89["lean4UnboundedNProof"]
        lean_path = ROOT / lean_info["path"]
        self.assertTrue(lean_path.is_file())
        self.assertEqual(lean_info["modelIndex"], 71)
        self.assertEqual(lean_info["publicTheorems"], 61)
        self.assertEqual(lean_info["cumulativeFiles"], 71)
        self.assertEqual(lean_info["cumulativeTheorems"], 1895)
        self.assertEqual(lean_info["sorryCount"], 0)
        self.assertEqual(lean_info["warningCount"], 0)
        self.assertEqual(receipt["artifactSha256"][lean_info["path"]], sha256_file(lean_path))
        lean_txt = lean_path.read_text(encoding="utf-8")
        self.assertEqual(sum(1 for l in lean_txt.splitlines() if l.startswith("theorem ")), 61)
        self.assertNotIn("sorry", lean_txt)

        cbmc_info = w89["cbmcPsoDirectInclude"]
        cbmc_path = ROOT / cbmc_info["path"]
        self.assertTrue(cbmc_path.is_file())
        self.assertEqual(cbmc_info["modelIndex"], 83)
        self.assertEqual(cbmc_info["propertiesFailed"], 0)
        self.assertEqual(cbmc_info["propertiesTotal"], 50)
        self.assertEqual(cbmc_info["targetedMutantsKilled"], 7)
        self.assertEqual(cbmc_info["wave88BackCompatFailed"], 0)
        self.assertEqual(cbmc_info["cumulativeModels"], 83)
        self.assertEqual(receipt["artifactSha256"][cbmc_info["path"]], sha256_file(cbmc_path))
        self.assertIn('#include "conc_primitives.h"', cbmc_path.read_text(encoding="utf-8"))

        # Verify quad lossless 0B .scm split (+5,586L -> 268,990L, 969,855 disasm lines, 0B diff)
        mod = w89["quadScmZeroByteModularization"]
        self.assertEqual(mod["scmFilesSplit"], 4)
        self.assertEqual(mod["scmFragmentsCreated"], 13)
        self.assertEqual(mod["scmAddedLines"], 5586)
        self.assertEqual(mod["cumulativeLines"], 268990)
        self.assertEqual(mod["totalDisasmLines"], 969855)
        self.assertEqual(mod["bodyDiffBytes"], 0)
        self.assertTrue(mod["cIdentical"])
        self.assertTrue(mod["oIdentical"])
        mk_txt = (VENDOR_LIB / "makefile.in").read_text(encoding="latin-1")
        for fmeta in mod["files"]:
            cpath = ROOT / "vendor/gambit" / fmeta["coordinator"]
            self.assertTrue(cpath.is_file(), fmeta["coordinator"])
            self.assertEqual(sha256_file(cpath), fmeta["coord_sha256"])
            rejoined = b""
            for fr in fmeta["fragments"]:
                fpath = ROOT / "vendor/gambit" / fr["path"]
                self.assertTrue(fpath.is_file(), fr["path"])
                raw_fr = fpath.read_bytes()
                self.assertEqual(hashlib.sha256(raw_fr).hexdigest(), fr["sha256"])
                self.assertIn(fr["path"].removeprefix("lib/"), mk_txt)
                rejoined += raw_fr
            if fmeta["exact_concat_bytes"]:
                self.assertEqual(hashlib.sha256(rejoined).hexdigest(), fmeta["orig_sha256"])
                self.assertEqual(len(rejoined), fmeta["orig_bytes"])

        # Verify ARM64 disassembly & 4-track sequential qualification
        dd = w89["disassemblyDeltas"]
        self.assertEqual(dd["satbBarrierValInsnsBefore"], 82)
        self.assertEqual(dd["satbBarrierValInsnsAfter"], 72)
        self.assertEqual(dd["satbBarrierValBlAfter"], 0)
        self.assertEqual(dd["satbBarrierValSpAfter"], 0)
        self.assertEqual(dd["satbBarrierSlotInsnsAfter"], 72)
        self.assertEqual(dd["timeGetCurrentSecondsFdivAfter"], 0)

        self.assertEqual(w89["releaseQualification"]["officialUnitTestsStressP8Passed"], 413)
        self.assertEqual(w89["releaseQualification"]["multicoreSuiteP1P4P8Passed"], 78)
        self.assertEqual(w89["releaseQualification"]["wave89AdversarialStressPassed"], 7)
        self.assertEqual(w89["releaseQualification"]["failures"], 0)
        self.assertEqual(w89["runtimeAsanUbsanQualification"]["passed"], 255)
        self.assertEqual(w89["runtimeAsanUbsanQualification"]["asanErrors"], 0)
        self.assertEqual(w89["runtimeAsanUbsanQualification"]["ubsanErrors"], 0)
        self.assertEqual(w89["runtimeTsanQualification"]["wave89TsanWarnings"], 0)
        self.assertEqual(w89["runtimeTsanQualification"]["c8P4ConsecutivePostW75"], 65)
        self.assertEqual(w89["gerbilV019SpotBootstrap"]["freshO1Count"], 185)
        self.assertEqual(w89["gerbilV019SpotBootstrap"]["oldO1Count"], 0)
        self.assertTrue(w89["gerbilV019SpotBootstrap"]["gambitHRegular"])
        self.assertTrue(w89["gerbilV019SpotBootstrap"]["noNestedGit"])

        # Verify docs & admission boundaries
        bp_p = "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        pp_p = "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        bp_txt = (ROOT / bp_p).read_text(encoding="utf-8")
        pp_txt = (ROOT / pp_p).read_text(encoding="utf-8")
        self.assertEqual(receipt["artifactSha256"][bp_p], sha256_file(ROOT / bp_p))
        self.assertEqual(receipt["artifactSha256"][pp_p], sha256_file(ROOT / pp_p))
        self.assertIn("** 93. Wave 89 (Root Cause 67):", bp_txt)
        self.assertIn("66. *Root Cause 66 (Wave 88 — Committed & Pushed:", pp_txt)
        self.assertIn("67. *Root Cause 67 (Wave 89 —", pp_txt)
        self.assertIn("68. *Root Cause 68 (Wave 90", pp_txt)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 190)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

    def test_wave90_dual_bloom_satb_young_scan_card_and_penta_split(self) -> None:
        VENDOR_LIB = ROOT / "vendor/gambit/lib"
        receipt = json.loads(RECEIPT_PATH.read_text(encoding="utf-8"))
        w90 = receipt["verificationResults"]["wave90DualBloomSatbYoungScanCardAndPentaScmSplit"]
        self.assertEqual(w90["wave"], 90)
        self.assertEqual(w90["rootCause"], 68)
        self.assertTrue(w90["zeroAbiBreak"])
        self.assertEqual(w90["publicHeaderDiffLines"], 0)
        self.assertEqual(w90["fiberTouched"], 0)
        self.assertEqual(w90["regenCDirty"], 0)
        self.assertEqual(w90["gambitHygieneHits"], 0)
        self.assertEqual(w90["compileCountOnGcMemTouch"], 1)

        # Verify 12 new pure C23 helpers in lib/_conc/gc_mem.h (10 active + 2 ablated/archived)
        conc_all = read_conc_primitives_tree()
        self.assertEqual(len(w90["newHelpers"]), 12)
        self.assertEqual(len(w90["activeProductionHelpers"]), 10)
        self.assertEqual(len(w90["ablationArchivedHelpers"]), 2)
        for fn in w90["newHelpers"]:
            self.assertIn(fn + "(", conc_all)
        self.assertIn("___CONC_MATURE_BLOOM_WORDS", conc_all)
        self.assertIn("___CONC_MATURE_BLOOM_SHIFT", conc_all)
        self.assertIsNone(re.search(r"\b(wave ?\d+|amp ?\d+|pillar ?\d+|root cause ?\d+)\b", conc_all, re.I))

        # Verify active production runtime wiring across generational, concurrent-major, object-scanning, copy-reservations
        gen_txt = (VENDOR_LIB / "_mem/generational.inc").read_text(encoding="utf-8")
        for sym in (
            "___CONC_MATURE_BLOOM_WORDS",
            "___conc_mature_bloom_block(",
            "___conc_mature_bloom_hash(",
            "___conc_mature_bloom_word_idx(",
            "___conc_mature_bloom_mask(",
            "___conc_remset_young_skip_radix(",
        ):
            self.assertIn(sym, gen_txt)

        cm_txt = (VENDOR_LIB / "_mem/concurrent-major.inc").read_text(encoding="utf-8")
        sc_txt = (VENDOR_LIB / "_mem/section-claim.inc").read_text(encoding="utf-8")
        for sym in (
            "___conc_satb_seen_idx(",
            "___conc_satb_seen_hit(",
        ):
            self.assertIn(sym, cm_txt)
        # Wave 91 unified mature-block Bloom probing into single-source mature_radix_lookup_bloom_ro in section-claim.inc
        self.assertIn("___conc_mature_bloom_block(", sc_txt)
        self.assertIn("___conc_mature_radix_bloom_gate(", sc_txt)
        self.assertIn("mature_radix_lookup_bloom_ro(", cm_txt)

        os_txt = (VENDOR_LIB / "_mem/object-scanning.inc").read_text(encoding="utf-8")
        self.assertIn("mature_radix_lookup_bloom_ro(", os_txt)

        cr_txt = (VENDOR_LIB / "_mem/copy-reservations.inc").read_text(encoding="utf-8")
        self.assertIn("gc_record_card_start_inline(", cr_txt)
        self.assertIn("___conc_gc_card_in_card_off(", cr_txt)
        self.assertNotIn("gc_record_card_start_cold(", cr_txt)

        w91_superseded = {
            "vendor/gambit/lib/_conc/gc_mem.h",
            "vendor/gambit/lib/_mem/concurrent-major.inc",
            "vendor/gambit/lib/_mem/object-scanning.inc",
            "vendor/gambit/lib/_mem/copy-reservations.inc",
            "vendor/gambit/lib/makefile.in",
        }
        for rel_p, exp_sha in w90["modifiedRuntimeFilesSha256"].items():
            if rel_p not in w91_superseded:
                self.assertEqual(sha256_file(ROOT / rel_p), exp_sha, rel_p)

        # Verify Lean 4 #72 & CBMC PSO #84 artifacts and receipt digests
        lean_info = w90["lean4UnboundedNProof"]
        lean_path = ROOT / lean_info["path"]
        self.assertTrue(lean_path.is_file())
        self.assertEqual(lean_info["modelIndex"], 72)
        self.assertEqual(lean_info["publicTheorems"], 62)
        self.assertEqual(lean_info["privateTheorems"], 3)
        self.assertEqual(lean_info["cumulativeFiles"], 72)
        self.assertEqual(lean_info["cumulativeTheorems"], 1957)
        self.assertEqual(lean_info["sorryCount"], 0)
        self.assertEqual(lean_info["warningCount"], 0)
        self.assertEqual(receipt["artifactSha256"][lean_info["path"]], sha256_file(lean_path))
        lean_txt = lean_path.read_text(encoding="utf-8")
        self.assertEqual(sum(1 for l in lean_txt.splitlines() if l.startswith("theorem ")), 62)
        self.assertNotIn("sorry", lean_txt)

        cbmc_info = w90["cbmcPsoDirectInclude"]
        cbmc_path = ROOT / cbmc_info["path"]
        self.assertTrue(cbmc_path.is_file())
        self.assertEqual(cbmc_info["modelIndex"], 84)
        self.assertEqual(cbmc_info["propertiesFailed"], 0)
        self.assertEqual(cbmc_info["propertiesTotal"], 47)
        self.assertEqual(cbmc_info["targetedMutantsKilled"], 7)
        self.assertEqual(cbmc_info["wave89BackCompatFailed"], 0)
        self.assertEqual(cbmc_info["cumulativeModels"], 84)
        self.assertEqual(receipt["artifactSha256"][cbmc_info["path"]], sha256_file(cbmc_path))
        self.assertIn('#include "conc_primitives.h"', cbmc_path.read_text(encoding="utf-8"))

        # Verify penta lossless 0B .scm split (+6,286L -> 275,276L crossing 275k, 686,691 disasm lines, 0B diff)
        mod = w90["pentaScmZeroByteModularization"]
        self.assertEqual(mod["scmFilesSplit"], 5)
        self.assertEqual(mod["scmFragmentsCreated"], 14)
        self.assertEqual(mod["scmAddedLines"], 6286)
        self.assertEqual(mod["cumulativeLines"], 275276)
        self.assertGreaterEqual(mod["cumulativeLines"], 275000)
        self.assertEqual(mod["totalDisasmLines"], 686691)
        self.assertEqual(mod["bodyDiffBytes"], 0)
        self.assertTrue(mod["cIdentical"])
        self.assertTrue(mod["oIdentical"])
        mk_txt = (VENDOR_LIB / "makefile.in").read_text(encoding="latin-1")
        for fmeta in mod["files"]:
            cpath = ROOT / "vendor/gambit" / fmeta["coordinator"]
            self.assertTrue(cpath.is_file(), fmeta["coordinator"])
            self.assertEqual(sha256_file(cpath), fmeta["coord_sha256"])
            for fr in fmeta["fragments"]:
                fpath = ROOT / "vendor/gambit" / fr["path"]
                self.assertTrue(fpath.is_file(), fr["path"])
                self.assertEqual(sha256_file(fpath), fr["sha256"])
                self.assertIn(fr["path"].removeprefix("lib/"), mk_txt)

        # Verify ARM64 disassembly & 4-track sequential qualification
        dd = w90["disassemblyDeltas"]
        self.assertEqual(dd["markCellsSlowBlBefore"], 14)
        self.assertEqual(dd["markCellsSlowBlAfter"], 13)
        self.assertEqual(dd["markCellsSlowSpBefore"], 98)
        self.assertEqual(dd["markCellsSlowSpAfter"], 91)
        self.assertEqual(dd["markArraySlowBlAfter"], 13)
        self.assertEqual(dd["markArraySlowSpAfter"], 107)
        self.assertEqual(dd["scanCompleteHeapChunkSpAfter"], 68)
        self.assertEqual(dd["satbBarrierValInsnsAfter"], 72)
        self.assertEqual(dd["lfQueueTryDequeueSpAfter"], 2)

        self.assertEqual(w90["releaseQualification"]["officialUnitTestsStressP8Passed"], 413)
        self.assertEqual(w90["releaseQualification"]["multicoreSuiteP1P4P8Passed"], 78)
        self.assertEqual(w90["releaseQualification"]["wave90AdversarialStressPassed"], 7)
        self.assertEqual(w90["releaseQualification"]["failures"], 0)
        self.assertEqual(w90["runtimeAsanUbsanQualification"]["passed"], 255)
        self.assertEqual(w90["runtimeAsanUbsanQualification"]["asanErrors"], 0)
        self.assertEqual(w90["runtimeAsanUbsanQualification"]["ubsanErrors"], 0)
        self.assertEqual(w90["runtimeTsanQualification"]["wave90TsanWarnings"], 0)
        self.assertEqual(w90["runtimeTsanQualification"]["c8P4ConsecutivePostW75"], 66)
        self.assertEqual(w90["gerbilV019SpotBootstrap"]["freshO1Count"], 185)
        self.assertEqual(w90["gerbilV019SpotBootstrap"]["oldO1Count"], 0)
        self.assertTrue(w90["gerbilV019SpotBootstrap"]["gambitHRegular"])
        self.assertTrue(w90["gerbilV019SpotBootstrap"]["noNestedGit"])

        # Verify docs, Wave 89 pushed SHAs, and admission boundaries
        w89 = receipt["verificationResults"]["wave89ExactSatbBloomDirectTimeAndQuadScmSplit"]
        self.assertEqual(w89["status"], "committed_and_pushed")
        self.assertEqual(w89["vendorGambitPushedSha"], "72a22773e25dbc6fe248b7b721f5153d64bef7c6")
        self.assertEqual(w89["outerRepoPushedSha"], "09da1c3bca4a49cf94a282613d49d2d3d87a1a29")

        bp_p = "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        pp_p = "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        bp_txt = (ROOT / bp_p).read_text(encoding="utf-8")
        pp_txt = (ROOT / pp_p).read_text(encoding="utf-8")
        self.assertEqual(receipt["artifactSha256"][bp_p], sha256_file(ROOT / bp_p))
        self.assertEqual(receipt["artifactSha256"][pp_p], sha256_file(ROOT / pp_p))
        self.assertIn("** 94. Wave 90 (Root Cause 68):", bp_txt)
        self.assertIn("67. *Root Cause 67 (Wave 89 — Committed & Pushed:", pp_txt)
        self.assertIn("68. *Root Cause 68 (Wave 90 —", pp_txt)
        self.assertIn("69. *Root Cause 69 (Wave 91", pp_txt)
        self.assertGreaterEqual(len(receipt["artifactSha256"]), 192)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])


    def test_wave91_single_source_mature_bloom_satb_neg_memo_and_act2_young_bypass(self) -> None:
        VENDOR_LIB = ROOT / "vendor/gambit/lib"
        receipt = json.loads(RECEIPT_PATH.read_text(encoding="utf-8"))
        w91 = receipt["verificationResults"]["wave91SingleSourceMatureBloomSatbNegMemoAndAct2YoungBypass"]
        self.assertEqual(w91["rootCauseIndex"], 69)
        self.assertEqual(w91["waveIndex"], 91)
        self.assertTrue(w91["zeroAbiBreak"])
        self.assertEqual(w91["publicHeaderDiffLines"], 0)
        self.assertEqual(w91["fiberTouched"], 0)
        self.assertEqual(w91["regenCDirty"], 0)
        self.assertEqual(w91["gambitHygieneHits"], 0)
        self.assertEqual(w91["compileCountOnGcMemTouch"], 1)

        # Verify 6 new pure C23 helpers in lib/_conc/gc_mem.h (6/6 active)
        conc_all = read_conc_primitives_tree()
        self.assertEqual(len(w91["newHelpers"]), 6)
        self.assertEqual(len(w91["activeProductionHelpers"]), 6)
        self.assertEqual(len(w91["ablationArchivedHelpers"]), 0)
        for fn in w91["newHelpers"]:
            self.assertIn(fn + "(", conc_all)
        self.assertIsNone(re.search(r"\b(wave ?\d+|amp ?\d+|pillar ?\d+|root cause ?\d+)\b", conc_all, re.I))

        # Verify active production runtime wiring across section-claim, object-scanning, copy-reservations, concurrent-major, concurrent.scm
        sc_txt = (VENDOR_LIB / "_mem/section-claim.inc").read_text(encoding="utf-8")
        self.assertIn("mature_radix_lookup_bloom_ro", sc_txt)
        self.assertIn("___conc_mature_radix_bloom_gate(", sc_txt)

        os_txt = (VENDOR_LIB / "_mem/object-scanning.inc").read_text(encoding="utf-8")
        for sym in (
            "___conc_scan_mature_miss_young_bypass(",
            "___conc_scan_act2_skip_decision(",
            "mature_radix_lookup_bloom_ro(",
        ):
            self.assertIn(sym, os_txt)

        cr_txt = (VENDOR_LIB / "_mem/copy-reservations.inc").read_text(encoding="utf-8")
        self.assertIn("mature_radix_lookup_bloom_ro(", cr_txt)

        cm_txt = (VENDOR_LIB / "_mem/concurrent-major.inc").read_text(encoding="utf-8")
        for sym in (
            "mature_radix_lookup_bloom_ro(",
            "___conc_satb_seen_cache_action(",
            "___conc_satb_negative_memo_admissible(",
        ):
            self.assertIn(sym, cm_txt)

        conc_scm = (VENDOR_LIB / "gambit/concurrent/concurrent.scm").read_text(encoding="utf-8")
        for sym in (
            "___conc_satb_seen_idx(",
            "___conc_satb_seen_hit(",
            "___conc_satb_conc_stage_filter(",
        ):
            self.assertIn(sym, conc_scm)

        for rel_p, exp_sha in w91["modifiedRuntimeFilesSha256"].items():
            self.assertEqual(sha256_file(ROOT / rel_p), exp_sha, rel_p)

        # Verify Lean 4 #73 & CBMC PSO #85 artifacts and receipt digests
        lean_info = w91["lean4UnboundedNProof"]
        lean_path = ROOT / lean_info["path"]
        self.assertTrue(lean_path.is_file())
        self.assertEqual(lean_info["modelIndex"], 73)
        self.assertEqual(lean_info["publicTheorems"], 59)
        self.assertEqual(lean_info["privateTheorems"], 9)
        self.assertEqual(lean_info["cumulativeFiles"], 73)
        self.assertEqual(lean_info["cumulativeTheorems"], 2016)
        self.assertGreaterEqual(lean_info["cumulativeTheorems"], 2000)
        self.assertEqual(lean_info["sorryCount"], 0)
        self.assertEqual(lean_info["warningCount"], 0)
        self.assertEqual(receipt["artifactSha256"][lean_info["path"]], sha256_file(lean_path))
        lean_txt = lean_path.read_text(encoding="utf-8")
        self.assertEqual(sum(1 for l in lean_txt.splitlines() if l.startswith("theorem ")), 59)
        self.assertNotIn("sorry", lean_txt)

        cbmc_info = w91["cbmcPsoDirectInclude"]
        cbmc_path = ROOT / cbmc_info["path"]
        self.assertTrue(cbmc_path.is_file())
        self.assertEqual(cbmc_info["modelIndex"], 85)
        self.assertEqual(cbmc_info["propertiesFailed"], 0)
        self.assertEqual(cbmc_info["propertiesTotal"], 65)
        self.assertEqual(cbmc_info["targetedMutantsKilled"], 7)
        self.assertEqual(cbmc_info["wave90BackCompatFailed"], 0)
        self.assertEqual(cbmc_info["cumulativeModels"], 85)
        self.assertEqual(receipt["artifactSha256"][cbmc_info["path"]], sha256_file(cbmc_path))
        self.assertIn('#include "conc_primitives.h"', cbmc_path.read_text(encoding="utf-8"))

        # Verify hepta lossless 0B .scm split (+5,995L -> 281,271L crossing 280k, 602,866 disasm lines, 0B diff)
        mod = w91["heptaScmZeroByteModularization"]
        self.assertEqual(mod["scmFilesSplit"], 7)
        self.assertEqual(mod["scmFragmentsCreated"], 18)
        self.assertEqual(mod["scmAddedLines"], 5995)
        self.assertEqual(mod["cumulativeLines"], 281271)
        self.assertGreaterEqual(mod["cumulativeLines"], 280000)
        self.assertEqual(mod["totalDisasmLines"], 602866)
        self.assertEqual(mod["bodyDiffBytes"], 0)
        self.assertTrue(mod["cIdentical"])
        self.assertTrue(mod["oIdentical"])
        mk_txt = (VENDOR_LIB / "makefile.in").read_text(encoding="latin-1")
        for fmeta in mod["files"]:
            cpath = ROOT / "vendor/gambit" / fmeta["coordinator"]
            self.assertTrue(cpath.is_file(), fmeta["coordinator"])
            self.assertEqual(sha256_file(cpath), fmeta["coord_sha256"])
            for fr in fmeta["fragments"]:
                fpath = ROOT / "vendor/gambit" / fr["path"]
                self.assertTrue(fpath.is_file(), fr["path"])
                self.assertEqual(sha256_file(fpath), fr["sha256"])
                self.assertIn(fr["path"].removeprefix("lib/"), mk_txt)

        # Verify ARM64 disassembly & 4-track sequential qualification
        dd = w91["disassemblyDeltas"]
        self.assertEqual(dd["matureRadixLookupRoAfter"], "74/0/0")
        self.assertEqual(dd["scanCompleteHeapChunkSpAfter"], 68)
        self.assertEqual(dd["scanResolveMatureMissColdInsnsBefore"], 115)
        self.assertEqual(dd["scanResolveMatureMissColdInsnsAfter"], 95)
        self.assertEqual(dd["markCellsSlowSpAfter"], 91)
        self.assertEqual(dd["markArraySlowSpAfter"], 107)
        self.assertEqual(dd["censusArraySpAfter"], 87)
        self.assertEqual(dd["lfQueueTryDequeueSpAfter"], 2)
        self.assertEqual(dd["wsDequeTryPopInsnsBefore"], 167)
        self.assertEqual(dd["wsDequeTryPopInsnsAfter"], 166)
        self.assertEqual(dd["wsDequeTryPopSpAfter"], 2)

        self.assertEqual(w91["releaseQualification"]["officialUnitTestsStressP8Passed"], 413)
        self.assertEqual(w91["releaseQualification"]["multicoreSuiteP1P4P8Passed"], 78)
        self.assertEqual(w91["releaseQualification"]["wave91AdversarialStressPassed"], 7)
        self.assertEqual(w91["releaseQualification"]["failures"], 0)
        self.assertEqual(w91["runtimeAsanUbsanQualification"]["passed"], 255)
        self.assertEqual(w91["runtimeAsanUbsanQualification"]["asanErrors"], 0)
        self.assertEqual(w91["runtimeAsanUbsanQualification"]["ubsanErrors"], 0)
        self.assertEqual(w91["runtimeTsanQualification"]["wave91TsanWarnings"], 0)
        self.assertEqual(w91["runtimeTsanQualification"]["c8P4ConsecutivePostW75"], 67)
        self.assertEqual(w91["gerbilV019SpotBootstrap"]["freshO1Count"], 185)
        self.assertEqual(w91["gerbilV019SpotBootstrap"]["oldO1Count"], 0)
        self.assertTrue(w91["gerbilV019SpotBootstrap"]["gambitHRegular"])
        self.assertTrue(w91["gerbilV019SpotBootstrap"]["noNestedGit"])

        # Verify Wave 90 pushed SHAs, docs, artifactSha256=194, and admission boundaries
        w90 = receipt["verificationResults"]["wave90DualBloomSatbYoungScanCardAndPentaScmSplit"]
        self.assertEqual(w90["status"], "committed_and_pushed")
        self.assertEqual(w90["vendorGambitPushedSha"], "098633f2751ba674f4053fb2c4be93f4b0616e72")
        self.assertEqual(w90["outerRepoPushedSha"], "d04e53141abaa1108ebfba567034243b0772f041")

        bp_p = "dev/refactoring/modern-c/amp1-c23-integration-blueprint.org"
        pp_p = "dev/refactoring/modern-c/modern-gc-paper-progress-and-evidence-chain.org"
        bp_txt = (ROOT / bp_p).read_text(encoding="utf-8")
        pp_txt = (ROOT / pp_p).read_text(encoding="utf-8")
        self.assertEqual(receipt["artifactSha256"][bp_p], sha256_file(ROOT / bp_p))
        self.assertEqual(receipt["artifactSha256"][pp_p], sha256_file(ROOT / pp_p))
        self.assertIn("** 95. Wave 91 (Root Cause 69):", bp_txt)
        self.assertIn("68. *Root Cause 68 (Wave 90 — Committed & Pushed:", pp_txt)
        self.assertIn("69. *Root Cause 69 (Wave 91 —", pp_txt)
        self.assertIn("70. *Root Cause 70 (Wave 92+", pp_txt)
        self.assertEqual(len(receipt["artifactSha256"]), 194)
        self.assertFalse(receipt["admissionBoundaries"]["nativeRuntimeAdmitted"])
        self.assertFalse(receipt["admissionBoundaries"]["releaseAdmitted"])

if __name__ == "__main__":
    unittest.main()
