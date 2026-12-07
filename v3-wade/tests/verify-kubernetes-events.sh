#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VALUES_FILE="$ROOT_DIR/helm/addons-values/monitoring/alloy-events.yaml"
LOKI_VALUES_FILE="$ROOT_DIR/helm/addons-values/monitoring/loki.yaml"
UP_SCRIPT="$ROOT_DIR/scripts/up.sh"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

[[ -f "$VALUES_FILE" ]] || fail "alloy-events values file is missing"

rendered="$(helm template alloy-events grafana/alloy \
  --version 1.15.0 \
  --namespace monitoring \
  --values "$VALUES_FILE")"

RENDERED="$rendered" ruby -ryaml -e '
  docs = YAML.load_stream(ENV.fetch("RENDERED")).compact
  deployment = docs.find { |doc| doc["kind"] == "Deployment" }
  abort "alloy-events must render one Deployment" unless deployment
  abort "alloy-events Deployment must have exactly one replica" unless deployment.dig("spec", "replicas") == 1

  roles = docs.select { |doc| doc["kind"] == "ClusterRole" }
  can_watch_events = roles.any? do |role|
    Array(role["rules"]).any? do |rule|
      Array(rule["apiGroups"]).include?("") &&
        Array(rule["resources"]).include?("events") &&
        %w[get list watch].all? { |verb| Array(rule["verbs"]).include?(verb) }
    end
  end
  abort "alloy-events needs cluster-scoped get/list/watch for core events" unless can_watch_events
'

config="$(RENDERED="$rendered" ruby -ryaml -e '
  docs = YAML.load_stream(ENV.fetch("RENDERED")).compact
  config_map = docs.find { |doc| doc["kind"] == "ConfigMap" && doc.dig("data", "config.alloy") }
  abort "rendered Alloy ConfigMap is missing config.alloy" unless config_map
  print config_map.dig("data", "config.alloy")
')"

grep -Fq 'loki.source.kubernetes_events "cluster_events"' <<<"$config" || fail "Kubernetes Event source is missing"
grep -Fq 'job_name   = "integrations/kubernetes/eventhandler"' <<<"$config" || fail "stable Kubernetes Event job label is missing"
grep -Fq 'log_format = "json"' <<<"$config" || fail "Kubernetes Events must be encoded as JSON"
grep -Fq 'cluster = "cosmos-v3-wade"' <<<"$config" || fail "cluster correlation label is missing"

EVENT_CONFIG="$config" ruby -e '
  config = ENV.fetch("EVENT_CONFIG")
  drop_block = config[/stage\.drop\s*\{(?<body>.*?)\n\s*\}/m, :body]
  abort "no noisy Normal Event drop stage" unless drop_block
  source = drop_block[/source\s*=\s*"([^"]+)"/, 1]
  expression = drop_block[/expression\s*=\s*"([^"]+)"/, 1]
  abort "drop stage must combine event_type and reason" unless source == "event_type,reason"
  abort "drop stage expression is missing" unless expression
  pattern = Regexp.new(expression)
  abort "Warning Event would be dropped" if pattern.match?("Warning/FailedScheduling")
  abort "useful Normal Event would be dropped" if pattern.match?("Normal/Scheduled")
  %w[Pulling Pulled Created Started].each do |reason|
    abort "noisy Normal #{reason} Event is not dropped" unless pattern.match?("Normal/#{reason}")
  end
'

labels_block="$(sed -n '/stage.labels {/,/^[[:space:]]*}/p' <<<"$config")"
for label in type reason kind; do
  grep -Eq "^[[:space:]]*${label}[[:space:]]*=" <<<"$labels_block" || fail "low-cardinality label missing: $label"
done
if grep -Eq '^[[:space:]]*(name|msg|message)[[:space:]]*=' <<<"$labels_block"; then
  fail "object name or message must not become a Loki label"
fi

grep -Eq 'inst alloy-events grafana/alloy 1\.15\.0 monitoring .*alloy-events\.yaml' "$UP_SCRIPT" || fail "up.sh does not install the alloy-events release"

ruby -ryaml -e '
  values = YAML.load_file(ARGV.fetch(0))
  limits = values.dig("loki", "limits_config") || {}
  abort "default Loki retention must stay 14d" unless limits["retention_period"] == "336h"
  normal = Array(limits["retention_stream"]).find do |rule|
    rule["selector"] == %q({job="integrations/kubernetes/eventhandler",type="Normal"})
  end
  abort "Normal Kubernetes Event retention rule is missing" unless normal
  abort "Normal Kubernetes Events must be retained for 7d" unless normal["period"] == "168h"
' "$LOKI_VALUES_FILE"

printf 'Kubernetes Event observability contract passed\n'

