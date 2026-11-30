#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOADTEST="$ROOT/loadtest"
TF_DIR="$ROOT/environments/loadtest"
failures=0

fail() {
  echo "FAIL: $*" >&2
  failures=$((failures + 1))
}

for file in \
  "$TF_DIR/versions.tf" "$TF_DIR/providers.tf" "$TF_DIR/main.tf" \
  "$TF_DIR/variables.tf" "$TF_DIR/outputs.tf" "$TF_DIR/user-data.sh.tftpl" \
  "$LOADTEST/smoke.js" "$LOADTEST/common.sh" "$LOADTEST/up.sh" \
  "$LOADTEST/run.sh" "$LOADTEST/down.sh" "$LOADTEST/README.md"; do
  [ -f "$file" ] || fail "missing artifact ${file#$ROOT/}"
done

if [ "$failures" -gt 0 ]; then
  echo "Load-test runner contract failed: $failures failure(s)" >&2
  exit 1
fi

for script in "$LOADTEST/common.sh" "$LOADTEST/up.sh" "$LOADTEST/run.sh" "$LOADTEST/down.sh"; do
  bash -n "$script" || fail "shell syntax: ${script#$ROOT/}"
done

terraform -chdir="$TF_DIR" fmt -check >/dev/null || fail "Terraform must be formatted"
k6 inspect "$LOADTEST/smoke.js" >/dev/null || fail "k6 scenario must parse"
rg -q '\$\{baseUrl\}/api/daily-problems' "$LOADTEST/smoke.js" || fail "k6 must target the public read-only API route that traverses Gateway"

if ! rg -q 'key\s*=\s*"v3-wade/loadtest/terraform.tfstate"' "$TF_DIR/versions.tf"; then
  fail "load-test runner must use an independent Terraform state key"
fi
if rg -q '(^|[[:space:]])ingress[[:space:]]*\{' "$TF_DIR/main.tf"; then
  fail "load-test security group must not allow inbound traffic"
fi
for contract in \
  'AmazonSSMManagedInstanceCore' \
  'http_tokens[[:space:]]*=[[:space:]]*"required"' \
  'encrypted[[:space:]]*=[[:space:]]*true' \
  'delete_on_termination[[:space:]]*=[[:space:]]*true' \
  'cpu_credits[[:space:]]*=[[:space:]]*"standard"'; do
  rg -q "$contract" "$TF_DIR/main.tf" || fail "missing infrastructure safety contract: $contract"
done
rg -q 'default[[:space:]]*=[[:space:]]*"t3.micro"' "$TF_DIR/variables.tf" || fail "default instance must be t3.micro"
rg -q 'https://dl.k6.io/rpm/repo.rpm' "$TF_DIR/user-data.sh.tftpl" || fail "cloud-init must install k6 from the official RPM repository"
rg -q '/opt/cosmos-loadtest/ready' "$TF_DIR/user-data.sh.tftpl" || fail "cloud-init must publish a ready marker"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT
FAKE_BIN="$TMP_ROOT/bin"
mkdir -p "$FAKE_BIN" "$TMP_ROOT/results"

cat >"$FAKE_BIN/terraform" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$FAKE_TERRAFORM_LOG"
case " $* " in
  *" output -raw public_ip "*) echo "52.78.62.95" ;;
  *" output -raw instance_id "*) echo "i-loadtest123" ;;
esac
EOF

cat >"$FAKE_BIN/aws" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$FAKE_AWS_LOG"
for argument in "$@"; do
  if [[ "$argument" == file://* ]]; then
    cat "${argument#file://}" >>"$FAKE_AWS_LOG"
  fi
done
case " $* " in
  *"wafv2 list-ip-sets"*) echo "ipset-123" ;;
  *"wafv2 get-ip-set"*)
    printf '%s\n' '{"IPSet":{"Name":"wade-cosmoscode-site-allowed","Id":"ipset-123","ARN":"arn:aws:wafv2:us-east-1:123:global/ipset/wade/ipset-123","Description":"","IPAddressVersion":"IPV4","Addresses":["211.244.225.224/32"]},"LockToken":"lock-123"}'
    ;;
  *"wafv2 update-ip-set"*)
    input_file=""
    for argument in "$@"; do
      if [[ "$argument" == file://* ]]; then
        input_file="${argument#file://}"
      fi
    done
    if [ -n "$input_file" ] && jq -e '.Description == ""' "$input_file" >/dev/null; then
      echo "empty WAF IP set descriptions must be omitted" >&2
      exit 252
    fi
    printf '%s\n' '{}'
    ;;
  *"describe-instance-information"*) echo "Online" ;;
  *"send-command"*) echo "cmd-123" ;;
  *"get-command-invocation"*"StandardOutputContent"*)
    printf 'k6 finished\nK6_EXIT_CODE=0\nK6_SUMMARY_BASE64=eyJtZXRyaWNzIjp7Imh0dHBfcmVxcyI6eyJjb3VudCI6MjQwfX19\n'
    ;;
  *"get-command-invocation"*"StandardErrorContent"*) : ;;
  *"get-command-invocation"*) echo "Success" ;;
