#!/usr/bin/env bash
# generate-cpu-load.sh
# Drives CPU utilisation up on an EC2 instance so the Auto Scaling Group's
# target tracking policy scales out. Run it ON the instance, for example
# through Session Manager.
#
# Usage:
#   ./generate-cpu-load.sh start     start the load in the background
#   ./generate-cpu-load.sh status    show whether stress-ng is running
#   ./generate-cpu-load.sh stop      stop the load early
#
# Environment variables:
#   WORKERS    number of CPU workers                (default: 2, one per vCPU on a t3.micro)
#   CPU_LOAD   target load per worker, in percent   (default: 95)
#   DURATION   how long to run, for example 10m     (default: 10m)
#
# Amazon Linux 2023 is assumed (stress-ng is installed with dnf).

set -euo pipefail

WORKERS="${WORKERS:-2}"
CPU_LOAD="${CPU_LOAD:-95}"
DURATION="${DURATION:-10m}"
LOG="/tmp/stress-ng.log"

usage() {
  sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'
}

status() {
  pgrep -af stress-ng || echo "stress-ng is not running"
}

start() {
  if ! command -v stress-ng >/dev/null 2>&1; then
    sudo dnf install -y stress-ng
  fi
  nohup stress-ng --cpu "$WORKERS" --cpu-load "$CPU_LOAD" --timeout "$DURATION" \
    > "$LOG" 2>&1 &
  sleep 1
  status
  echo "Load runs for ${DURATION}. Watch average CPU in CloudWatch and the Activity tab of the Auto Scaling Group."
}

stop() {
  if pkill stress-ng; then
    echo "stress-ng stopped"
  else
    echo "stress-ng was not running"
  fi
}

case "${1:-}" in
  start)  start ;;
  status) status ;;
  stop)   stop ;;
  -h|--help|help) usage ;;
  *)      usage; exit 1 ;;
esac