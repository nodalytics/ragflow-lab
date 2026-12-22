#!/usr/bin/env bash
# The coding model on the lab: llama.cpp's server in Docker on one GPU, serving an OpenAI-compatible API and Anthropic's
# Messages API on 127.0.0.1, published at https://coder.stbfarm.org behind API keys. Run by ../lab.sh coder ..., by the
# CD step (../deploy/cd.sh) and by CI (check). Ollama served it until 2026-12-21; it serves this model architecture
# (qwen35) one request at a time, and llama.cpp serves CODER_PARALLEL at once, each with CODER_CONTEXT.
#   coder.sh up [--wait]      fetch the model if missing, start the server; --wait: until it answers
#   coder.sh status           container, GPU, slots and health
#   coder.sh guard            restart a server that lost its GPU or stopped answering (deploy/cd.sh, every 5 minutes)
#   coder.sh down             stop and remove the container (the model files stay)
#   coder.sh purge            also delete the model files
#   coder.sh key add NAME     make an API key for NAME (printed once); key list; key rm NAME
#   coder.sh check            validate the settings without starting anything
# Environment:
#   CODER_MODEL    NAME=REPO/FILE: a GGUF on Hugging Face, served as NAME (default: qwen3.8-abliterated:27b, huihui-ai's
#                  abliterated Qwen3.8 27B, UD-DW-Q4_K_M, 16.6 GB). Checked against Hugging Face's sha256
#   CODER_MMPROJ   REPO/FILE of its vision projector, empty for text only (default: the same repo's mmproj, 0.9 GB)
#   CODER_GPU      which GPU, by a word of its name (default 4090)
#   CODER_CONTEXT  context per request in tokens (default 163840; the most two fit on 24 GB with CODER_CACHE q4_0)
#   CODER_CACHE    KV cache type: q4_0 (default; matched q8_0 on a 161k recall test) or q8_0 (half the context)
#   CODER_PARALLEL requests served at once, each with CODER_CONTEXT (default 2, 23.8 of the 24 GB; 3 does not fit)
#   CODER_PORT     the lab port, on 127.0.0.1 (default 11435)
#   CODER_IMAGE    the llama.cpp server image (default pinned: ghcr.io/ggml-org/llama.cpp:server-cuda-b12627)
#   CODER_DIR      model files and keys (default ~/coder)
#   CODER_NAME     the container (default coder-llama; another name runs a second copy, e.g. to test on another GPU)
# The server has no network (--network none): llama.cpp downloads any image URL it is sent, so with a network any key
# could make the lab fetch private addresses. It serves on a Unix socket in $C/run; NAME-port (socat) publishes that
# on 127.0.0.1:CODER_PORT, inbound only.
set -euo pipefail

CMD=${1:-status}
C=${CODER_DIR:-$HOME/coder}
HF=huihui-ai/Huihui-Qwen3.8-27B-abliterated-GGUF
MODEL=${CODER_MODEL:-qwen3.8-abliterated:27b=$HF/Huihui-Qwen3.8-27B-abliterated-UD-DW-Q4_K_M.gguf}
MMPROJ=${CODER_MMPROJ-$HF/mmproj-model-bf16.gguf}
GPU=${CODER_GPU:-4090}
CTX=${CODER_CONTEXT:-163840}
CACHE=${CODER_CACHE:-q4_0}
PAR=${CODER_PARALLEL:-2}
PORT=${CODER_PORT:-11435}
IMAGE=${CODER_IMAGE:-ghcr.io/ggml-org/llama.cpp:server-cuda-b12627}
NAME=${CODER_NAME:-coder-llama}
FWD=$NAME-port
SOCAT=alpine/socat@sha256:9377a8c05fe81402d2f68885eb417d485c02c1456b9ca6b8b60ce09064252908
KEYS=$C/api-keys
G=$C/gguf
SERVED=${MODEL%%=*}
SRC=${MODEL#*=}
case $PORT in 8000 | 8088 | 8790 | 8890 | 11434) echo "port $PORT is used by another lab service" >&2; exit 2 ;; esac

api() { curl -fsS -m "${2:-10}" "http://127.0.0.1:$PORT$1"; }
gpu_uuid() {
  nvidia-smi --query-gpu=uuid,name --format=csv,noheader | awk -F', ' -v g="$GPU" 'index($2, g) {print $1; exit}'
}
# the settings that decide whether a running container can be kept
config() { printf '%s|%s|%s|%s|%s|%s|%s|%s' "$IMAGE" "$(gpu_uuid)" "$SRC" "$MMPROJ" "$CTX" "$PAR" "$CACHE" "v3"; }

