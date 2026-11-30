#!/usr/bin/env bash
set -euo pipefail

LOADTEST_BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOADTEST_TF_DIR="$LOADTEST_BASE/environments/loadtest"
LOADTEST_REGION="${AWS_REGION:-ap-northeast-2}"
LOADTEST_RESULTS_DIR="${LOADTEST_RESULTS_DIR:-$LOADTEST_BASE/loadtest/results}"
SSM_POLL_INTERVAL="${SSM_POLL_INTERVAL:-5}"
EDGE_WAF_REGION="us-east-1"
EDGE_WAF_IP_SET_NAME="wade-cosmoscode-site-allowed"

loadtest_tf() {
  terraform -chdir="$LOADTEST_TF_DIR" "$@"
}

loadtest_instance_id() {
  loadtest_tf output -raw instance_id
}

loadtest_public_ip() {
  loadtest_tf output -raw public_ip
}

update_edge_waf_runner_ip() {
  local action="$1"
  local public_ip="$2"
  local cidr="${public_ip}/32"
  local ip_set_id
  local current_file
  local update_file

  ip_set_id="$(aws wafv2 list-ip-sets \
    --region "$EDGE_WAF_REGION" \
    --scope CLOUDFRONT \
    --query "IPSets[?Name=='$EDGE_WAF_IP_SET_NAME'].Id | [0]" \
    --output text)"
  if [ -z "$ip_set_id" ] || [ "$ip_set_id" = "None" ]; then
    echo "CloudFront WAF IP set not found: $EDGE_WAF_IP_SET_NAME" >&2
    return 1
  fi

  current_file="$(mktemp)"
  update_file="$(mktemp)"
  aws wafv2 get-ip-set \
    --region "$EDGE_WAF_REGION" \
    --scope CLOUDFRONT \
    --name "$EDGE_WAF_IP_SET_NAME" \
    --id "$ip_set_id" >"$current_file"

  jq --arg action "$action" --arg cidr "$cidr" '
    ({
      Name: .IPSet.Name,
      Scope: "CLOUDFRONT",
      Id: .IPSet.Id,
      Addresses: (
        if $action == "add"
        then (.IPSet.Addresses + [$cidr] | unique)
        else [.IPSet.Addresses[] | select(. != $cidr)]
        end
      ),
      LockToken: .LockToken
    } + if .IPSet.Description == ""
         then {}
         else {Description: .IPSet.Description}
         end)
  ' "$current_file" >"$update_file"

  aws wafv2 update-ip-set \
    --region "$EDGE_WAF_REGION" \
    --cli-input-json "file://$update_file" >/dev/null
  rm -f "$current_file" "$update_file"
}

wait_for_ssm_online() {
  local instance_id="$1"
  local attempts="${2:-120}"
  local status

  for ((i = 1; i <= attempts; i++)); do
    status="$(aws ssm describe-instance-information \
      --region "$LOADTEST_REGION" \
      --filters "Key=InstanceIds,Values=$instance_id" \
      --query 'InstanceInformationList[0].PingStatus' \
      --output text 2>/dev/null || true)"
    if [ "$status" = "Online" ]; then
      return 0
    fi
    sleep "$SSM_POLL_INTERVAL"
  done

  echo "SSM managed node did not become Online: $instance_id" >&2
  return 1
}

send_ssm_command() {
  local instance_id="$1"
  local command="$2"
  local parameters_file
  parameters_file="$(mktemp)"
  jq -n --arg command "$command" '{commands: [$command]}' >"$parameters_file"
  aws ssm send-command \
    --region "$LOADTEST_REGION" \
    --instance-ids "$instance_id" \
    --document-name AWS-RunShellScript \
    --comment "cosmos-v3-wade k6 load test" \
    --parameters "file://$parameters_file" \
    --query 'Command.CommandId' \
    --output text
  rm -f "$parameters_file"
}

wait_for_ssm_command() {
  local command_id="$1"
  local instance_id="$2"
  local attempts="${3:-240}"
  local status

  for ((i = 1; i <= attempts; i++)); do
    status="$(aws ssm get-command-invocation \
      --region "$LOADTEST_REGION" \
      --command-id "$command_id" \
      --instance-id "$instance_id" \
      --query Status \
      --output text 2>/dev/null || true)"
    case "$status" in
      Success | Failed | TimedOut | Cancelled | Cancelling)
        printf '%s\n' "$status"
        return 0
        ;;
    esac
    sleep "$SSM_POLL_INTERVAL"
  done

  echo "SSM command did not finish: $command_id" >&2
  return 1
}

ssm_command_output() {
  local command_id="$1"
  local instance_id="$2"
  local field="$3"
  aws ssm get-command-invocation \
    --region "$LOADTEST_REGION" \
    --command-id "$command_id" \
    --instance-id "$instance_id" \
    --query "$field" \
    --output text
}
