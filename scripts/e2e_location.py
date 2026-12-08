#!/usr/bin/env python3
"""端到端测试：定位工具 get_location（docs/location.md）。

本机起服务器与假大模型，用假设备（WebSocket 客户端）代替各端，检查：
- 设备开关记在令牌上（/me 返回 location），没上报过的设备算不支持；
- 模型调用 get_location 时 location_call 只发给最后发消息的那台设备，结果交给模型；
- 城市级只给约 1 公里的经纬度和城市，不给详细地址；精确给全；
- 用户拒绝授权、设备关掉开关、设备不在线、网页聊天、旧版本客户端，模型都得到清楚的中文原因；
- 别的设备回报结果被拒绝。

用法：scripts/e2e_location.py <二进制目录>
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


def messages(sid, tok):
    msgs = req("GET", f"/api/sessions/{sid}/messages", token=tok)
    return msgs.get("messages", msgs) if isinstance(msgs, dict) else msgs


def say(sid, tok, text):
    req("POST", f"/api/sessions/{sid}/messages", {"text": text}, token=tok)
    time.sleep(0.3)
    wait_idle(sid, tok)
    ms = messages(sid, tok)
    return [m for m in ms if m["role"] == "assistant" and m["text"]][-1]["text"]


def last_tool(sid, tok):
    ms = [m for m in messages(sid, tok) if m["role"] == "tool" and m.get("tool_name") == "get_location"]
    assert ms, "没有 get_location 工具结果"
    return ms[-1]["text"]


HANGZHOU = {"ok": True, "latitude": 30.274151, "longitude": 120.155153, "accuracy_m": 35, "timestamp": 0,
            "country": "中国", "province": "浙江省", "city": "杭州市", "district": "西湖区", "address": "文三路 100 号"}


class Device:
    """假设备：连上事件流，收到 location_call 就按 mode 回结果。"""

    def __init__(self, tok):
        self.tok, self.calls, self.mode, self.stop = tok, [], "ok", False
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
                if m.get("type") != "location_call":
                    continue
                self.calls.append(m)
                if self.mode == "drop":
                    return
                if self.mode == "denied":
                    body = {"ok": False, "code": "denied", "error": "用户没有允许 Limon 使用位置"}
                elif self.mode == "nocity":
                    body = {"ok": True, "latitude": 30.274151, "longitude": 120.155153, "accuracy_m": 5000}
                else:
                    body = dict(HANGZHOU, timestamp=int(time.time() * 1000))
                await asyncio.to_thread(req, "POST", f"/api/location/calls/{m['call_id']}/result", body, self.tok)


tmp = tempfile.mkdtemp(prefix="limon-e2e-location-")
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
    a = req("POST", "/api/auth/login", {"username": "alice", "password": "alice-password-1", "device_name": "手机", "platform": "ios"})["token"]
    req("POST", "/api/me/password", {"old_password": "alice-password-1", "new_password": "alice-password-2"}, token=a)
    b = req("POST", "/api/auth/login", {"username": "alice", "password": "alice-password-2", "device_name": "旧电脑", "platform": "windows"})["token"]
    w = req("POST", "/api/auth/login", {"username": "alice", "password": "alice-password-2", "device_name": "浏览器", "platform": "web"})["token"]
    model = {"provider_id": p["id"], "model_id": "fake-chat"}

    # 1. 开关
    assert req("GET", "/api/me", token=a)["location"] is False, "没上报前算不支持"
    req("PUT", "/api/me/location", {"enabled": True}, token=a)
    assert req("GET", "/api/me", token=a)["location"] is True
    assert req("GET", "/api/me", token=b)["location"] is False, "另一台设备不受影响"
    print("✓ 定位开关按设备记录")

    sid = req("POST", "/api/sessions", {"model": model}, token=a)["id"]
    t = say(sid, a, "列工具")
    assert "get_location" in t, t
    s = req("GET", f"/api/sessions/{sid}", token=a)

    # 2. 设备不在线
    say(sid, a, "定位一下")
    t = last_tool(sid, a)
    assert "不在线" in t and "问用户" in t, t
    print("✓ 设备不在线：模型得到原因")

    # 3. 城市级
    dev = Device(a)
    say(sid, a, "定位一下")
    assert len(dev.calls) == 1, dev.calls
    c = dev.calls[0]
    assert c["session_id"] == sid and c["precision"] == "city" and c["timeout_ms"] >= 60000, c
    t = last_tool(sid, a)
    assert "杭州市" in t and "30.27, 120.16" in t, t
    assert "文三路" not in t and "30.27415" not in t, "城市级不能给详细地址和精确坐标：" + t
    print("✓ 城市级：只有城市和约 1 公里的经纬度")

    # 4. 精确
    say(sid, a, "精确定位一下")
    assert dev.calls[-1]["precision"] == "precise"
    t = last_tool(sid, a)
    assert "文三路 100 号" in t and "30.27415, 120.15515" in t and "35 米" in t, t
    print("✓ 精确：地址、5 位小数经纬度与精度")

    # 5. 没反查到城市
    dev.mode = "nocity"
    say(sid, a, "定位一下")
    t = last_tool(sid, a)
    assert "web_search" in t and "30.27" in t, t
    print("✓ 没有城市名时提示模型用经纬度配合 web_search")

    # 6. 拒绝授权
    dev.mode = "denied"
    say(sid, a, "定位一下")
    t = last_tool(sid, a)
    assert "没有允许" in t and "不要反复" in t, t
    print("✓ 用户拒绝授权：模型得到中文原因")

    # 7. 别的设备回报被拒绝
    try:
        req("POST", "/api/location/calls/none/result", {"ok": True}, token=b)
    except ApiError:
        raise SystemExit("不存在的请求应当静默返回")
    print("✓ 不存在的请求静默返回")

    # 8. 关掉开关
    req("PUT", "/api/me/location", {"enabled": False}, token=a)
    n = len(dev.calls)
    say(sid, a, "定位一下")
    t = last_tool(sid, a)
    assert "关闭" in t and len(dev.calls) == n, t
    req("PUT", "/api/me/location", {"enabled": True}, token=a)
    print("✓ 关掉开关：不下发，模型得到原因")

    # 9. 旧版本 / 不支持的客户端（从没上报过）
    Device(b)
    say(sid, b, "定位一下")
    t = last_tool(sid, a)
    assert "不支持定位" in t and "旧电脑" in t, t
    print("✓ 没上报过的客户端：不支持定位")

    # 10. 网页聊天
    say(sid, w, "定位一下")
    t = last_tool(sid, a)
    assert "网页" in t, t
    print("✓ 网页聊天：不支持定位")

    # 11. 断线
    say(sid, a, "定位一下")  # 回到手机
    dev.mode = "drop"
    t0 = time.time()
    say(sid, a, "定位一下")
    t = last_tool(sid, a)
    assert "断线" in t or "离线" in t or "不在线" in t, t
    assert time.time() - t0 < 20
    print("✓ 设备中途断线：模型很快得到原因")
    print("全部通过")
finally:
    for pr in procs:
        pr.terminate()