check_settings() {
  case $SRC in */*/*.gguf) ;; *) echo "CODER_MODEL must be NAME=REPO/FILE.gguf" >&2; exit 1 ;; esac
  case $MMPROJ in '' | */*/*.gguf) ;; *) echo "CODER_MMPROJ must be REPO/FILE.gguf or empty" >&2; exit 1 ;; esac
  case "$MODEL$MMPROJ" in *[!A-Za-z0-9._:/=-]*) echo "bad characters in CODER_MODEL or CODER_MMPROJ" >&2; exit 1 ;; esac
  case "$CACHE" in q4_0 | q8_0 | f16) ;; *) echo "CODER_CACHE must be q4_0, q8_0 or f16" >&2; exit 1 ;; esac
  [ "$CTX" -ge 8192 ] || { echo "CODER_CONTEXT $CTX is too small for a coding agent" >&2; exit 1; }
  case $PAR in [1-8]) ;; *) echo "CODER_PARALLEL $PAR: 1 to 8" >&2; exit 1 ;; esac
  echo "model: $SERVED ($SRC${MMPROJ:+, vision}), GPU: $GPU, $PAR at once x $CTX tokens, port 127.0.0.1:$PORT, image: $IMAGE"
}

# a REPO/FILE into $G/FILE: copied from Ollama's old store when it holds the same sha256, else downloaded; checked
fetch() {
  local repo=${1%/*} file=${1##*/} sha
  [ -s "$G/$file" ] && return 0
  sha=$(curl -fsS -m 30 "https://huggingface.co/api/models/$repo/tree/main" |
    python3 -c "import json,sys; print(next(f['lfs']['oid'] for f in json.load(sys.stdin) if f['path'] == '$file'))") ||
    { echo "cannot read $file's sha256 from Hugging Face" >&2; return 1; }
  mkdir -p "$G"
  if [ -r "$C/models/models/blobs/sha256-$sha" ]; then
    echo "copying $file from Ollama's store"; cp "$C/models/models/blobs/sha256-$sha" "$G/$file.part"
  else
    free=$(df -BG --output=avail "$C" | tail -1 | tr -dc 0-9)
    [ "$free" -ge 25 ] || { echo "only ${free} GB free; the model needs 25 GB" >&2; return 1; }
    echo "downloading $file"; curl -fsSL -m 7200 -o "$G/$file.part" "https://huggingface.co/$repo/resolve/main/$file"
  fi
  echo "$sha  $G/$file.part" | sha256sum -c --quiet - || { rm -f "${G:?}/${file:?}.part"; echo "$file: sha256 mismatch" >&2; return 1; }
  mv "$G/$file.part" "$G/$file"
}

# others holding memory on our GPU (not llama.cpp, not Ollama): pid:MB:program, no folders (an alert may leave the lab)
others_on_gpu() {
  nvidia-smi --query-compute-apps=gpu_uuid,pid,used_memory --format=csv,noheader,nounits 2>/dev/null |
    awk -F', ' -v u="$(gpu_uuid)" '$1 == u {print $2, $3}' | while read -r pid mb; do
      c=$(cat "/proc/$pid/comm" 2>/dev/null)
      case $c in llama-server | ollama) ;; *) echo "$pid:${mb}MB:$c" ;; esac
    done | tr '\n' ' '
}

server_on_gpu() {
  nvidia-smi --query-compute-apps=gpu_uuid,pid --format=csv,noheader 2>/dev/null |
    awk -F', ' -v u="$(gpu_uuid)" '$1 == u {print $2}' | while read -r pid; do
      [ "$(cat "/proc/$pid/comm" 2>/dev/null)" = llama-server ] && echo yes
    done | grep -q yes
}

case $CMD in
check)
  check_settings
  echo "check passed" ;;

