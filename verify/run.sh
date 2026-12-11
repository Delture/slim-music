#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$HOME/.cargo/bin:$HOME/.local/bin:$PATH"

echo "=== 1/4 Z3 SMT Invariant Proofs ==="
uv run --with z3-solver python3 "$ROOT/verify/prove_invariants.py" --mode fixed

echo "=== 2/4 TLA+ / TLC Statechart Model Checking ==="
SC="$HOME/.gemini/config/plugins/pstack/skills/statechart/scripts/statechart"
TMP_OUT="$(mktemp -d)"
trap 'rm -rf "$TMP_OUT"' EXIT

for spec in AudioCacheFixed PlaybackFixed SessionLikeAndLogoutFixed; do
  echo "--- TLC $spec ---"
  if [ -x "$SC" ]; then
    "$SC" "$ROOT/verify/tla/${spec}.tla" --view "$ROOT/verify/tla/${spec}.view.mjs" --out "$TMP_OUT/$spec"
  else
    JAR="$(mise where http:tla2tools 2>/dev/null || true)/tla2tools.jar"
    java -XX:+UseParallelGC -cp "$JAR" tlc2.TLC -config "$ROOT/verify/tla/${spec}.cfg" "$ROOT/verify/tla/${spec}.tla"
  fi
done

echo "=== 3/4 Rust Unit + Proptest Property Suite ==="
cargo test --manifest-path "$ROOT/src-tauri/Cargo.toml"

echo "=== 4/4 Frontend Vitest + Fast-Check + Structural Invariants ==="
"$ROOT/node_modules/.bin/vitest" run --dir "$ROOT"

echo "=== ALL FORMAL PROOFS, MODEL CHECKS, AND PROPERTY TESTS PASSED ==="
