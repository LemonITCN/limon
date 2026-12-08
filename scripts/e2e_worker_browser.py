#!/usr/bin/env python3
"""端到端测试：worker 内置浏览器（docs/worker-browser.md）。

本机起服务器、假大模型、真的 worker（用电脑上的 Chrome，后台运行）和两个本地网页（当两个网站），检查：
- 会话引用了开着浏览器的 worker 时，模型有带 worker 参数的 browser_* 工具和 browser_fill_secret；
- 第一次访问网站弹「访问网站」卡片（仅这次 / 本会话 / 一直允许 / 拒绝），本会话允许后同一网站不再问，拒绝后模型得到「没有允许」，一直允许记在 worker 上；
- 「填写登录信息」卡片：新填账号并保存，内容填进网页但不进对话记录；第二次直接选保存的账号；
- 保存的账号可以列出、删除；
- 截图作为图片回到对话。

用法：scripts/e2e_worker_browser.py <二进制目录>（要先 cargo build -p limon-server -p limon-worker）
"""
import json, os, subprocess, sys, tempfile, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

sys.argv = [sys.argv[0], sys.argv[1] if len(sys.argv) > 1 else "target/debug"]
HERE = os.path.dirname(os.path.abspath(__file__))
src = open(f"{HERE}/e2e.py").read()
base_src = src.split("\ntmp = tempfile.mkdtemp", 1)[0]
g = {"__name__": "e2e_base", "__file__": f"{HERE}/e2e.py"}
exec(compile(base_src, f"{HERE}/e2e.py", "exec"), g)
req, totp, wait_idle, ApiError, BIN, PORT, LLM_PORT = g["req"], g["totp"], g["wait_idle"], g["ApiError"], g["BIN"], g["PORT"], g["LLM_PORT"]

PAGE = """<!doctype html><html><head><title>路由器登录</title></head><body><h1>管理页面</h1>
<form onsubmit="document.getElementById('out').textContent='limon-e2e 已登录 '+document.getElementById('u').value+' '+document.getElementById('p').value.length;return false">
<label>用户名 <input id="u"></label><label>密码 <input id="p" type="password"></label><button type="submit">登录</button></form>
<div id="out"></div></body></html>"""