status)
  if ! docker inspect "$NAME" >/dev/null 2>&1; then echo "not running (no $NAME container)"; exit 0; fi
  docker ps -a --filter "name=^$NAME$" --filter "name=^$FWD$" --format '{{.Names}}\t{{.Status}}\t{{.Ports}}'
  printf 'health: %s\n' "$(api /health 2>/dev/null || echo FAILED)"
  printf 'busy slots: %s\n' "$(api /slots 2>/dev/null | python3 -c 'import json,sys; s=json.load(sys.stdin); print(sum(1 for x in s if x.get("is_processing")), "of", len(s))' 2>/dev/null || echo '?')"
  printf 'api /v1/models: %s\n' "$(api /v1/models >/dev/null 2>&1 && echo ok || echo FAILED)"
  printf 'server on the %s: %s\n' "$GPU" "$(server_on_gpu && echo yes || echo 'NO (running on the CPU)')"
  printf 'others on the %s: %s\n' "$GPU" "$(others_on_gpu)"
  [ -f "$KEYS" ] && echo "keys: $(awk '{print $1}' "$KEYS" | tr '\n' ' ')"
  exit 0 ;;

guard)
  # A container can lose its GPU (NVML "Unknown Error" after a host systemd reload): on 2026-12-21 Ollama served
  # from the CPU for days on 23 cores with nothing alerting. Restart a server that lost its GPU or stopped answering,
  # at most once in 30 minutes; a fault that survives is an alert, not a loop. Memory held by other programs is not
  # fixed by a restart (which would cut off whoever is mid-request): that is an alert naming them.
  docker inspect "$NAME" >/dev/null 2>&1 || { echo "guard: no $NAME container"; exit 0; }
  ALERT="$(dirname "$0")/../deploy/alert.sh"
  problem=""
  docker exec "$NAME" nvidia-smi -L >/dev/null 2>&1 || problem="the container cannot reach the GPU"
  [ -z "$problem" ] && ! api /health >/dev/null 2>&1 && problem="the server does not answer /health"
  # a server started while CUDA was down falls back to the CPU and stays there (2026-12-22: 524s through the tunnel)
  [ -z "$problem" ] && ! server_on_gpu && problem="the server holds no memory on the $GPU (it is running on the CPU)"
  [ -z "$problem" ] && { echo "guard: ok"; exit 0; }
  others=$(others_on_gpu)
  if [ -n "$others" ] && [ "$problem" != "the container cannot reach the GPU" ]; then
    bash "$ALERT" coder-crowded "coder: $problem; other programs hold memory on the $GPU (pid:memory:program): $others"
    exit 1
  fi
  last=$C/guard.restarted
  if [ -f "$last" ] && [ $(($(date +%s) - $(stat -c %Y "$last"))) -lt 1800 ]; then
    bash "$ALERT" coder-gpu "coder: $problem, and a restart in the last 30 minutes did not fix it"
    exit 1
  fi
  touch "$last"
  echo "guard: $problem; restarting $NAME"
  docker restart "$NAME" "$FWD" >/dev/null
  for _ in $(seq 90); do api /health >/dev/null 2>&1 && break; sleep 2; done
  if api /health >/dev/null 2>&1; then
    bash "$ALERT" coder-restarted "coder: $problem; restarted, answering again"
  else
    bash "$ALERT" coder-gpu "coder: $problem; restarted, still not answering"
    exit 1
  fi ;;

down)
  docker rm -f "$FWD" >/dev/null 2>&1 || true
  docker rm -f "$NAME" >/dev/null 2>&1 && echo "stopped" || echo "not running" ;;

purge)
  docker rm -f "$NAME" "$FWD" >/dev/null 2>&1 || true
  rm -rf "${C:?}/gguf"
  if [ -d "$C/models" ]; then  # Ollama's old store, written by its container as root
    docker run --rm --entrypoint sh --mount "type=bind,source=$C,target=/x" "$IMAGE" -c 'rm -rf /x/models'
  fi
  echo "purged the server and its model files (keys kept in $KEYS)" ;;

key)
  sub=${2:-list}
  who=${3:-}
  mkdir -p "$C"
  touch "$KEYS" && chmod 600 "$KEYS"
  case $sub in
  list) awk '{print $1}' "$KEYS" ;;
  add)
    case $who in '' | *[!A-Za-z0-9._-]*) echo "usage: coder.sh key add NAME (letters, digits, . _ -)" >&2; exit 2 ;; esac
    if awk -v w="$who" '$1 == w {f = 1} END {exit !f}' "$KEYS"; then echo "$who already has a key" >&2; exit 1; fi
    k="sk-lab-$(head -c 32 /dev/urandom | base64 | tr -dc A-Za-z0-9 | head -c 40)"
    echo "$who $k" >>"$KEYS"
    echo "key for $who (shown once; it works after: sudo sh ~/ragflow-lab/deploy/install.sh):"
    echo "$k" ;;
  rm)
    awk -v w="$who" '$1 != w' "$KEYS" >"$KEYS.new" && mv "$KEYS.new" "$KEYS" && chmod 600 "$KEYS"
    echo "removed $who (takes effect after: sudo sh ~/ragflow-lab/deploy/install.sh)" ;;
  *) echo "key add NAME | key list | key rm NAME" >&2; exit 2 ;;
  esac ;;

