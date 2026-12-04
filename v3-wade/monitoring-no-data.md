# Dashboard No Data 점검 (2026-12-04)

## 확인 범위와 수정

현재 CLI 계정의 ap-northeast-2 EKS 목록은 비어 있다. 따라서 아래 결과는 저장소와 Helm 렌더링 검증이며, 실행 중인 대시보드의 모든 패널이 복구됐다는 의미는 아니다. 클러스터를 생성하거나 커밋하지 않았다.

- Collector 0.163.2 내부 Prometheus exporter는 `without_type_suffix` 기본값이 true다. 대시보드 및 알림은 `otelcol_receiver_accepted_spans_total`, `otelcol_receiver_refused_spans_total`, `otelcol_exporter_send_failed_spans_total`을 조회한다. `without_type_suffix: false`, `without_units: true`를 명시해 기존 쿼리 계약에 맞췄다.
- RabbitMQ에는 15692 포트와 `/metrics/per-object` ServiceMonitor가 있으나 저장소에서 플러그인을 활성화하지 않았다. 이미지 기본 설정에 의존하지 않도록 시작 전에 `rabbitmq_prometheus`를 offline 활성화한다. 이미지에서 이미 활성화됐다면 이 변경은 보완 조치이며 기존 No Data의 원인으로 단정할 수 없다.
- Loki ServiceMonitor 설정 경로, Tempo span kind 필터, Collector 네트워크 정책의 8888 허용은 확인한 설정과 일치해 변경하지 않았다.

근거: [Collector 내부 메트릭 이름](https://opentelemetry.io/docs/collector/internal-telemetry/), [RabbitMQ Prometheus 설정](https://www.rabbitmq.com/docs/prometheus).

## 재기동 후 검증

1. monitoring 네임스페이스의 Collector Helm release에 수정한 values를 적용하고 RabbitMQ GitOps 변경을 반영한다. 로컬 변경만으로 실행 환경이 바뀌지는 않는다.
2. Prometheus Targets에서 Collector 8888, RabbitMQ 15692, Loki, Tempo, kube-state-metrics, node-exporter, kubelet/cAdvisor, Envoy를 확인한다. `up=0`은 연결/권한/endpoint 오류, 타깃 자체 부재는 ServiceMonitor/PodMonitor 선택 문제다.
3. Prometheus에서 `otelcol_receiver_accepted_spans_total`, `rabbitmq_queue_messages_ready`, `traces_spanmetrics_calls_total`을 먼저 조회한다. 이후 해당 패널의 실제 라벨 필터를 단계적으로 추가한다. 큐 메트릭은 큐가 선언된 뒤 확인한다.
4. 실제 HTTP 요청을 발생시키고 최소 두 번 이상 scrape가 이뤄진 뒤 최근 15분 범위에서 RPS/지연/에러 패널을 확인한다. TraceQL에서도 같은 서비스의 trace를 확인한다.
5. 서비스별 JVM/Hikari 패널은 Spring/JDBC 서비스에서 검증한다. AI 서비스에는 해당 메트릭이 없을 수 있다. LLM TTFT는 스트리밍 요청, 토큰/비용은 실제 LLM 호출이 있어야 검증할 수 있다.
6. 이벤트 패널은 선택 시간 내 Kubernetes 이벤트가 없으면 비어 있을 수 있다. 서비스 그래프는 연결 가능한 client/server span이 있어야 생성된다. 수집 오류와 이 경우를 구분하고, 누락을 일괄 `or vector(0)`으로 숨기지 않는다.

로컬 회귀 검사: `ruby v3-wade/tests/verify-metric-export-contract.rb`, `bash v3-wade/tests/verify-consolidated-dashboards.sh`. 이는 설정 계약 검사이며 실제 메트릭 수신 검증을 대체하지 않는다.
