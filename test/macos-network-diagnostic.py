"""Compare narrowly scoped resolver access for an anonymous Git HTTPS fetch."""
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit

url = sys.argv[1]
host = urlsplit(url).hostname
ip = socket.getaddrinfo(host, 443, socket.AF_INET, socket.SOCK_STREAM)[0][4][0]
base = ('(version 1)(allow default)(deny file-write*)(deny network*)'
        '(deny mach-register)(deny appleevent-send)(deny mach-lookup)'
        '(allow file-write-data (literal "/dev/null"))'
        '(allow file-write* (subpath (param "STAGE")))(allow network-outbound (remote tcp))')
dns_socket = '(allow network-outbound (remote unix-socket (path-literal "/private/var/run/mDNSResponder")))'
dns_config = '(allow mach-lookup (global-name "com.apple.SystemConfiguration.DNSConfiguration"))'
dnssd = '(allow mach-lookup (global-name "com.apple.dnssd.service"))'
trustd = '(allow mach-lookup (global-name "com.apple.trustd")(global-name "com.apple.trustd.agent"))'
resolve = ['-c', f'http.curloptResolve={host}:443:{ip}']
ca = ['-c', 'http.sslCAInfo=/etc/ssl/cert.pem']
variants = [
    ('strict control', '', []),
    ('trusted lookup', '', resolve),
    ('trusted lookup and system CA file', '', resolve + ca),
    ('trusted lookup and trust evaluation', trustd, resolve),
    ('DNS socket', dns_socket, []),
    ('DNS service', dnssd, []),
    ('DNS socket and configuration', dns_socket + dns_config, []),
    ('DNS socket, configuration, and trust evaluation', dns_socket + dns_config + trustd, []),
    ('DNS services', dns_socket + dns_config + dnssd, []),
    ('DNS services and trust evaluation', dns_socket + dns_config + dnssd + trustd, []),
]
print(subprocess.check_output(['git', '--version'], text=True).strip(), flush=True)
with tempfile.TemporaryDirectory(dir=Path.home()) as stage:
    env = dict(os.environ, HOME=stage, TMPDIR=stage, GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL='/dev/null', GIT_TERMINAL_PROMPT='0')
    for label, rules, options in variants:
        cmd = ['/usr/bin/sandbox-exec', '-D', f'STAGE={stage}', '-p', base + rules, 'git', *options, 'ls-remote', '--exit-code', url, 'HEAD']
        try:
            result = subprocess.run(cmd, cwd=stage, env=env, capture_output=True, text=True, timeout=15)
            detail = ' '.join(line for line in result.stderr.splitlines() if 'fatal:' in line or 'error:' in line)
            print(f'Resolver probe {label}: exit={result.returncode} {detail}', flush=True)
        except subprocess.TimeoutExpired:
            print(f'Resolver probe {label}: timeout', flush=True)
