#!/usr/bin/env ruby
require 'yaml'
require 'json'

root = File.expand_path('..', __dir__)
monitoring = File.join(root, 'helm/addons-values/monitoring')
collector = YAML.load_file(File.join(monitoring, 'otel-collector.yaml'))
exporter = collector.dig('alternateConfig', 'service', 'telemetry', 'metrics', 'readers', 0, 'pull', 'exporter', 'prometheus')
queries = Dir[File.join(monitoring, 'dashboards/*.json')].map { |f| File.read(f) }.join
rules = File.read(File.join(monitoring, 'rules/observability-rules.yaml'))
abort 'FAIL: dashboard/rules expect _total, but Collector does not explicitly emit it' if
  (queries + rules).match?(/otelcol_\w+_total/) && exporter['without_type_suffix'] != false
abort 'FAIL: unit suffix behavior must be pinned' unless exporter['without_units'] == true

rabbit = YAML.load_file(File.join(root, 'gitops/environments/prod/rabbitmq.yaml'))
command = rabbit.fetch('command').last
abort 'FAIL: RabbitMQ metrics port configured without explicit plugin activation' unless
  command.include?('rabbitmq-plugins enable --offline rabbitmq_prometheus &&')
abort 'FAIL: queue dashboards need per-object metrics' unless rabbit.dig('metrics', 'path') == '/metrics/per-object'
puts 'PASS: Collector query naming and RabbitMQ exporter configuration contracts'
