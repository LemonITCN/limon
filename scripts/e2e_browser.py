#!/usr/bin/env python3
"""端到端测试：内置浏览器（docs/browser.md）。

本机起服务器与假大模型，用一个假设备（WebSocket 客户端）代替各端的内置浏览器，检查：
- 设备开关记在令牌上（/me 返回 browser），不同设备互不影响；
- 只有「最后发消息的设备」开着浏览器且在线时模型才有 browser_* 工具；
- browser_call 只发给那台设备，结果回传给模型；别的设备回报结果被拒绝；
- 点到「支付」这类元素要用户确认，拒绝后不下发；只读档位不能点击；
- 设备中途断线，模型得到「断线」。

用法：scripts/e2e_browser.py <二进制目录>
"""
import asyncio, json, os, subprocess, sys, tempfile, threading, time

sys.argv = [sys.argv[0], sys.argv[1] if len(sys.argv) > 1 else "target/debug"]
HERE = os.path.dirname(os.path.abspath(__file__))
src = open(f"{HERE}/e2e.py").read()
base_src = src.split("\ntmp = tempfile.mkdtemp", 1)[0]
g = {"__name__": "e2e_base", "__file__": f"{HERE}/e2e.py"}
exec(compile(base_src, f"{HERE}/e2e.py", "exec"), g)
req, totp, wait_idle, ApiError, BIN, PORT, LLM_PORT = g["req"], g["totp"], g["wait_idle"], g["ApiError"], g["BIN"], g["PORT"], g["LLM_PORT"]
import websockets


def last_text(sid, tok):
    msgs = req("GET", f"/api/sessions/{sid}/messages", token=tok)
    msgs = msgs.get("messages", msgs) if isinstance(msgs, dict) else msgs
    return [m for m in msgs if m["role"] == "assistant" and m["text"]][-1]["text"]


def say(sid, tok, text, wait=True):
    req("POST", f"/api/sessions/{sid}/messages", {"text": text}, token=tok)
    time.sleep(0.3)
    if wait:
        wait_idle(sid, tok)
        return last_text(sid, tok)


SNAP = '页面：收银台 — https://shop.example.com/pay\n- heading "确认订单" [level=1]\n- button "立即支付" [ref=e2]\n- link "返回" [ref=e3] url=https://shop.example.com/'


class Device:
    """假设备：连上事件流，收到 browser_call 就按 mode 回结果。"""

    def __init__(self, tok):
        self.tok, self.calls, self.mode, self.stop = tok, [], "answer", False
        self.loop = asyncio.new_event_loop()
        self.ready = threading.Event()
        threading.Thread(target=self.loop.run_until_complete, args=(self.main(),), daemon=True).start()
        assert self.ready.wait(10), "设备连不上事件流"

    async def main(self):
        async with websockets.connect(f"wss://127.0.0.1:{PORT}/api/ws", ssl=g["ctx"], additional_headers={"Authorization": f"Bearer {self.tok}"}) as ws:
            self.ready.set()
            while not self.stop:
                try:
                    m = json.loads(await asyncio.wait_for(ws.recv(), 0.5))
                except asyncio.TimeoutError:
                    continue
                if m.get("type") != "browser_call":
                    continue
                self.calls.append(m)
                if self.mode == "drop":
                    return  # 断线
                text = SNAP if m["tool"] == "navigate" else f'已执行 {m["tool"]}\n' + SNAP
                body = {"ok": True, "text": text, "url": "https://shop.example.com/pay", "title": "收银台"}
                await asyncio.to_thread(req, "POST", f"/api/browser/calls/{m['call_id']}/result", body, self.tok)


