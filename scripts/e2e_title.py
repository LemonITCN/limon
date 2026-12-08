#!/usr/bin/env python3
"""端到端测试：会话自动标题。

- 第一轮看不出主题（只是打招呼）：先用用户原话当标题，标成待定；
- 后面一轮说清楚要做什么：重新起一个具体的标题；
- 用户手动改过的标题不再自动改。

用法：scripts/e2e_title.py <二进制目录>
"""
import os, subprocess, sys, tempfile, time

sys.argv = [sys.argv[0], sys.argv[1] if len(sys.argv) > 1 else "target/debug"]
HERE = os.path.dirname(os.path.abspath(__file__))
src = open(f"{HERE}/e2e.py").read()
g = {"__name__": "e2e_base", "__file__": f"{HERE}/e2e.py"}
exec(compile(src.split("\ntmp = tempfile.mkdtemp", 1)[0], f"{HERE}/e2e.py", "exec"), g)
req, totp, wait_idle, BIN, PORT, LLM_PORT = g["req"], g["totp"], g["wait_idle"], g["BIN"], g["PORT"], g["LLM_PORT"]


def say(sid, tok, text):
    req("POST", f"/api/sessions/{sid}/messages", {"text": text}, token=tok)
    time.sleep(0.3)
    return wait_idle(sid, tok)


tmp = tempfile.mkdtemp(prefix="limon-e2e-title-")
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
    req("POST", "/api/admin/users", {"username": "alice", "password": "alice-password-1", "models": {"all": True, "list": []}}, csrf=csrf)
    a = req("POST", "/api/auth/login", {"username": "alice", "password": "alice-password-1", "device_name": "电脑", "platform": "macos"})["token"]
    req("POST", "/api/me/password", {"old_password": "alice-password-1", "new_password": "alice-password-2"}, token=a)
    model = {"provider_id": p["id"], "model_id": "fake-chat"}

    sid = req("POST", "/api/sessions", {"model": model}, token=a)["id"]
    s = say(sid, a, "你好 标题测试")
    assert s["title"] == "你好 标题测试", "看不出主题时先用原话：" + s["title"]
    s = say(sid, a, "标题测试 帮我看看杭州这周末的天气")
    assert s["title"] == "杭州周末天气与出行建议", "说清楚后要重新起名：" + s["title"]
    s = say(sid, a, "标题测试 再看看下周")
    assert s["title"] == "杭州周末天气与出行建议", s["title"]
    print("✓ 第一轮只打招呼：先用原话，说清楚要做什么后重新起标题，之后不再改")

    sid = req("POST", "/api/sessions", {"model": model}, token=a)["id"]
    say(sid, a, "在吗 标题测试")
    req("PATCH", f"/api/sessions/{sid}", {"title": "我自己起的"}, token=a)
    s = say(sid, a, "标题测试 杭州天气")
    assert s["title"] == "我自己起的", "手动改过的不能再自动改：" + s["title"]
    print("✓ 手动改过的标题不再自动改")

    sid = req("POST", "/api/sessions", {"model": model}, token=a)["id"]
    s = say(sid, a, "列工具")
    assert s["title"] == "测试会话", s["title"]
    print("✓ 第一轮就有主题：直接起标题")
    print("全部通过")
finally:
    for pr in procs:
        pr.terminate()
