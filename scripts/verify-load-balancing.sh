#!/usr/bin/env bash
# verify-load-balancing.sh
# Sends requests to the Application Load Balancer and reports which instance
# and Availability Zone answered each one. Run it from your own computer.
#
# Usage:
#   ALB_DNS=<load-balancer-dns-name> ./verify-load-balancing.sh [requests]
#
# Arguments:
#   requests   number of requests to send (default: 20)
#
# Environment variables:
#   ALB_DNS    DNS name of the load balancer (required)
#
# Requires: curl.
#
# With one instance running, every request is answered by the same instance.
# After the Auto Scaling Group scales out, you should see two instances in
# two Availability Zones.

set -euo pipefail

usage() {
  sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'
}

case "${1:-}" in
  -h|--help|help) usage; exit 0 ;;
esac

command -v curl >/dev/null 2>&1 || { echo "Missing required tool: curl" >&2; exit 1; }

if [[ -z "${ALB_DNS:-}" ]]; then
  echo "ALB_DNS is not set." >&2
  echo >&2
  usage >&2
  exit 1
fi

REQUESTS="${1:-20}"
results="$(mktemp)"
trap 'rm -f "$results"' EXIT

echo "Target: http://${ALB_DNS}"
code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://${ALB_DNS}/health.html" || true)"
echo "GET /health.html -> HTTP ${code:-000}"
echo

for _ in $(seq 1 "$REQUESTS"); do
  page="$(curl -s --max-time 10 "http://${ALB_DNS}/" || true)"
  id="$(grep -oE 'Instance ID: i-[0-9a-f]+' <<<"$page" | awk '{print $3}' || true)"
  az="$(grep -oE 'Availability Zone: [a-z0-9-]+' <<<"$page" | awk '{print $3}' || true)"
  echo "${id:-no-response} ${az:-unknown}" >> "$results"
done

echo "Responses by instance and Availability Zone (${REQUESTS} requests):"
sort "$results" | uniq -c | sort -rn | awk '{printf "  %-4s requests   %-22s %s\n", $1, $2, $3}'

distinct="$(cut -d' ' -f1 "$results" | sort -u | grep -vc '^no-response$' || true)"
echo
echo "Distinct instances that answered: ${distinct:-0}"