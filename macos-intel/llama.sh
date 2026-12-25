#!/usr/bin/env bash
# Launch llama-server with either the Metal or the Vulkan build.
#
#   ./llama.sh vulkan                      serve every model in the models folder
#   ./llama.sh vulkan -m ~/llama-macos-intel/models/some-model.gguf
#   ./llama.sh metal  --list-devices
#
# Anything after the backend name is passed straight to llama-server, so all
# of its flags work here (-c, -ngl, -hf, --port, ...). Defaults added for you
# unless you override them: --host 127.0.0.1 --port 8080 -ngl 999 -c 8192.
# The chat WebUI is served by llama-server itself at http://127.0.0.1:8080
#
# Always start the builds through this script: it applies the runtime settings
# each backend needs on Intel Macs (see backend_env in common.sh).
#
# Overridable environment variables:
#   LLAMA_WORKSPACE          workspace dir (default: ~/llama-macos-intel)
#   LLAMA_PORT               server/WebUI port (default: 8080)
#   LLAMA_INTEL_METAL_FIXES  set to 0 to skip the Intel-Mac Metal settings
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/common.sh"

PORT="${LLAMA_PORT:-8080}"

usage() {
  sed -n '2,12p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
  exit 1
}

[[ $# -ge 1 ]] || usage
BACKEND="$1"; shift
case "$BACKEND" in
  metal|vulkan) ;;
  *) echo "Unknown backend '$BACKEND' (expected 'metal' or 'vulkan')" >&2; usage ;;
esac

BIN="$ROOT/src-$BACKEND/build/bin/llama-server"
if [[ ! -x "$BIN" ]]; then
  echo "No $BACKEND build found at $BIN" >&2
  echo "Build it first with: ./build-$BACKEND.sh" >&2
  exit 1
fi

backend_env "$BACKEND"

ARGS=("$@")
has_flag() {
  local f want
  for f in "${ARGS[@]+"${ARGS[@]}"}"; do
    for want in "$@"; do
      [[ "$f" == "$want" ]] && return 0
    done
  done
  return 1
}

# Informational flags: run them as-is, without server defaults or a banner.
if has_flag --list-devices --help -h --usage --version; then
  exec "$BIN" "${ARGS[@]}"
fi

# Add defaults only when the caller hasn't set them.
has_flag --host                              || ARGS+=(--host 127.0.0.1)
has_flag --port                              || ARGS+=(--port "$PORT")
has_flag -ngl --gpu-layers --n-gpu-layers    || ARGS+=(-ngl 999)
# Many models default to a context far larger than an 8 GB card can hold.
has_flag -c --ctx-size                       || ARGS+=(-c 8192)
# No model named: serve every .gguf in the models folder ("router" mode). The
# chat WebUI then offers a model picker and each model is loaded on demand.
# One model at a time, so that switching frees the card's memory first.
if ! has_flag -m --model -mu --model-url -hf -hfr --hf-repo --models-dir --models-preset; then
  mkdir -p "$ROOT/models"
  ARGS+=(--models-dir "$ROOT/models" --models-max 1)
fi

# Report the port actually in effect (caller may have passed their own --port).
prev=""
for a in "${ARGS[@]}"; do
  if [[ "$prev" == "--port" ]]; then PORT="$a"; fi
  prev="$a"
done

echo "==> Starting llama-server [$BACKEND] on http://127.0.0.1:$PORT"
exec "$BIN" "${ARGS[@]}"
