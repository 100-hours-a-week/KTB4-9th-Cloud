#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DASHBOARD_DIR="$ROOT_DIR/helm/addons-values/monitoring/dashboards"
VALUES_FILE="$ROOT_DIR/helm/addons-values/monitoring/kube-prometheus-stack.yaml"
SYNC_SCRIPT="$ROOT_DIR/scripts/sync-grafana-dashboards.sh"
FAILURES=0

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  FAILURES=$((FAILURES + 1))
}

expected_files=$'wade-ai-async-workloads.json\nwade-application-overview.json\nwade-cluster-platform.json\nwade-service-detail.json'
actual_files="$(find "$DASHBOARD_DIR" -maxdepth 1 -type f -name '*.json' -exec basename {} \; | sort)"
if [[ "$actual_files" != "$expected_files" ]]; then
  fail "dashboard files must be exactly the approved four-file set (actual: ${actual_files//$'\n'/, })"
fi

for file in "$DASHBOARD_DIR"/*.json; do
  jq empty "$file" || fail "invalid JSON: $(basename "$file")"
done

expected_metadata='[
  {"file":"wade-ai-async-workloads.json","title":"Wade / AI & Async Workloads","uid":"wade-ai-async-workloads"},
  {"file":"wade-application-overview.json","title":"Wade / Application Overview","uid":"wade-application-overview"},
  {"file":"wade-cluster-platform.json","title":"Wade / Cluster & Platform","uid":"wade-cluster-platform"},
  {"file":"wade-service-detail.json","title":"Wade / Service Detail","uid":"wade-service-detail"}
]'
actual_metadata="$(for file in "$DASHBOARD_DIR"/*.json; do jq -c --arg file "$(basename "$file")" '{file:$file,title:.title,uid:.uid}' "$file"; done | jq -s 'sort_by(.file)')"
if ! jq -e --argjson expected "$expected_metadata" '$expected == .' <<<"$actual_metadata" >/dev/null; then
  fail "dashboard titles and UIDs do not match the four-dashboard contract"
fi

all_json="$(jq -s '.' "$DASHBOARD_DIR"/*.json)"
for uid in prometheus-v2 loki-v2 tempo-wade; do
  if ! jq -e --arg uid "$uid" '[.. | objects | .uid? // empty] | index($uid) != null' <<<"$all_json" >/dev/null; then
    fail "datasource UID missing from dashboards: $uid"
  fi
done

for panel in \
  'Total Nodes' 'Pod Status Honeycomb' 'Service Communication Flow' \
  'Node CPU Utilization' 'Top Pod Memory' 'Monitoring Targets Up' \
  'Warning Events (1h)' 'Events by Reason' 'Events by Namespace' 'Recent Kubernetes Events' \
  'Total Request Rate' 'Service Error Rate' 'Gateway 5xx Ratio' 'Application Logs' \
  'Selected Service Pods' 'Recent Service Traces' 'Service Logs' \
  'LLM Request Rate' 'Grading Queue Ready' 'Worker Restarts' 'AI and Worker Logs'; do
  if ! jq -e --arg panel "$panel" '[.. | objects | .title? // empty] | index($panel) != null' <<<"$all_json" >/dev/null; then
    fail "required panel missing: $panel"
  fi
done

queries="$(jq -r '.. | objects | .expr? // .query? // empty' "$DASHBOARD_DIR"/*.json)"
for query_fragment in \
  'traces_spanmetrics_calls_total' \
  'container_cpu_usage_seconds_total' \
  'envoy_http_downstream_rq_5xx' \
  'rabbitmq_queue_messages_ready' \
  'cosmos_llm_requests_total' \
  'kube_pod_info{namespace=~"$topology_namespace",node=~"$topology_node"}' \
  'traces_service_graph_request_total' \
  '"source"' \
  '"target"' \
  '"id"' \
  'integrations/kubernetes/eventhandler' \
  '| json' \
  '{namespace="prod", app=~"$app"}' \
  'resource.service.name =~ "$app"'; do
  if ! grep -Fq -- "$query_fragment" <<<"$queries"; then
    fail "required query fragment missing: $query_fragment"
  fi
done

if ! jq -e '
  .[] | select(.uid == "wade-cluster-platform") |
  ([.templating.list[].name] | index("topology_namespace") != null) and
  ([.templating.list[].name] | index("topology_node") != null) and
  ([.panels[] | select(.title == "Node to Pod Placement")] | length == 0) and
  (
    (.panels[] | select(.title == "Pod Status Honeycomb")) as $pods |
    (.panels[] | select(.title == "Service Communication Flow" and .type == "nodeGraph")) as $flow |
    $pods.gridPos.y == $flow.gridPos.y and
    $pods.gridPos.h == $flow.gridPos.h and
    ($pods.gridPos.x + $pods.gridPos.w) == $flow.gridPos.x and
    any($flow.targets[]; .refId == "edges" and (
      .expr | contains("traces_service_graph_request_total") and
      contains("traces_service_graph_request_failed_total") and
      contains("최근 5분 오류 관측") and
      contains("strokeDasharray") and
      contains("cosmos-ai-llm") and
      contains("cosmos-judge-api") and
      contains("cosmos-judge-worker") and
      contains("judge-redis-queue")
    ))
  )
' <<<"$all_json" >/dev/null; then
  fail "cluster dashboard must show filtered Pods beside the traced and configured service flow"
fi

if ! jq -e '
  .[] | select(.uid == "wade-service-detail") |
  [.templating.list[] | select(
    .name == "app" and
    .datasource.uid == "loki-v2" and
    (.definition | contains("label_values")) and
    .query.label == "app" and
    .query.stream == "{namespace=\"prod\"}" and
    .query.type == 1
  )] |
  length == 1
' <<<"$all_json" >/dev/null; then
  fail "service detail must provide a Grafana-compatible Loki app variable"
fi

if ! jq -e '
  .[] | select(.uid == "wade-application-overview") |
  [.. | objects | select(.title? == "Running Services") | .targets[].expr] |
  any(contains("count(kube_deployment_status_replicas_available{namespace=\"prod\"} > 0)"))
' <<<"$all_json" >/dev/null; then
  fail "running service count must count deployments with available replicas"
fi

if ! ruby -e 'require "yaml"; values=YAML.load_file(ARGV[0]); exit(values.dig("grafana", "defaultDashboardsEnabled") == false ? 0 : 1)' "$VALUES_FILE"; then
  fail "kube-prometheus default dashboards must be disabled"
fi

if [[ ! -x "$SYNC_SCRIPT" ]]; then
  fail "dashboard sync helper is missing or not executable"
else
  test_dir="$(mktemp -d "${TMPDIR:-/tmp}/dashboard-sync-test.XXXXXX")"
  trap 'rm -rf "$test_dir"' EXIT
  mkdir -p "$test_dir/bin" "$test_dir/dashboards"
  for expected_file in $expected_files; do
    printf '{}\n' >"$test_dir/dashboards/$expected_file"
  done
  cat >"$test_dir/bin/kubectl" <<'KUBECTL'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$KUBECTL_LOG"
if [[ "$*" == *'get configmap'* ]]; then
  printf '%s\n' \
    configmap/dash-wade-api-overview \
    configmap/dash-monitoring-self-health \
    configmap/dash-unrelated-team
elif [[ "$*" == *'create configmap'* ]]; then
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: generated\n'
fi
KUBECTL
  chmod +x "$test_dir/bin/kubectl"
  if ! KUBECTL_LOG="$test_dir/kubectl.log" DASHBOARD_DIR="$test_dir/dashboards" PATH="$test_dir/bin:$PATH" "$SYNC_SCRIPT"; then
    fail "dashboard sync helper failed against fake kubectl"
  else
    grep -Fq 'delete configmap dash-wade-api-overview' "$test_dir/kubectl.log" || fail "stale Wade dashboard was not deleted"
    grep -Fq 'delete configmap dash-monitoring-self-health' "$test_dir/kubectl.log" || fail "legacy monitoring dashboard was not deleted"
    if grep -Fq 'delete configmap dash-unrelated-team' "$test_dir/kubectl.log"; then
      fail "dashboard sync deleted an unrelated ConfigMap"
    fi
  fi
fi

if (( FAILURES > 0 )); then
  printf '\nDashboard contract failed: %d failure(s)\n' "$FAILURES" >&2
  exit 1
fi

printf 'Dashboard contract passed\n'