class Page(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        b = PAGE.encode()
        self.send_response(200)
        self.send_header("content-type", "text/html; charset=utf-8")
        self.send_header("content-length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)


def site():
    s = ThreadingHTTPServer(("127.0.0.1", 0), Page)
    threading.Thread(target=s.serve_forever, daemon=True).start()
    return s.server_address[1]


def messages(sid, tok):
    m = req("GET", f"/api/sessions/{sid}/messages", token=tok)
    return m.get("messages", m) if isinstance(m, dict) else m


def last_text(sid, tok):
    return [m for m in messages(sid, tok) if m["role"] == "assistant" and m["text"]][-1]["text"]


def say(sid, tok, text):
    req("POST", f"/api/sessions/{sid}/messages", {"text": text}, token=tok)
    time.sleep(0.3)


def pending(sid, tok, kind, secs=60):
    for _ in range(secs * 10):
        pc = req("GET", f"/api/sessions/{sid}", token=tok).get("pending_confirm")
        if pc and pc.get("kind") == kind:
            return pc
        time.sleep(0.1)
    raise SystemExit(f"等不到 {kind} 卡片")


def done(sid, tok):
    wait_idle(sid, tok, 180)
    return last_text(sid, tok)


tmp = tempfile.mkdtemp(prefix="limon-e2e-wbrowser-")
procs = []
try:
    procs.append(subprocess.Popen([sys.executable, f"{HERE}/fake_llm.py", str(LLM_PORT)]))
    procs.append(subprocess.Popen([f"{BIN}/limon-server", "--data-dir", f"{tmp}/srv", "--port", str(PORT), "--public-host", "127.0.0.1", "run"], stdout=open(f"{tmp}/srv.log", "w"), stderr=subprocess.STDOUT))
    for _ in range(100):
        try:
            req("GET", "/api/info")
            break
        except Exception:
            time.sleep(0.2)
    setup = open(f"{tmp}/srv/keys/setup.token").read().strip()
    r = req("POST", "/api/setup/admin", {"setup_token": setup, "username": "admin", "password": "admin-password-1"})
    csrf = req("POST", "/api/setup/totp", {"ticket": r["ticket"], "code": totp(r["secret"])})["csrf"]
    p = req("POST", "/api/admin/providers", {"name": "假模型", "kind": "volcengine", "api_key": "sk-test-not-real-0000", "base_url": f"http://127.0.0.1:{LLM_PORT}"}, csrf=csrf)
    req("PUT", f"/api/admin/providers/{p['id']}/models/fake-chat", {"enabled": True}, csrf=csrf)
    u = req("POST", "/api/admin/users", {"username": "alice", "password": "alice-password-1", "models": {"all": True, "list": []}}, csrf=csrf)
    en = req("POST", "/api/admin/enrollments", {"name": "家里", "users": [u["id"]]}, csrf=csrf)
    wdir = f"{tmp}/worker"
    env = dict(os.environ, LIMON_WORKER_DATA=wdir)
    out = subprocess.run([f"{BIN}/limon-worker", "join", en["code"]], env=env, capture_output=True, text=True)
    assert out.returncode == 0, out.stderr
    procs.append(subprocess.Popen([f"{BIN}/limon-worker", "run"], env=env, stdout=open(f"{tmp}/worker.log", "w"), stderr=subprocess.STDOUT))
    tok = req("POST", "/api/auth/login", {"username": "alice", "password": "alice-password-1", "device_name": "公司电脑", "platform": "macos"})["token"]
    req("POST", "/api/me/password", {"old_password": "alice-password-1", "new_password": "alice-password-2"}, token=tok)
    ws = []
    for _ in range(100):
        ws = req("GET", "/api/workers", token=tok)
        if ws and ws[0]["online"] and ws[0].get("browser"):
            break
        time.sleep(0.2)
    assert ws and ws[0]["online"] and ws[0]["browser"], ws
    wid = ws[0]["id"]
    print("✓ worker 在线并报告浏览器可用")

    s = req("POST", "/api/sessions", {"model": {"provider_id": p["id"], "model_id": "fake-chat"}, "workers": [wid]}, token=tok)
    sid = s["id"]
    say(sid, tok, "列工具")
    t = done(sid, tok)
    assert "browser_navigate" in t and "browser_fill_secret" in t, t
    print("✓ 模型拿到 worker 浏览器工具（含 browser_fill_secret）")

    port1, port2, port3 = site(), site(), site()
    url1 = f"http://127.0.0.1:{port1}/"
    say(sid, tok, f"worker浏览器打开 {url1}")
    pc = pending(sid, tok, "browser_site")
    assert [c["value"] for c in pc["choices"]] == ["once", "session", "always", "deny"], pc
    assert f"127.0.0.1:{port1}" in pc["summary"], pc
    req("POST", f"/api/sessions/{sid}/confirm", {"confirm_id": pc["id"], "approve": True, "choice": "session"}, token=tok)
    t = done(sid, tok)
    assert "路由器登录" in t, t
    print("✓ 第一次访问弹「访问网站」卡片，本会话允许后打开")

    say(sid, tok, f"worker浏览器打开 {url1}")
    t = done(sid, tok)
    assert "路由器登录" in t and req("GET", f"/api/sessions/{sid}", token=tok).get("pending_confirm") is None, t
    print("✓ 本会话已允许的网站不再询问")

    say(sid, tok, "worker浏览器填密码")
    pc = pending(sid, tok, "browser_secret")
    sec = pc["secret"]
    assert sec["origin"] == f"127.0.0.1:{port1}" and [f["kind"] for f in sec["fields"]] == ["username", "password"] and sec["saved"] == [], sec
    try:
        req("POST", f"/api/sessions/{sid}/confirm", {"confirm_id": pc["id"], "approve": True}, token=tok)
        raise SystemExit("填写卡片不能用 confirm 同意")
    except ApiError:
        pass
    req("POST", f"/api/sessions/{sid}/secret", {"confirm_id": pc["id"], "username": "admin", "password": "s3cret!pw", "save": True, "values": {}}, token=tok)
    t = done(sid, tok)
    assert "用户已填写" in t, t
    say(sid, tok, "worker浏览器点击登录")
    done(sid, tok)
    say(sid, tok, "worker浏览器读文字")
    t = done(sid, tok)
    assert "limon-e2e 已登录 admin 9" in t, t
    print("✓ 填写登录信息：新账号填进网页并保存")

    creds = req("GET", "/api/me/credentials", token=tok)
    assert len(creds) == 1 and creds[0]["origin"] == f"127.0.0.1:{port1}" and creds[0]["username"] == "admin" and "password" not in json.dumps(creds), creds
    say(sid, tok, "worker浏览器填密码")
    pc = pending(sid, tok, "browser_secret")
    assert [a["username"] for a in pc["secret"]["saved"]] == ["admin"], pc
    req("POST", f"/api/sessions/{sid}/secret", {"confirm_id": pc["id"], "credential_id": pc["secret"]["saved"][0]["id"]}, token=tok)
    t = done(sid, tok)
    assert "用户已填写" in t, t
    print("✓ 第二次直接选保存的账号")

    say(sid, tok, "worker浏览器截图")
    done(sid, tok)
    tm = [m for m in messages(sid, tok) if m["role"] == "tool"][-1]
    assert tm.get("attachments") or tm.get("images"), tm
    print("✓ 截图作为图片回到对话")

    dump = json.dumps(messages(sid, tok), ensure_ascii=False)
    assert "s3cret" not in dump, "密码进了对话记录"
    assert "s3cret" not in open(f"{tmp}/srv.log").read() and "s3cret" not in open(f"{tmp}/worker.log").read(), "密码进了日志"
    print("✓ 密码不进对话记录和日志")

    say(sid, tok, f"worker浏览器打开 http://127.0.0.1:{port2}/")
    pc = pending(sid, tok, "browser_site")
    req("POST", f"/api/sessions/{sid}/confirm", {"confirm_id": pc["id"], "approve": False, "choice": "deny"}, token=tok)
    t = done(sid, tok)
    assert "没有允许" in t, t
    print("✓ 拒绝访问后模型得到「没有允许」")

    say(sid, tok, f"worker浏览器打开 http://127.0.0.1:{port3}/")
    pc = pending(sid, tok, "browser_site")
    req("POST", f"/api/sessions/{sid}/confirm", {"confirm_id": pc["id"], "approve": True, "choice": "always"}, token=tok)
    t = done(sid, tok)
    assert "路由器登录" in t, t
    cfg = json.load(open(f"{wdir}/worker.json"))
    assert f"127.0.0.1:{port3}" in cfg["browser"]["always_sites"], cfg["browser"]
    s2 = req("POST", "/api/sessions", {"model": {"provider_id": p["id"], "model_id": "fake-chat"}, "workers": [wid]}, token=tok)
    say(s2["id"], tok, f"worker浏览器打开 http://127.0.0.1:{port3}/")
    t = done(s2["id"], tok)
    assert "路由器登录" in t, t
    print("✓ 一直允许记在 worker 上，新会话不再询问")

    req("DELETE", f"/api/me/credentials/{creds[0]['id']}", token=tok)
    assert req("GET", "/api/me/credentials", token=tok) == []
    print("✓ 删除保存的账号")

    subprocess.run([f"{BIN}/limon-worker", "browser", "disable"], env=env, capture_output=True, text=True, check=True)
    for _ in range(50):
        ws = req("GET", "/api/workers", token=tok)
        if not ws[0].get("browser"):
            break
        time.sleep(0.2)
    assert not ws[0]["browser"], ws
    say(sid, tok, "列工具")
    t = done(sid, tok)
    assert "browser_fill_secret" not in t, t
    print("✓ worker 关掉浏览器后模型拿不到 worker 浏览器工具")
    print("全部通过")
finally:
    for pr in procs:
        pr.terminate()
    for pr in procs:
        try:
            pr.wait(10)
        except Exception:
            pr.kill()
