from copy import deepcopy
from pathlib import Path
import json
import sys

ROOT = Path(__file__).resolve().parents[2]
NS = 'randomshop-demo'
ZONE = 'payment-demo.test'
HOST = 'approved.' + ZONE
K8S_NS = 'k8s:io.kubernetes.pod.namespace'


def resource(api, kind, name, *, spec=None, **fields):
    obj = {'apiVersion': api, 'kind': kind, 'metadata': {'name': name, 'namespace': NS}}
    if spec is not None:
        obj['spec'] = spec
    obj.update(fields)
    return obj


def cm(name, key, value):
    return resource('v1', 'ConfigMap', name, data={key: value})


def svc(name, app, port, target=None, node_port=None):
    p = {'name': 'http', 'port': port, 'targetPort': target or port}
    if node_port:
        p['nodePort'] = node_port
    spec = {'selector': {'app': app}, 'ports': [p]}
    if node_port:
        spec['type'] = 'NodePort'
    return resource('v1', 'Service', name, spec=spec)


def deployment(name, container, *, account=None, volumes=None):
    labels = {'app': name}
    template = {'metadata': {'labels': labels},
                'spec': {'containers': [container]}}
    if account:
        template['spec']['serviceAccountName'] = account
    if volumes:
        template['spec']['volumes'] = volumes
    return resource('apps/v1', 'Deployment', name,
                    spec={'replicas': 1, 'selector': {'matchLabels': labels}, 'template': template})


def config_volume(name):
    return {'name': name, 'configMap': {'name': name}}


def match(app, namespace=NS):
    return {'matchLabels': {'app': app, K8S_NS: namespace}}


def port(number, protocol='TCP'):
    return [{'ports': [{'port': str(number), 'protocol': protocol}]}]


def destination(app, number, namespace=NS):
    return {'toEndpoints': [match(app, namespace)], 'toPorts': port(number)}


def policy(name, ingress, egress):
    return resource('cilium.io/v2', 'CiliumNetworkPolicy', name, spec={
        'endpointSelector': {'matchLabels': {'app': name}}, 'ingress': ingress, 'egress': egress})


def dns_config(address, cluster_dns):
    options = {'nameservers': [cluster_dns], 'searches': [f'{NS}.svc.cluster.local', 'svc.cluster.local', 'cluster.local'],
               'options': [{'name': 'ndots', 'value': '1'}]}
    corefile = f'''.:53 {{
    errors
    health
    ready
    hosts {{
        {address} {HOST}
        ttl 1
        fallthrough
    }}
    forward . {cluster_dns}
}}
'''
    return options, cm('demo-dns', 'Corefile', corefile)


def write(objects):
    print(json.dumps({'apiVersion': 'v1', 'kind': 'List', 'items': objects}, indent=2))


