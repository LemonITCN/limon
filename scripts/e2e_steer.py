#!/usr/bin/env python3
"""端到端测试：AI 工作中插话与排队（docs/spec.md）。

- 插话（mode=steer）：放进这一轮，AI 回答完不结束，接着回应插话；整个过程只有一轮；
- 排队（mode=queue 或不填）：这一轮结束后再开一轮；
- 停止：插话和排队都清掉，不再发出。

用法：scripts/e2e_steer.py <二进制目录>
"""
import os, subprocess, sys, tempfile, time

sys.argv = [sys.argv[0], sys.argv[1] if len(sys.argv) > 1 else "target/debug"]
HERE = os.path.dirname(os.path.abspath(__file__))
src = open(f"{HERE}/e2e.py").read()
g = {"__name__": "e2e_base", "__file__": f"{HERE}/e2e.py"}
exec(compile(src.split("\ntmp = tempfile.mkdtemp", 1)[0], f"{HERE}/e2e.py", "exec"), g)
req, totp, wait_idle, BIN, PORT, LLM_PORT = g["req"], g["totp"], g["wait_idle"], g["BIN"], g["PORT"], g["LLM_PORT"]


def texts(sid, tok):
    ms = req("GET", f"/api/sessions/{sid}/messages", token=tok)
    return [(m["role"], m["text"]) for m in ms if m["role"] in ("user", "assistant")]


tmp = tempfile.mkdtemp(prefix="limon-e2e-steer-")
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

    # 插话
    sid = req("POST", "/api/sessions", {"model": model}, token=a)["id"]
    req("POST", f"/api/sessions/{sid}/messages", {"text": "插话测试 慢慢说"}, token=a)
    time.sleep(1)
    m = req("POST", f"/api/sessions/{sid}/messages", {"text": "改主意了，换 B 方案", "mode": "steer"}, token=a)
    assert m["queued"] and m.get("steer"), m
    wait_idle(sid, a)
    t = texts(sid, a)
    assert t == [("user", "插话测试 慢慢说"), ("assistant", "原来的回答"), ("user", "改主意了，换 B 方案"), ("assistant", "收到插话：改主意了，换 B 方案")], t
    print("✓ 插话：同一轮里接着回应，顺序正确")

    # 排队
    sid = req("POST", "/api/sessions", {"model": model}, token=a)["id"]
    req("POST", f"/api/sessions/{sid}/messages", {"text": "插话测试 慢慢说"}, token=a)
    time.sleep(1)
    m = req("POST", f"/api/sessions/{sid}/messages", {"text": "排队 再看看日志", "mode": "queue"}, token=a)
    assert m["queued"] and not m.get("steer"), m
    time.sleep(0.5)
    wait_idle(sid, a)
    time.sleep(0.5)
    wait_idle(sid, a)
    t = texts(sid, a)
    assert t == [("user", "插话测试 慢慢说"), ("assistant", "原来的回答"), ("user", "排队 再看看日志"), ("assistant", "收到排队：排队 再看看日志")], t
    print("✓ 排队：这一轮结束后再发")

    # 停止
    sid = req("POST", "/api/sessions", {"model": model}, token=a)["id"]
    req("POST", f"/api/sessions/{sid}/messages", {"text": "插话测试 慢慢说"}, token=a)
    time.sleep(1)
    req("POST", f"/api/sessions/{sid}/messages", {"text": "改主意了", "mode": "steer"}, token=a)
    req("POST", f"/api/sessions/{sid}/messages", {"text": "排队 别发", "mode": "queue"}, token=a)
    req("POST", f"/api/sessions/{sid}/cancel", token=a)
    wait_idle(sid, a)
    time.sleep(1)
    t = [x for x in texts(sid, a) if x[0] == "user"]
    assert t == [("user", "插话测试 慢慢说")], t
    print("✓ 停止：插话与排队都不再发出")
    print("全部通过")
finally:
    for pr in procs:
        pr.terminate()
