#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/common.sh"

if [ "${1:-}" != "--yes" ]; then
  echo "Usage: down.sh --yes" >&2
  exit 2
fi

loadtest_tf init -input=false
public_ip="$(loadtest_public_ip 2>/dev/null || true)"
if [ -n "$public_ip" ]; then
  update_edge_waf_runner_ip remove "$public_ip"
  echo "WAF removed runner: $public_ip/32"
fi
loadtest_tf destroy -input=false -auto-approve
echo "k6 runner destroyed"