def main():
    if sys.argv[1] == 'dns':
        cluster_ip, address = sys.argv[2:]
        assert address in {'198.18.43.2', '198.18.43.3'}
        write([dns_config(address, cluster_ip)[1]])
        sys.exit(0)

    if sys.argv[1] == 'resolver':
        cluster_ip, dns_image = sys.argv[2:]
        resolver = resource('v1', 'Service', 'demo-dns', spec={'selector': {'app': 'demo-dns'}, 'ports': [
            {'name': protocol.lower(), 'port': 53, 'targetPort': 53, 'protocol': protocol} for protocol in ('UDP', 'TCP')]})
        resolver_container = {'name': 'coredns', 'image': dns_image, 'args': ['-conf', '/etc/demo-coredns/Corefile'],
                              'volumeMounts': [{'name': 'demo-dns', 'mountPath': '/etc/demo-coredns'}],
                              'readinessProbe': {'httpGet': {'path': '/ready', 'port': 8181}},
                              'resources': {'requests': {'cpu': '10m', 'memory': '24Mi'}}}
        write([dns_config('198.18.43.2', cluster_ip)[1], resolver,
               deployment('demo-dns', resolver_container, volumes=[config_volume('demo-dns')])])
        sys.exit(0)

    assert sys.argv[1] == 'shop'
    resolver_ip = sys.argv[2]
    base = json.loads((ROOT / 'workloads.json').read_text(encoding='utf-8'))['items']
    items = []
    for obj in base:
        if obj['kind'] in {'Namespace', 'Ingress'} or obj['metadata']['name'] == 'test-client':
            continue
        obj['metadata']['namespace'] = NS
        if obj['kind'] == 'Deployment':
            pod = obj['spec']['template']
            name = obj['metadata']['name']
            if name == 'api':
                pod['spec']['dnsPolicy'] = 'None'
                pod['spec']['dnsConfig'] = dns_config('198.18.43.2', resolver_ip)[0]
                for field in pod['spec']['containers'][0]['env']:
                    if field['name'] == 'PAYMENT_URL':
                        field['value'] = f'https://{HOST}/charge'
        if obj['kind'] == 'Service' and obj['metadata']['name'] == 'web':
            obj = svc('web', 'web', 8080, node_port=30081)
        items.append(obj)

    api_code = (ROOT / 'api.py').read_text(encoding='utf-8').replace('redis.data.svc.cluster.local', f'redis.{NS}.svc.cluster.local')
    nginx_code = (ROOT / 'nginx.conf').read_text(encoding='utf-8').replace('api.backend.svc.cluster.local', f'api.{NS}.svc.cluster.local')
    nginx_code = nginx_code.replace(f'location = /products {{ proxy_pass http://api.{NS}.svc.cluster.local',
                                    f'location = /products {{ proxy_pass http://catalog.{NS}.svc.cluster.local')
    for obj in items:
        if obj['kind'] == 'ConfigMap' and obj['metadata']['name'] == 'shop-api':
            obj['data']['api.py'] = api_code
        if obj['kind'] == 'ConfigMap' and obj['metadata']['name'] == 'shop-nginx':
            obj['data']['default.conf'] = nginx_code

    catalog = deepcopy(next(o for o in items if o['kind'] == 'Deployment' and o['metadata']['name'] == 'api'))
    catalog['metadata']['name'] = 'catalog'
    catalog['spec']['selector']['matchLabels']['app'] = 'catalog'
    catalog['spec']['template']['metadata']['labels']['app'] = 'catalog'
    catalog['spec']['template']['spec'].pop('dnsPolicy')
    catalog['spec']['template']['spec'].pop('dnsConfig')
    items.extend([catalog, svc('catalog', 'catalog', 8080), resource('v1', 'ServiceAccount', 'operations'),
                  deployment('operations', {'name': 'probe', 'image': 'python:3.13-slim', 'command': ['sleep', 'infinity']}, account='operations')])

    web_api = {'fromEndpoints': [match('web')], 'toPorts': port(8080)}
    api_dns = {'toEndpoints': [match('demo-dns')], 'toPorts': [{'ports': [{'port': '53', 'protocol': 'ANY'}], 'rules': {'dns': [{'matchPattern': '*'}]}}]}
    dns_standard = {'toEndpoints': [match('kube-dns', 'kube-system')], 'toPorts': port(53, 'ANY')}
    dns_standard['toEndpoints'][0]['matchLabels']['k8s-app'] = dns_standard['toEndpoints'][0]['matchLabels'].pop('app')
    web_api['fromEndpoints'][0]['matchLabels']['io.cilium.k8s.policy.serviceaccount'] = 'web'
    api_acl = [
        {**web_api, 'toPorts': [{**port(8080)[0], 'rules': {'http': [
            {'method': '^GET$', 'path': '^/products$'},
            {'method': '^POST$', 'path': '^/orders$'},
        ]}}]},
        {'fromEndpoints': [{'matchLabels': {K8S_NS: NS, 'io.cilium.k8s.policy.serviceaccount': 'operations'}}],
         'toPorts': [{**port(8080)[0], 'rules': {'http': [{'method': '^GET$', 'path': '^/admin$'}]}}]},
    ]
    items.extend([
        policy('api', api_acl, [api_dns, destination('redis', 6379), {'toFQDNs': [{'matchName': HOST}], 'toPorts': port(443)}]),
        policy('catalog', [web_api], [dns_standard]),
    ])

    write(items)


if __name__ == '__main__':
    main()
