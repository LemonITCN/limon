#!/usr/bin/env python3
"""给发布目录生成 SHA256SUMS.txt 并用三把 Ed25519 发布密钥各签一份（docs/spec.md 10、docs/signing.md）。

    scripts/sign-release.py <发布目录>

密钥从环境变量 LIMON_SERVER_RELEASE_KEY / LIMON_WORKER_RELEASE_KEY / LIMON_CONTROL_RELEASE_KEY 读（base64 的 32 字节私钥），
签完核对公钥与 crates/limon-update/keys/*.pub 一致，不一致就失败。需要 cryptography（pip install cryptography）。
"""
import base64, hashlib, os, sys
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives import serialization

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..'))
d = sys.argv[1]
files = sorted(f for f in os.listdir(d) if os.path.isfile(os.path.join(d, f)) and not f.startswith('SHA256SUMS'))
if not files:
    sys.exit('发布目录是空的')
lines = []
for f in files:
    h = hashlib.sha256()
    with open(os.path.join(d, f), 'rb') as fp:
        for chunk in iter(lambda: fp.read(1 << 20), b''):
            h.update(chunk)
    lines.append(f'{h.hexdigest()}  {f}\n')
sums = ''.join(lines).encode()
open(os.path.join(d, 'SHA256SUMS.txt'), 'wb').write(sums)
for comp in ['server', 'worker', 'control']:
    raw = os.environ.get(f'LIMON_{comp.upper()}_RELEASE_KEY', '').strip()
    if not raw:
        sys.exit(f'缺少 LIMON_{comp.upper()}_RELEASE_KEY')
    k = Ed25519PrivateKey.from_private_bytes(base64.b64decode(raw)[:32])
    pub = base64.b64encode(k.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)).decode()
    expect = open(os.path.join(ROOT, 'crates/limon-update/keys', f'{comp}.pub')).read().strip()
    if pub != expect:
        sys.exit(f'{comp} 发布密钥与程序里的公钥不一致（docs/signing.md），拒绝发布')
    open(os.path.join(d, f'SHA256SUMS.txt.{comp}.sig'), 'w').write(base64.b64encode(k.sign(sums)).decode() + '\n')
print(f'已签名 {len(files)} 个文件')