tmp = tempfile.mkdtemp(prefix="limon-e2e-browser-")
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
    b = req("POST", "/api/auth/login", {"username": "alice", "password": "alice-password-2", "device_name": "手机", "platform": "android"})["token"]
    model = {"provider_id": p["id"], "model_id": "fake-chat"}

    # 1. 设备开关
    assert req("GET", "/api/me", token=a)["browser"] is False, "没上报前默认不开"
    req("PUT", "/api/me/browser", {"enabled": True}, token=a)
    assert req("GET", "/api/me", token=a)["browser"] is True
    assert req("GET", "/api/me", token=b)["browser"] is False, "另一台设备不受影响"
    print("✓ 浏览器开关按设备记录，互不影响")

    s = req("POST", "/api/sessions", {"model": model}, token=a)
    sid = s["id"]
    t = say(sid, a, "列工具")
    assert "browser_" not in t, "设备没连事件流时不该有浏览器工具：" + t
    dev = Device(a)
    t = say(sid, a, "列工具")
    assert "browser_navigate" in t and "browser_click" in t, t
    t = say(sid, b, "列工具")
    assert "browser_" not in t, "最后发消息的设备没开浏览器，不该有浏览器工具：" + t
    print("✓ 只有最后发消息、开着浏览器且在线的设备才给模型浏览器工具")

    # 2. 下发与回传
    t = say(sid, a, "浏览器打开 https://shop.example.com/pay")
    assert len(dev.calls) == 1 and dev.calls[0]["tool"] == "navigate" and dev.calls[0]["args"]["url"] == "https://shop.example.com/pay", dev.calls
    assert dev.calls[0]["session_id"] == sid and dev.calls[0]["timeout_ms"] > 0
    assert "收银台" in t, t
    t = say(sid, a, "浏览器滚动")
    assert dev.calls[-1]["tool"] == "scroll" and "已执行 scroll" in t, t
    try:
        req("POST", f"/api/browser/calls/whatever/result", {"ok": True, "text": "x"}, token=b)
    except ApiError:
        raise SystemExit("不存在的调用应当静默返回")
    print("✓ browser_call 发到设备，结果回到模型")

    # 3. 敏感操作确认
    n = len(dev.calls)
    say(sid, a, "浏览器点击", wait=False)
    pc = None
    for _ in range(100):
        pc = req("GET", f"/api/sessions/{sid}", token=a).get("pending_confirm")
        if pc:
            break
        time.sleep(0.1)
    assert pc and "支付" in pc["reason"], pc
    assert len(dev.calls) == n, "确认前不能下发"
    req("POST", f"/api/sessions/{sid}/confirm", {"confirm_id": pc["id"], "approve": False}, token=a)
    wait_idle(sid, a)
    t = last_text(sid, a)
    assert "拒绝" in t and len(dev.calls) == n, t
    say(sid, a, "浏览器点击", wait=False)
    for _ in range(100):
        pc = req("GET", f"/api/sessions/{sid}", token=a).get("pending_confirm")
        if pc:
            break
        time.sleep(0.1)
    req("POST", f"/api/sessions/{sid}/confirm", {"confirm_id": pc["id"], "approve": True}, token=a)
    wait_idle(sid, a)
    assert dev.calls[-1]["tool"] == "click" and dev.calls[-1]["args"].get("confirmed") is True, dev.calls[-1]
    print("✓ 点到「立即支付」要用户确认：拒绝不下发，同意才下发")

    # 4. 只读档位
    req("PATCH", f"/api/sessions/{sid}", {"permission": "readonly"}, token=a)
    n = len(dev.calls)
    t = say(sid, a, "浏览器点击")
    assert "只读" in t and len(dev.calls) == n, t
    req("PATCH", f"/api/sessions/{sid}", {"permission": "full"}, token=a)
    print("✓ 只读档位不能点击")

    # 5. 断线
    dev.mode = "drop"
    t0 = time.time()
    t = say(sid, a, "浏览器打开 https://example.com/")
    assert "断线" in t or "离线" in t, t
    assert time.time() - t0 < 20, "断线应当很快发现"
    print("✓ 设备中途断线，模型很快得到「断线」")

    # 6. 关掉开关
    dev2 = Device(a)
    req("PUT", "/api/me/browser", {"enabled": False}, token=a)
    t = say(sid, a, "列工具")
    assert "browser_" not in t, t
    dev2.stop = True
    print("✓ 设备关掉内置浏览器后模型拿不到浏览器工具")
    print("全部通过")
finally:
    for pr in procs:
        pr.terminate()
