#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/common.sh"

VUS="${VUS:-2}"
DURATION="${DURATION:-2m}"
BASE_URL="https://wade.cosmoscode.site"

if ! [[ "$VUS" =~ ^[0-9]+$ ]] || [ "$VUS" -lt 1 ] || [ "$VUS" -gt 20 ]; then
  echo "VUS must be an integer from 1 to 20" >&2
  exit 2
fi

if ! [[ "$DURATION" =~ ^([1-9][0-9]*)(s|m)$ ]]; then
  echo "DURATION must use seconds or minutes, for example 30s or 2m" >&2
  exit 2
fi

duration_value="${BASH_REMATCH[1]}"
duration_unit="${BASH_REMATCH[2]}"
if [ "$duration_unit" = "m" ]; then
  duration_seconds=$((duration_value * 60))
else
  duration_seconds="$duration_value"
fi
if [ "$duration_seconds" -gt 900 ]; then
  echo "DURATION must not exceed 15 minutes" >&2
  exit 2
fi

instance_id="$(loadtest_instance_id)"
wait_for_ssm_online "$instance_id" 12
test_id="gateway-smoke-$(date -u +%Y%m%dT%H%M%SZ)"
remote_result="/tmp/${test_id}.json"
remote_script="/tmp/${test_id}.js"
smoke_script_base64="$(base64 <"$LOADTEST_BASE/loadtest/smoke.js" | tr -d '\n')"
remote_command="set +e; printf '%s' '$smoke_script_base64' | base64 -d >$remote_script; chown ec2-user:ec2-user $remote_script; sudo -u ec2-user env VUS=$VUS DURATION=$DURATION BASE_URL=$BASE_URL TEST_ID=$test_id k6 run --quiet --summary-export=$remote_result $remote_script; K6_RC=\$?; printf '\nK6_EXIT_CODE=%s\n' \"\$K6_RC\"; printf 'K6_SUMMARY_BASE64='; base64 -w0 $remote_result; printf '\n'; exit \"\$K6_RC\""

echo "Starting $test_id: VUS=$VUS DURATION=$DURATION TARGET=$BASE_URL/api/daily-problems"
command_id="$(send_ssm_command "$instance_id" "$remote_command")"
poll_attempts=$(((duration_seconds + 180) / 5))
status="$(wait_for_ssm_command "$command_id" "$instance_id" "$poll_attempts")"
stdout="$(ssm_command_output "$command_id" "$instance_id" StandardOutputContent)"
stderr="$(ssm_command_output "$command_id" "$instance_id" StandardErrorContent || true)"
printf '%s\n' "$stdout"
[ -z "$stderr" ] || printf '%s\n' "$stderr" >&2

mkdir -p "$LOADTEST_RESULTS_DIR"
summary_base64="$(printf '%s\n' "$stdout" | sed -n 's/^K6_SUMMARY_BASE64=//p' | tail -n 1)"
if [ -z "$summary_base64" ]; then
  echo "k6 JSON summary was not returned" >&2
  exit 1
fi
printf '%s' "$summary_base64" | base64 -d >"$LOADTEST_RESULTS_DIR/$test_id.json"

k6_exit_code="$(printf '%s\n' "$stdout" | sed -n 's/^K6_EXIT_CODE=//p' | tail -n 1)"
echo "Saved: $LOADTEST_RESULTS_DIR/$test_id.json"
echo "Grafana: https://grafana-wade.cosmoscode.site/d/wade-application-overview/wade-application-overview"

if [ "$status" != "Success" ] || [ "$k6_exit_code" != "0" ]; then
  echo "k6 test failed: SSM=$status k6=${k6_exit_code:-unknown}" >&2
  exit 1
fi
