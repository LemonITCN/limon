#!/usr/bin/env python3
"""端到端测试：联网搜索与打开网页。

本机起服务器与假大模型，检查：
- 没配搜索服务时不给 web_search、/me 报告不可用；配了之后会话默认带 web_search，关掉会话开关就不带（web_fetch 仍在）；
- 后台搜索服务的增改删、排序、启停、测试；
- 搜索服务全部失败时把中文原因交给模型（用假 Key 打真实接口，只会得到鉴权失败）；
- web_fetch 只能打开对话里出现过的网址，拼出来的网址被拒绝；能打开用户给的网址。

用法：scripts/e2e_search.py <二进制目录>（需要能访问外网）
"""
import os, subprocess, sys, tempfile, time

sys.argv = [sys.argv[0], sys.argv[1] if len(sys.argv) > 1 else "target/debug"]
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import importlib.util

spec = importlib.util.spec_from_file_location("e2e_base", f"{HERE}/e2e.py")
src = open(f"{HERE}/e2e.py").read()
base_src = src.split("\ntmp = tempfile.mkdtemp", 1)[0]  # 只取工具函数，不跑原流程
g = {"__name__": "e2e_base", "__file__": f"{HERE}/e2e.py"}
exec(compile(base_src, f"{HERE}/e2e.py", "exec"), g)
req, totp, wait_idle, ApiError, BIN, PORT, LLM_PORT = g["req"], g["totp"], g["wait_idle"], g["ApiError"], g["BIN"], g["PORT"], g["LLM_PORT"]


def last_text(sid, tok):
    msgs = req("GET", f"/api/sessions/{sid}/messages", token=tok)
    msgs = msgs.get("messages", msgs) if isinstance(msgs, dict) else msgs
    return [m for m in msgs if m["role"] == "assistant" and m["text"]][-1]["text"], msgs


def say(sid, tok, text):
    req("POST", f"/api/sessions/{sid}/messages", {"text": text}, token=tok)
    time.sleep(0.3)
    wait_idle(sid, tok)
    return last_text(sid, tok)


