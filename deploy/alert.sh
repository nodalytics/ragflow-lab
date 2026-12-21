#!/usr/bin/env bash
# Alerts from the lab's checks: alert.sh KEY MESSAGE. Appends to ~/ragflow/lab/alerts.log and, when
# ~/ragflow/lab/alert.env sets ALERT_URL (an ntfy topic, or any URL that takes a plain-text POST), sends it there.
# The same KEY alerts at most once an hour, so a fault that lasts does not flood. alert.env stays on the lab: the
# URL is a secret to anyone who could post to it, and this repo is public.
set -uo pipefail
L=$HOME/ragflow/lab
mkdir -p "$L/alerts"
key=$1
shift
msg="$*"  # no hostname: it carries the login, and the message may leave the lab
stamp=$L/alerts/$key
if [ -f "$stamp" ] && [ $(($(date +%s) - $(stat -c %Y "$stamp"))) -lt 3600 ]; then exit 0; fi
touch "$stamp"
echo "$(date -u '+%F %T') ALERT $key: $msg" >>"$L/alerts.log"
echo "ALERT $key: $msg" >&2
ALERT_URL=""
# shellcheck disable=SC1091  # on the lab only
[ -f "$L/alert.env" ] && . "$L/alert.env"
if [ -n "$ALERT_URL" ]; then
  curl -fsS -m 10 -H "Title: lab alert: $key" -d "$msg" "$ALERT_URL" >/dev/null 2>&1 || echo "alert: sending failed" >&2
fi
exit 0
