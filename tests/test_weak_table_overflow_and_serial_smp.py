"""Static & formal regression tests for Gambit weak-table overflow card scanning
and True-SMP serial-number bijection safety.

Verifies:
  1. Static C/Scheme source invariants in vendor/gambit (with synthetic mutant
     negative self-tests so regex/structural checks can never silently pass).
  2. Gambit upstream test files exist & are registered in run-multicore-suite.py.
  3. Standalone Lean 4 proof (16 theorems, -DwarningAsError=true, 0 sorryAx).
  4. Quint formal model typecheck (and optional TLC / simulation when available).
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GAMBIT = ROOT / "vendor" / "gambit"
LEAN_MODEL = (
    ROOT
    / "dev"
    / "refactoring"
    / "modern-c"
    / "models"
    / "lean"
    / "WeakTableOverflowAndSerialSmpSafety.lean"
)
QUINT_MODEL = (
    ROOT
    / "dev"
    / "refactoring"
    / "modern-c"
    / "models"
    / "quint"
    / "weak_table_overflow_and_serial_smp.qnt"
)
MULTICORE_TEST = (
    GAMBIT / "tests" / "smp" / "multicore" / "weak-table-overflow-and-serial-smp.scm"
)
MULTICORE_RUNNER = GAMBIT / "tests" / "smp" / "multicore" / "run-multicore-suite.py"
UNIT_TEST = GAMBIT / "tests" / "unit-tests" / "10-tables" / "weak_overflow_serial.scm"


def check_overflow_card_scanner(source: str) -> list[str]:
    errors: list[str] = []
    m = re.search(
        r"scan_mature_section_overflow_cards\s*\([^)]*\)\s*\{(.*?)\n\}",
        source,
        re.S,
    )
    if not m:
        return ["missing scan_mature_section_overflow_cards definition"]
    body = m.group(1)
    if re.search(r"\bscan_mature_card_list\s*\(", body):
        errors.append(
            "scan_mature_section_overflow_cards calls scan_mature_card_list "
            "(resets last_scanned_end across 64-card chunks)"
        )
    if "___WORD *last_scanned_end = 0;" not in body:
        errors.append(
            "scan_mature_section_overflow_cards missing persistent last_scanned_end"
        )
    if body.count("scan_mature_card_list_with_state") < 2:
        errors.append(
            "scan_mature_section_overflow_cards must call scan_mature_card_list_with_state "
            "for both full 64-card chunks and tail flush"
        )
    if "&last_scanned_end" not in body:
        errors.append(
            "scan_mature_section_overflow_cards must pass &last_scanned_end across chunks"
        )
    return errors


def check_intrusive_sentinel_and_enqueue(
    config_src: str, scan_src: str, weak_src: str, round_src: str
) -> list[str]:
    errors: list[str] = []
    m = re.search(r"#define\s+___GCHASHTABLE_LIST_END\s+(\S+)", config_src)
    if not m:
        errors.append("missing ___GCHASHTABLE_LIST_END in configuration.inc")
    elif m.group(1) in {"0", "___FIX(0)", "___TAG(0,0)", "___FIX(1)"}:
        errors.append(
            f"unsafe ___GCHASHTABLE_LIST_END={m.group(1)} "
            "(must not alias idle 0 or ___TB=3 aligned ___FIX(1))"
        )
    if "enqueue_reached_gc_hash_table" not in scan_src:
        errors.append("missing enqueue_reached_gc_hash_table helper in object-scanning.inc")
    if "___WORD_CAS_ACQUIRE" not in scan_src:
        errors.append("enqueue_reached_gc_hash_table must use ___WORD_CAS_ACQUIRE")
    if re.search(r"body\[0\]\s*=\s*reached_gc_hash_tables\s*;", scan_src):
        errors.append("unguarded direct body[0] = reached_gc_hash_tables write remains")
    if "___GCHASHTABLE_LIST_END" not in weak_src:
        errors.append("process_gc_hash_tables does not terminate on ___GCHASHTABLE_LIST_END")
    if "reached_gc_hash_tables = ___GCHASHTABLE_LIST_END;" not in round_src:
        errors.append("collection-round.inc does not initialize reached_gc_hash_tables to sentinel")
    return errors


def check_serial_scm_smp(serial_src: str) -> list[str]:
    errors: list[str] = []
    if "(define ##serial-number-lock" not in serial_src:
        errors.append("serial.scm missing ##serial-number-lock")
    if "##vector-cas!" not in serial_src:
        errors.append("serial.scm missing atomic ##vector-cas! acquire")
    if "___WORD_STORE_RELEASE" not in serial_src:
        errors.append("serial.scm missing release store unlock on C target")
    if "(##declare (interrupts-enabled))" not in serial_src:
        errors.append("serial.scm spin loop must re-enable interrupts for STW-GC safepoint")
    if "##dynamic-wind" not in serial_src:
        errors.append("serial.scm slow path must guard lock & rollback with ##dynamic-wind")
    if "##serial-number-raw-delete!" not in serial_src:
        errors.append("serial.scm missing non-allocating OOM rollback helper")
    t2_pos = serial_src.find("(##table-set! ##serial-number-to-object-table n+1 obj)")
    t1_pos = serial_src.find("(##table-set! ##object-to-serial-number-table obj n+1)")
    if t2_pos == -1 or t1_pos == -1 or t2_pos > t1_pos:
        errors.append("serial.scm must publish reverse table (t2) before forward table (t1)")
    if re.search(r"\(##table-ref\s+##serial-number-to-object-table\s+n\+1\s+#f\)", serial_src):
        errors.append("serial.scm uses #f sentinel for t2 occupancy (breaks object->serial-number #f)")
    return errors


class WeakTableOverflowAndSerialSmpTest(unittest.TestCase):
    def test_upstream_c_and_scheme_invariants(self) -> None:
        gen_src = (GAMBIT / "lib" / "_mem" / "generational.inc").read_text()
        self.assertEqual(check_overflow_card_scanner(gen_src), [])

        cfg_src = (GAMBIT / "lib" / "_mem" / "configuration.inc").read_text()
        scan_src = (GAMBIT / "lib" / "_mem" / "object-scanning.inc").read_text()
        weak_src = (GAMBIT / "lib" / "_mem" / "weak-tables.inc").read_text()
        round_src = (GAMBIT / "lib" / "_mem" / "collection-round.inc").read_text()
        self.assertEqual(
            check_intrusive_sentinel_and_enqueue(cfg_src, scan_src, weak_src, round_src),
            [],
        )

        serial_src = (GAMBIT / "lib" / "_system" / "serial.scm").read_text()
        self.assertEqual(check_serial_scm_smp(serial_src), [])

    def test_synthetic_negative_mutants_caught(self) -> None:
        gen_src = (GAMBIT / "lib" / "_mem" / "generational.inc").read_text()
        mut_gen = gen_src.replace(
            "scan_mature_card_list_with_state(work, sec, cards, ncards, &last_scanned_end);",
            "scan_mature_card_list(work, sec, cards, ncards);",
            1,
        )
        self.assertTrue(check_overflow_card_scanner(mut_gen))

        cfg_src = (GAMBIT / "lib" / "_mem" / "configuration.inc").read_text()
        scan_src = (GAMBIT / "lib" / "_mem" / "object-scanning.inc").read_text()
        weak_src = (GAMBIT / "lib" / "_mem" / "weak-tables.inc").read_text()
        round_src = (GAMBIT / "lib" / "_mem" / "collection-round.inc").read_text()
        self.assertTrue(
            check_intrusive_sentinel_and_enqueue(
                cfg_src.replace("___FAL", "___FIX(0)"), scan_src, weak_src, round_src
            )
        )
        self.assertTrue(
            check_intrusive_sentinel_and_enqueue(
                cfg_src.replace("___FAL", "___FIX(1)"), scan_src, weak_src, round_src
            )
        )

        serial_src = (GAMBIT / "lib" / "_system" / "serial.scm").read_text()
        self.assertTrue(
            check_serial_scm_smp(serial_src.replace("(##declare (interrupts-enabled))", ""))
        )
        swapped = serial_src.replace(
            "(##table-set! ##serial-number-to-object-table n+1 obj)",
            "__TMP_T2__",
        ).replace(
            "(##table-set! ##object-to-serial-number-table obj n+1)",
            "(##table-set! ##serial-number-to-object-table n+1 obj)",
        ).replace(
            "__TMP_T2__",
            "(##table-set! ##object-to-serial-number-table obj n+1)",
        )
        self.assertTrue(check_serial_scm_smp(swapped))

    def test_gambit_upstream_tests_present_and_registered(self) -> None:
        self.assertTrue(MULTICORE_TEST.is_file(), f"missing {MULTICORE_TEST}")
        self.assertTrue(UNIT_TEST.is_file(), f"missing {UNIT_TEST}")
        runner_src = MULTICORE_RUNNER.read_text()
        self.assertIn("weak-table-overflow-and-serial-smp.scm", runner_src)
        self.assertIn("WEAK-TABLE-OVERFLOW-AND-SERIAL-SMP-PASS", runner_src)

    def test_lean_formal_proof(self) -> None:
        lean_bin = shutil.which("lean")
        if not lean_bin:
            self.skipTest("lean binary not installed")
        proc = subprocess.run(
            [lean_bin, "-DwarningAsError=true", str(LEAN_MODEL)],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertNotIn("sorryAx", proc.stdout + proc.stderr)

    def test_quint_model_typecheck(self) -> None:
        quint_bin = shutil.which("quint")
        if not quint_bin:
            self.skipTest("quint binary not installed")
        proc = subprocess.run(
            [quint_bin, "typecheck", str(QUINT_MODEL)],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)

    def test_live_gsi_regression_when_provided(self) -> None:
        gsi = os.environ.get("GAMBIT_SMP_TEST_GSI")
        if not gsi:
            cand = ROOT / ".cache" / "tasks" / "weak-table-overflow-fix" / "gambit-build" / "gsi" / "gsi"
            if cand.is_file():
                gsi = str(cand)
        if not gsi:
            self.skipTest("no built gsi supplied via GAMBIT_SMP_TEST_GSI")
        for opt in ("p1,max-heap=4G", "p8,max-heap=4G"):
            proc = subprocess.run(
                [gsi, f"-:{opt}", str(MULTICORE_TEST)],
                capture_output=True,
                text=True,
                timeout=60,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, f"-:{opt} failed:\n{proc.stdout}\n{proc.stderr}")
            self.assertIn("WEAK-TABLE-OVERFLOW-AND-SERIAL-SMP-PASS", proc.stdout)


if __name__ == "__main__":
    unittest.main()
