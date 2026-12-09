#!/usr/bin/env python3
"""给 Flutter 客户端真窗口测试起一套本机环境：假大模型 + limon-server（target/debug），
初始化管理员、加假模型供应商、建用户 alice（初始密码 alice-password-1，首次登录要改）。

用法：python3 scripts/dev_flutter_server.py <数据目录>
起好后把「地址#指纹」写到 <数据目录>/addr.txt，前台一直运行，Ctrl+C / kill 时停掉两个进程。
"""
import base64, hashlib, hmac, json, os, signal, ssl, struct, subprocess, sys, time, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PORT, LLM = 18743, 18997
data = os.path.abspath(sys.argv[1])
os.makedirs(data, exist_ok=True)

ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE
cookie, csrf = "", ""


def req(method, path, body=None):
    global cookie
    r = urllib.request.Request(f"https://127.0.0.1:{PORT}{path}", method=method, data=None if body is None else json.dumps(body).encode())
    r.add_header("content-type", "application/json")
    if cookie:
        r.add_header("cookie", cookie)
    if csrf:
        r.add_header("x-limon-csrf", csrf)
    with urllib.request.urlopen(r, context=ctx) as resp:
        for h in resp.headers.get_all("set-cookie") or []:
            if h.startswith("limon_admin="):
                cookie = h.split(";", 1)[0]
        t = resp.read().decode()
        return json.loads(t) if t else None


def totp(secret):
    key = base64.b32decode(secret.upper() + "=" * (-len(secret) % 8))
    h = hmac.new(key, struct.pack(">Q", int(time.time()) // 30), hashlib.sha1).digest()
    o = h[-1] & 15
    return "%06d" % ((struct.unpack(">I", h[o:o + 4])[0] & 0x7FFFFFFF) % 1000000)


# 被 kill（SIGTERM）时也走 finally 停掉子进程，免得假模型一直占着端口
signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
procs = [subprocess.Popen([sys.executable, f"{ROOT}/scripts/fake_llm.py", str(LLM)])]
log = open(f"{data}/srv.log", "w")
procs.append(subprocess.Popen(
    [f"{ROOT}/target/debug/limon-server", "--data-dir", f"{data}/srv", "--port", str(PORT), "--public-host", "127.0.0.1", "run"],
    stdout=log, stderr=log, env={**os.environ, "LIMON_TEST_OPENCODE_MODELS": f"http://127.0.0.1:{LLM}/zen/go/v1/models"}))
try:
    for _ in range(100):
        try:
            st = req("GET", "/api/setup/state")
            break
        except Exception:
            time.sleep(0.2)
    fp = st["fingerprint"]
    setup = open(f"{data}/srv/keys/setup.token").read().strip()
    r = req("POST", "/api/setup/admin", {"setup_token": setup, "username": "admin", "password": "admin-password-1"})
    r2 = req("POST", "/api/setup/totp", {"ticket": r["ticket"], "code": totp(r["secret"])})
    csrf = r2["csrf"]
    p = req("POST", "/api/admin/providers", {"name": "本机假模型", "kind": "volcengine", "api_key": "sk-test-not-real-0000", "base_url": f"http://127.0.0.1:{LLM}"})
    req("PUT", f"/api/admin/providers/{p['id']}/models/fake-chat", {"model_id": "fake-chat", "enabled": True})
    req("POST", "/api/admin/users", {"username": "alice", "password": "alice-password-1", "display_name": "Alice", "models": {"all": True, "list": []}})
    fp = fp if fp.startswith("sha256-") else "sha256-" + fp
    open(f"{data}/addr.txt", "w").write(f"127.0.0.1:{PORT}#{fp}")
    print("ready", flush=True)
    procs[1].wait()
finally:
    for pr in procs:
        pr.terminate()