esac
EOF
chmod +x "$FAKE_BIN/terraform" "$FAKE_BIN/aws"

export PATH="$FAKE_BIN:$PATH"
export FAKE_TERRAFORM_LOG="$TMP_ROOT/terraform.log"
export FAKE_AWS_LOG="$TMP_ROOT/aws.log"
export LOADTEST_RESULTS_DIR="$TMP_ROOT/results"
export SSM_POLL_INTERVAL=0

"$LOADTEST/up.sh" >/dev/null || fail "up.sh must provision and wait for a ready SSM runner"
rg -q 'init -input=false' "$FAKE_TERRAFORM_LOG" || fail "up.sh must initialize Terraform"
rg -q 'apply -input=false -auto-approve' "$FAKE_TERRAFORM_LOG" || fail "up.sh must apply Terraform"
rg -q 'wafv2 update-ip-set' "$FAKE_AWS_LOG" || fail "up.sh must temporarily allow the runner public IP through the edge WAF"
rg -q '52.78.62.95/32' "$FAKE_AWS_LOG" || fail "WAF update must use the runner public IP as a /32"

: >"$FAKE_AWS_LOG"
"$LOADTEST/run.sh" >/dev/null || fail "run.sh default smoke test must succeed"
result_count="$(find "$TMP_ROOT/results" -name '*.json' -type f | wc -l | tr -d ' ')"
[ "$result_count" = "1" ] || fail "run.sh must save exactly one JSON summary"
jq -e '.metrics.http_reqs.count == 240' "$TMP_ROOT"/results/*.json >/dev/null 2>&1 || fail "saved k6 summary must be valid JSON"
rg -q 'VUS=2 DURATION=2m BASE_URL=https://wade.cosmoscode.site' "$FAKE_AWS_LOG" || fail "run.sh must send the safe default load to the fixed public origin"
rg -q 'k6 run --quiet' "$FAKE_AWS_LOG" || fail "run.sh must suppress progress output so SSM returns the JSON summary for longer tests"

: >"$FAKE_AWS_LOG"
if VUS=21 "$LOADTEST/run.sh" >/dev/null 2>&1; then
  fail "run.sh must reject more than 20 VUs"
fi
[ ! -s "$FAKE_AWS_LOG" ] || fail "invalid VUs must be rejected before AWS is called"

if DURATION=16m "$LOADTEST/run.sh" >/dev/null 2>&1; then
  fail "run.sh must reject durations over 15 minutes"
fi

if "$LOADTEST/down.sh" >/dev/null 2>&1; then
  fail "down.sh must require --yes"
fi
"$LOADTEST/down.sh" --yes >/dev/null || fail "down.sh --yes must destroy the standalone runner"
rg -q 'destroy -input=false -auto-approve' "$FAKE_TERRAFORM_LOG" || fail "down.sh must destroy the load-test Terraform root"
waf_update_count="$(rg -c 'wafv2 update-ip-set' "$FAKE_AWS_LOG" || true)"
[ "$waf_update_count" = "1" ] || fail "down.sh must remove the runner IP from WAF before destroy"
if tail -n 1 "$FAKE_AWS_LOG" | rg -q '52.78.62.95/32'; then
  fail "the final WAF update must not retain the runner IP"
fi

rg -q 'loadtest/down.sh" --yes' "$ROOT/scripts/down.sh" || fail "cluster teardown must destroy the load runner before the VPC"

if [ "$failures" -gt 0 ]; then
  echo "Load-test runner contract failed: $failures failure(s)" >&2
  exit 1
fi

echo "Load-test runner contract passed"
