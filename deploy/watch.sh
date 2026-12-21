#!/usr/bin/env bash
# The lab's health checks, run by cd.sh every 5 minutes. They only alert (deploy/alert.sh), never change anything:
# other projects' containers run here too. Faults this catches fail silently otherwise, as the coder did on
# 2026-12-21 (lost its GPU, served from the CPU on 23 cores for days). Thresholds: WATCH_LOAD (load per core, 1.5)
# and WATCH_DISK (percent full, 90), settable in ~/ragflow/lab/alert.env.
set -uo pipefail
L=$HOME/ragflow/lab
ALERT="$(dirname "$0")/alert.sh"
WATCH_LOAD=1.5
WATCH_DISK=90
# shellcheck disable=SC1091  # on the lab only
[ -f "$L/alert.env" ] && . "$L/alert.env"
bad=0
alert() { bad=1; bash "$ALERT" "$@"; }

# the host's driver: everything below depends on it
if command -v nvidia-smi >/dev/null && ! nvidia-smi -L >/dev/null 2>&1; then
  alert host-gpu "nvidia-smi fails on the host: the GPU driver is down or mismatched"
fi

# every running container that asked for a GPU must still reach one
for c in $(docker ps --format '{{.Names}}' 2>/dev/null); do
  req=$(docker inspect -f '{{json .HostConfig.DeviceRequests}}' "$c" 2>/dev/null)
  case $req in null | "[]" | "") continue ;; esac
  if ! docker exec "$c" nvidia-smi -L >/dev/null 2>&1; then
    alert "gpu-$c" "container $c asked for a GPU but cannot reach it (nvidia-smi fails inside); it may be running on the CPU"
  fi
  # an Ollama model that is not fully on the GPU
  ps_out=$(docker exec "$c" ollama ps 2>/dev/null) || continue
  echo "$ps_out" | awk 'NR > 1' | while read -r line; do
    proc=$(echo "$line" | grep -oE '[0-9]+%(/[0-9]+%)? [A-Z/]+')
    [ -n "$proc" ] && [ "$proc" != "100% GPU" ] && bash "$ALERT" "ollama-$c" "$c: ${line%% *} runs on $proc"
  done
done

# sustained overload: the 15-minute load against the cores, with the heaviest processes named
cores=$(nproc)
load15=$(awk '{print $3}' /proc/loadavg)
if awk -v l="$load15" -v c="$cores" -v t="$WATCH_LOAD" 'BEGIN {exit !(l > c * t)}'; then
  # top's second sample is the last second's use; ps's pcpu is a lifetime average, wrong for "now"
  top=$(top -b -n 2 -d 1 -w 200 | awk '/^top -/ {n++} n == 2 && $1 ~ /^[0-9]+$/ {print $9, $12}' | sort -rn | head -3 |
    awk '{printf "%s %s%%; ", $2, $1}')
  alert load "15-minute load $load15 on $cores cores (over ${WATCH_LOAD}x); heaviest: $top"
fi

# disks
df -P -x tmpfs -x devtmpfs -x overlay -x squashfs 2>/dev/null | awk -v t="$WATCH_DISK" 'NR > 1 && $5 + 0 > t {print $6, $5}' |
  while read -r mount used; do bash "$ALERT" "disk-${mount//\//_}" "$mount is $used full"; done

[ "$bad" = 0 ] && echo "watch: ok"
exit 0
