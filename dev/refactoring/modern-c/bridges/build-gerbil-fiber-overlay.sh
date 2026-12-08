#!/usr/bin/env bash
# Builds an isolated Gambit-ABI native module overlay for Gerbil-SMP so that
# Gerbil `gxi` / `gxc` programs (including Kontinuum) can load the full native
# C-compiled `(gambit fiber)` runtime (with its `srfi/226`, `srfi/230`,
# `gambit/effect`, and `gambit/concurrent` dependencies) via `-:~~lib=<overlay>`
# without mutating the `gerbil-smp` worktree or shared Gambit install.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
GAMBIT_SRC="${GAMBIT_SRC:-$REPO_ROOT/.cache/benchmarks/modern-c-head-build/lib}"
CLEAN_OVERLAY="${CLEAN_OVERLAY:-/Users/guangtao/.gemini/antigravity/brain/6b813128-4afe-4fd4-9d8b-e28f9d5bce75/scratch/m41_lib_overlay}"
GERBIL_HOME="${GERBIL_HOME:-$REPO_ROOT/.data/worktrees/gerbil-smp/build}"
OUT_DIR="${1:-$REPO_ROOT/.cache/benchmarks/gerbil-fiber-overlay}"

GSC="$GERBIL_HOME/bin/gsc"
GXI="$GERBIL_HOME/bin/gxi"

# Query Gerbil-SMP's underlying Gambit install paths
GAMBIT_PATHS=$("$GXI" -e '(display (path-expand "~~lib")) (display "|") (display (path-expand "~~bin")) (display "|") (display (path-expand "~~include")) (newline)')
BASE_LIB="${GAMBIT_PATHS%%|*}"
REST="${GAMBIT_PATHS#*|}"
BASE_BIN="${REST%%|*}"
BASE_INC="${REST#*|}"
BASE_LIB="${BASE_LIB%/}"
BASE_BIN="${BASE_BIN%/}"
BASE_INC="${BASE_INC%/}"

echo "Building Gerbil-SMP native (gambit fiber) overlay at: $OUT_DIR"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/gambit" "$OUT_DIR/srfi"

# Link core Gambit headers/files from Gerbil-SMP's Gambit lib
for item in "$BASE_LIB"/*; do
  base="$(basename "$item")"
  if [[ "$base" != "gambit" && "$base" != "srfi" ]]; then
    ln -s "$item" "$OUT_DIR/$base"
  fi
done

# Ensure _define-library and core (gambit) metadata exist for R7RS ##build-module
if [[ ! -e "$OUT_DIR/_define-library" && -d "$GAMBIT_SRC/_define-library" ]]; then
  ln -s "$GAMBIT_SRC/_define-library" "$OUT_DIR/_define-library"
fi
for f in gambit.sld gambit.scm gambit#.scm; do
  if [[ -f "$GAMBIT_SRC/gambit/$f" ]]; then
    ln -s "$GAMBIT_SRC/gambit/$f" "$OUT_DIR/gambit/$f"
  fi
done

# Copy needed clean stdlib sources (gambit/prim, srfi/230, srfi/226, gambit/effect, gambit/concurrent, gambit/fiber)
SRC_226="$GAMBIT_SRC/srfi/226"
SRC_EFF="$GAMBIT_SRC/gambit/effect"
if [[ -d "$CLEAN_OVERLAY/srfi/226" ]]; then SRC_226="$CLEAN_OVERLAY/srfi/226"; fi
if [[ -d "$CLEAN_OVERLAY/gambit/effect" ]]; then SRC_EFF="$CLEAN_OVERLAY/gambit/effect"; fi

cp -R "$GAMBIT_SRC/gambit/prim" "$OUT_DIR/gambit/prim"
cp -R "$GAMBIT_SRC/srfi/230" "$OUT_DIR/srfi/230"
cp -R "$SRC_226" "$OUT_DIR/srfi/226"
cp -R "$SRC_EFF" "$OUT_DIR/gambit/effect"
if grep -q 'wb_young_lo_' "$BASE_INC/gambit.h"; then
  cp -R "$GAMBIT_SRC/gambit/concurrent" "$OUT_DIR/gambit/concurrent"
else
  # Extract ABI-matching lib/gambit/concurrent from the exact Gambit commit
  # embedded in Gerbil-SMP (detected from `gsc -v`).
  G_VER=$("$GSC" -v | head -n 1 | awk '{print $1}')
  G_REV="${G_VER##*-g}"
  echo "  -> extracting ABI-matched lib/gambit/concurrent from vendor/gambit@${G_REV}"
  mkdir -p "$OUT_DIR/gambit/concurrent"
  git -C "$REPO_ROOT/vendor/gambit" archive "$G_REV" -- lib/gambit/concurrent | \
    tar -x -C "$OUT_DIR" --strip-components=1
fi
cp -R "$GAMBIT_SRC/gambit/fiber" "$OUT_DIR/gambit/fiber"

# Remove any pre-built artifacts from the different Gambit ABI
find "$OUT_DIR/gambit" "$OUT_DIR/srfi" -maxdepth 2 -type d -name '*@gambit*' -exec rm -rf {} +
find "$OUT_DIR/gambit" "$OUT_DIR/srfi" -maxdepth 2 -type f \( -name '*.o1' -o -name '*.c' \) -delete

OPTS="~~bin=$BASE_BIN,~~lib=$OUT_DIR,~~include=$BASE_INC"

build_mod() {
  local dir="$1"
  local mod="$2"
  local modref="$3"
  echo "  -> compiling $modref for Gerbil-SMP Gambit ABI..."
  (
    cd "$OUT_DIR/$dir"
    "$GSC" "-:$OPTS" -f -e \
      "(let ((x (##build-module \"$mod\" (quote C) (quote ((module-ref $modref)(cc-options \"-std=c23\")(warnings)))))) (if (not x) (begin (println \"*** FAILED: $modref\") (exit 1))))"
  )
}

build_mod "srfi/230" "230" "srfi/230"
build_mod "srfi/226" "226" "srfi/226"
build_mod "gambit/effect" "effect" "gambit/effect"
build_mod "gambit/concurrent" "concurrent" "gambit/concurrent"
build_mod "gambit/fiber" "fiber" "gambit/fiber"

echo "GERBIL_FIBER_OVERLAY_OK: $OUT_DIR"
