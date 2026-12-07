#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/common.sh"

loadtest_tf init -input=false
previous_public_ip="$(loadtest_public_ip 2>/dev/null || true)"
if [ -n "$previous_public_ip" ]; then
  update_edge_waf_runner_ip remove "$previous_public_ip"
fi
loadtest_tf apply -input=false -auto-approve

instance_id="$(loadtest_instance_id)"
echo "Waiting for SSM: $instance_id"
wait_for_ssm_online "$instance_id"

ready_command="timeout 600 bash -c 'until [ -f /opt/cosmos-loadtest/ready ]; do sleep 5; done'; k6 version"
command_id="$(send_ssm_command "$instance_id" "$ready_command")"
status="$(wait_for_ssm_command "$command_id" "$instance_id" 150)"
output="$(ssm_command_output "$command_id" "$instance_id" StandardOutputContent)"
printf '%s\n' "$output"

if [ "$status" != "Success" ]; then
  ssm_command_output "$command_id" "$instance_id" StandardErrorContent >&2 || true
  echo "k6 runner bootstrap failed: $status" >&2
  exit 1
fi

public_ip="$(loadtest_public_ip)"
update_edge_waf_runner_ip add "$public_ip"
echo "WAF allowed runner: $public_ip/32"

edge_ready_command="timeout 300 bash -c 'until [ \"\$(curl -sS -o /dev/null -w \"%{http_code}\" https://wade.cosmoscode.site/api/daily-problems)\" = \"200\" ]; do sleep 5; done'"
command_id="$(send_ssm_command "$instance_id" "$edge_ready_command")"
status="$(wait_for_ssm_command "$command_id" "$instance_id" 75)"
if [ "$status" != "Success" ]; then
  ssm_command_output "$command_id" "$instance_id" StandardErrorContent >&2 || true
  echo "public Gateway route did not become ready: $status" >&2
  exit 1
fi

echo "k6 runner ready: $instance_id"