up)
  check_settings >/dev/null
  grep -q nvidia <<<"$(docker info --format '{{json .Runtimes}}')" || { echo "docker has no nvidia runtime" >&2; exit 1; }
  uuid=$(gpu_uuid)
  [ -n "$uuid" ] || { echo "no GPU named like '$GPU'" >&2; exit 1; }
  fetch "$SRC" || exit 1
  [ -z "$MMPROJ" ] || fetch "$MMPROJ" || exit 1
  # the move from Ollama: its container held the port. Its model store stays until purge (fetch copies from it)
  if [ "$NAME" = coder-llama ] && docker inspect coder-ollama >/dev/null 2>&1; then
    docker rm -f coder-ollama >/dev/null && echo "removed the old Ollama container"
  fi
  want=$(config)
  have=$(docker inspect -f '{{index .Config.Labels "coder.config"}}' "$NAME" 2>/dev/null || true)
  running=$(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null || echo false)
  if [ "$have" != "$want" ] || [ "$running" != true ]; then
    docker rm -f "$NAME" >/dev/null 2>&1 || true
    mkdir -p "$C/run"
    vision=""
    [ -z "$MMPROJ" ] || vision="--mmproj /m/${MMPROJ##*/}"
    # sh: a socket left by a stopped server would block the next one from listening
    docker run -d --name "$NAME" --restart unless-stopped --gpus "device=$uuid" --network none --no-healthcheck \
      --mount "type=bind,source=$G,target=/m,readonly" --mount "type=bind,source=$C/run,target=/s" \
      --label "coder.config=$want" --entrypoint sh "$IMAGE" -c "rm -f /s/$NAME.sock; exec /app/llama-server \
      -m /m/${SRC##*/} $vision --alias $SERVED --jinja -ngl 99 -fa on -ctk $CACHE -ctv $CACHE \
      -np $PAR -c $((CTX * PAR)) -t 4 --host /s/$NAME.sock" >/dev/null
    echo "started $NAME on the $GPU, no network, loading the model"
  fi
  fwd="$SOCAT|$PORT|$C/run"
  if [ "$(docker inspect -f '{{index .Config.Labels "coder.config"}}' "$FWD" 2>/dev/null || true)" != "$fwd" ] ||
    [ "$(docker inspect -f '{{.State.Running}}' "$FWD" 2>/dev/null || echo false)" != true ]; then
    docker rm -f "$FWD" >/dev/null 2>&1 || true
    if [ -n "$(ss -ltnH "sport = :$PORT")" ]; then echo "port $PORT is taken: set CODER_PORT" >&2; exit 1; fi
    docker run -d --name "$FWD" --restart unless-stopped -p "127.0.0.1:$PORT:8080" \
      --mount "type=bind,source=$C/run,target=/s" --label "coder.config=$fwd" "$SOCAT" \
      TCP-LISTEN:8080,fork,reuseaddr UNIX-CONNECT:/s/$NAME.sock >/dev/null
    echo "published it on 127.0.0.1:$PORT ($FWD)"
  fi
  [ "${2:-}" = --wait ] || { echo "loading in the background: coder.sh status"; exit 0; }
  for _ in $(seq 150); do api /health >/dev/null 2>&1 && break; sleep 2; done
  if ! api /health >/dev/null 2>&1; then
    echo "the server did not come up in 5 minutes" >&2; docker logs --tail 15 "$NAME" >&2
    others=$(others_on_gpu)
    [ -z "$others" ] || echo "other programs hold memory on the $GPU (pid:memory:program): $others" >&2
    exit 1
  fi
  echo "healthy: $SERVED on the $GPU, $PAR at once x $CTX tokens" ;;

*)
  echo "unknown command $CMD (up, status, guard, down, purge, key, check)" >&2; exit 2 ;;
esac
