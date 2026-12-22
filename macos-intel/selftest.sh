#!/usr/bin/env bash
# Check that a backend generates correct text on this machine, and how fast.
#
#   ./selftest.sh metal                 # uses the first .gguf in the models folder
#   ./selftest.sh vulkan path/to/model.gguf
#
# GPU backends can fail silently: the program runs, reports the GPU, and
# produces fluent-looking garbage. This runs a short deterministic generation
# with the same settings ./llama.sh uses and checks the answer.
#
# Overridable environment variables:
#   LLAMA_WORKSPACE  workspace dir (default: ~/llama-macos-intel)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/common.sh"

BACKEND="${1:-}"
MODEL="${2:-}"
case "$BACKEND" in
  metal|vulkan) ;;
  *) die "Usage: ./selftest.sh <metal|vulkan> [model.gguf]" ;;
esac

BIN="$ROOT/src-$BACKEND/build/bin/llama-completion"
[[ -x "$BIN" ]] || die "No llama-completion in the $BACKEND build ($BIN).
  Build it with ./build-$BACKEND.sh (very old llama.cpp versions do not include it)."

if [[ -z "$MODEL" ]]; then
  MODEL="$(ls "$ROOT"/models/*.gguf 2>/dev/null | head -1 || true)"
fi
[[ -n "$MODEL" && -f "$MODEL" ]] \
  || die "No model found. Put a .gguf file in $ROOT/models or pass its path."

backend_env "$BACKEND"
mkdir -p "$ROOT/logs"
LOG="$ROOT/logs/selftest-$BACKEND.log"
PROMPT="The capital of France is"

say "Testing the $BACKEND backend with $(basename "$MODEL")"
OUT="$("$BIN" -m "$MODEL" -ngl 999 -c 2048 -n 24 --temp 0 -no-cnv -p "$PROMPT" \
        < /dev/null 2> "$LOG")" \
  || die "The test run failed to start or crashed. See $LOG"

echo "    $OUT" | tr '\n' ' '; echo

case "$OUT" in
  *[Pp]aris*)
    say "PASS: $BACKEND output is correct"
    ;;
  *)
    die "FAIL: $BACKEND produced wrong output (expected the answer to mention Paris).
  The backend is computing garbage on this machine. See BUILD-macos-intel.md,
  'Troubleshooting', and the full log at $LOG"
    ;;
esac

# Speed, measured by llama-bench after a warm-up (the first few tokens of any
# run are slow while the GPU compiles its shaders, so timing a short
# generation would be misleading).
BENCH="$ROOT/src-$BACKEND/build/bin/llama-bench"
if [[ -x "$BENCH" ]]; then
  say "Measuring speed: pp512 = reading a prompt, tg128 = generating (tokens per second)"
  # shellcheck disable=SC2046
  "$BENCH" -m "$MODEL" -ngl 99 -r 2 $(bench_flags "$BACKEND" "$BENCH") 2>> "$LOG" \
    | grep -E '^\|' || say "Benchmark did not produce a result. See $LOG"
fi
