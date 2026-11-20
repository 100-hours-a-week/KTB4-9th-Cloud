#!/usr/bin/env bash
# Wade Grafana dashboard ConfigMap을 desired JSON 파일과 일치시킨다.
set -euo pipefail

BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DASHBOARD_DIR="${DASHBOARD_DIR:-$BASE/helm/addons-values/monitoring/dashboards}"
NAMESPACE="${DASHBOARD_NAMESPACE:-monitoring}"

desired_names=""
for file in "$DASHBOARD_DIR"/*.json; do
  [[ -e "$file" ]] || { echo "오류: $DASHBOARD_DIR 에 dashboard JSON이 없습니다." >&2; exit 1; }
  name="dash-$(basename "$file" .json)"
  desired_names="${desired_names}${name}"$'\n'
done

is_desired() {
  local candidate="$1"
  grep -Fxq -- "$candidate" <<<"$desired_names"
}

existing="$(kubectl get configmap -n "$NAMESPACE" -l grafana_dashboard=1 -o name)"
while IFS= read -r resource; do
  [[ -n "$resource" ]] || continue
  name="${resource#configmap/}"
  case "$name" in
    dash-wade-*|dash-monitoring-self-health)
      if ! is_desired "$name"; then
        kubectl delete configmap "$name" -n "$NAMESPACE"
      fi
      ;;
  esac
done <<<"$existing"

for file in "$DASHBOARD_DIR"/*.json; do
  name="dash-$(basename "$file" .json)"
  kubectl create configmap "$name" -n "$NAMESPACE" --from-file="$file" --dry-run=client -o yaml |
    kubectl apply --server-side --field-manager=cosmos-observability -f -
  kubectl label configmap "$name" -n "$NAMESPACE" \
    grafana_dashboard=1 app.kubernetes.io/managed-by=cosmos-observability --overwrite
done
