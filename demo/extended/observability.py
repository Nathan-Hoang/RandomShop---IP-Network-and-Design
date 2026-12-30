import json
from generate import cm, svc, deployment, config_volume, write

prom_config = '''global:
  scrape_interval: 3s
scrape_configs:
  - job_name: randomshop-cilium-envoy
    static_configs:
      - targets: [cilium-envoy.kube-system.svc.cluster.local:9964]
  - job_name: randomshop-hubble
    static_configs:
      - targets: [hubble-metrics.kube-system.svc.cluster.local:9965]
'''
datasource = '''apiVersion: 1
datasources:
  - name: RandomShop Prometheus
    uid: randomshop-prom
    type: prometheus
    access: proxy
    url: http://extended-prometheus:9090
    isDefault: true
'''
provider = '''apiVersion: 1
providers:
  - name: RandomShop
    type: file
    options:
      path: /var/lib/grafana/dashboards
'''


def panel(i, name, expr, legend):
    return {'id': i, 'type': 'timeseries', 'title': name,
            'gridPos': {'x': 0, 'y': (i-1)*9, 'w': 24, 'h': 9},
            'datasource': {'type': 'prometheus', 'uid': 'randomshop-prom'},
            'targets': [{'refId': 'A', 'expr': expr, 'legendFormat': legend}]}


dashboard = {'uid': 'randomshop-lab', 'title': 'RandomShop security demo', 'schemaVersion': 39,
             'refresh': '5s', 'time': {'from': 'now-15m', 'to': 'now'}, 'panels': [
                 panel(1, 'Cilium drops by destination namespace (last minute)',
                       'sum by (destination_namespace) (increase(hubble_drop_total{source_namespace=~"randomshop-(demo|controls)"}[1m]))', '{{destination_namespace}}'),
                 panel(2, 'Envoy local rate-limit rejections (last minute)',
                       'sum(increase({__name__=~"envoy_.*http_local_rate_limit_rate_limited",job="randomshop-cilium-envoy"}[1m]))', 'rate limited'),
                 panel(3, 'Hubble flows from the demo namespaces (last minute)',
                       'sum by (source_namespace, verdict) (increase(hubble_flows_processed_total{source_namespace=~"randomshop-(demo|controls)"}[1m]))', '{{source_namespace}} {{verdict}}'),
             ]}


def mount(name, path):
    return {'name': name, 'mountPath': path, 'readOnly': True}


prom = {'name': 'prometheus', 'image': 'prom/prometheus:v3.5.1',
        'args': ['--config.file=/etc/randomshop/prometheus.yml', '--storage.tsdb.retention.time=3h'],
        'ports': [{'containerPort': 9090}], 'volumeMounts': [mount('extended-prom-config', '/etc/randomshop')],
        'resources': {'requests': {'cpu': '50m', 'memory': '128Mi'}}}
grafana_volumes = [('extended-grafana-datasource', '/etc/grafana/provisioning/datasources'),
                   ('extended-grafana-provider', '/etc/grafana/provisioning/dashboards'),
                   ('extended-grafana-dashboard', '/var/lib/grafana/dashboards')]
grafana = {'name': 'grafana', 'image': 'grafana/grafana:12.3.2', 'ports': [{'containerPort': 3000}],
           'readinessProbe': {'httpGet': {'path': '/api/health', 'port': 3000}},
           'env': [{'name': k, 'value': v} for k, v in {'GF_AUTH_ANONYMOUS_ENABLED': 'true',
                   'GF_AUTH_ANONYMOUS_ORG_ROLE': 'Viewer', 'GF_AUTH_BASIC_ENABLED': 'false',
                   'GF_AUTH_DISABLE_LOGIN_FORM': 'true'}.items()],
           'volumeMounts': [mount(name, path) for name, path in grafana_volumes],
           'resources': {'requests': {'cpu': '50m', 'memory': '128Mi'}}}

write([cm('extended-prom-config', 'prometheus.yml', prom_config),
       cm('extended-grafana-datasource', 'prometheus.yml', datasource),
       cm('extended-grafana-provider', 'dashboard.yml', provider),
       cm('extended-grafana-dashboard', 'randomshop.json', json.dumps(dashboard)),
       deployment('extended-prometheus', prom, volumes=[config_volume('extended-prom-config')]),
       deployment('extended-grafana', grafana, volumes=[config_volume(name) for name, _ in grafana_volumes]),
       svc('extended-prometheus', 'extended-prometheus', 9090),
       svc('extended-grafana', 'extended-grafana', 3000)])