tmp = tempfile.mkdtemp(prefix="limon-e2e-search-")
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
    tok = req("POST", "/api/auth/login", {"username": "alice", "password": "alice-password-1", "device_name": "e2e", "platform": "test"})["token"]
    req("POST", "/api/me/password", {"old_password": "alice-password-1", "new_password": "alice-password-2"}, token=tok)
    model = {"provider_id": p["id"], "model_id": "fake-chat"}

    # 1. 没配搜索服务
    assert req("GET", "/api/me", token=tok).get("web_search_available") is False
    s1 = req("POST", "/api/sessions", {"model": model}, token=tok)
    assert s1["web_search"] is True, "新会话默认打开联网搜索"
    t, _ = say(s1["id"], tok, "列工具")
    assert "web_fetch" in t and "web_search" not in t, t
    print("✓ 没配搜索服务：不给 web_search，web_fetch 照常；/me 报告不可用；新会话开关默认打开")

    # 2. 后台管理
    lst = req("GET", "/api/admin/search", csrf=csrf)
    assert {k["kind"] for k in lst["kinds"]} == {"volc_custom", "volc_global", "bocha", "searxng"}, lst
    a = req("POST", "/api/admin/search", {"kind": "volc_custom", "name": "火山国内", "api_key": "fake-volc-key-123456"}, csrf=csrf)["id"]
    b = req("POST", "/api/admin/search", {"kind": "bocha", "name": "博查", "api_key": "sk-fake-bocha-123456"}, csrf=csrf)["id"]
    c = req("POST", "/api/admin/search", {"kind": "volc_global", "api_key": "fake-global-key-123456"}, csrf=csrf)["id"]
    try:
        req("POST", "/api/admin/search", {"kind": "google", "api_key": "x"}, csrf=csrf)
        raise SystemExit("不支持的类型应当被拒绝")
    except ApiError:
        pass
    ids = [x["id"] for x in req("GET", "/api/admin/search", csrf=csrf)["providers"]]
    assert ids == [a, b, c], ids
    req("PUT", "/api/admin/search/order", {"ids": [b, a, c]}, csrf=csrf)
    req("PUT", f"/api/admin/search/{c}", {"enabled": False, "name": "火山海外"}, csrf=csrf)
    lst = req("GET", "/api/admin/search", csrf=csrf)["providers"]
    assert [x["id"] for x in lst] == [b, a, c] and not lst[2]["enabled"] and lst[2]["name"] == "火山海外", lst
    assert all("fake" not in x["key_hint"][4:-4] for x in lst) and lst[0]["key_hint"].startswith("sk-f"), lst
    tr = req("POST", f"/api/admin/search/{a}/test", {"query": "天气"}, csrf=csrf)
    assert tr["ok"] is False and tr["error"], tr
    print(f"✓ 后台：增、排序、停用、改名、Key 只显示前后 4 位、测试（假 Key：{tr['error']}）")
    lst = req("GET", "/api/admin/search", csrf=csrf)["providers"]
    assert next(x for x in lst if x["id"] == a)["last_error"], "失败原因应当记下来"

    # 3. 会话里搜索：按顺序主备，全部失败时原因交给模型
    assert req("GET", "/api/me", token=tok)["web_search_available"] is True
    s2 = req("POST", "/api/sessions", {"model": model}, token=tok)
    t, _ = say(s2["id"], tok, "列工具")
    assert "web_search" in t and "web_fetch" in t and "PROMPT:搜索" in t, t
    t, msgs = say(s2["id"], tok, "搜索测试")
    tool = [m for m in msgs if m["role"] == "tool"][-1]["text"]
    assert "所有搜索服务都失败了" in tool and "博查" in tool and "火山国内" in tool and "火山海外" not in tool, tool
    assert tool.index("博查") < tool.index("火山国内"), "应当按顺序先用博查"
    print(f"✓ 搜索按顺序主备，停用的不用，失败原因交给模型：{tool[:120]}")

    # 4. 关掉会话开关
    s2b = req("PATCH", f"/api/sessions/{s2['id']}", {"web_search": False}, token=tok)
    assert s2b["web_search"] is False
    t, _ = say(s2["id"], tok, "列工具")
    assert "web_search" not in t and "web_fetch" in t and "PROMPT:无" in t, t
    s3 = req("POST", "/api/sessions", {"model": model, "web_search": False}, token=tok)
    assert s3["web_search"] is False
    print("✓ 会话关掉联网搜索：不给 web_search，web_fetch 仍在；新建时也能直接关")

    # 5. web_fetch 白名单
    t, msgs = say(s2["id"], tok, "外泄")
    tool = [m for m in msgs if m["role"] == "tool"][-1]["text"]
    assert "没有在对话里出现过" in tool, tool
    t, msgs = say(s2["id"], tok, "抓取 https://example.com/")
    tool = [m for m in msgs if m["role"] == "tool"][-1]["text"]
    assert "Example Domain" in tool and "网址：https://example.com/" in tool, tool
    t, msgs = say(s2["id"], tok, "抓取 http://127.0.0.1:8443/")
    tool = [m for m in msgs if m["role"] == "tool"][-1]["text"]
    assert "内网或本机" in tool, tool
    print("✓ web_fetch：拼出来的网址被拒、用户给的网址能打开、内网地址被拒")

    # 6. 删除后不可用
    for x in (a, b, c):
        req("DELETE", f"/api/admin/search/{x}", csrf=csrf)
    assert req("GET", "/api/me", token=tok)["web_search_available"] is False
    print("✓ 删除全部搜索服务后 /me 报告不可用")
    print("全部通过")
finally:
    for p in procs:
        p.terminate()
    log = f"{tmp}/srv.log"
    if os.path.exists(log) and os.environ.get("SHOW_LOG"):
        print(open(log).read()[-3000:])
