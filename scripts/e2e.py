#!/usr/bin/env python3
"""端到端测试：本机起服务器、worker 与假大模型服务，走完初始化（含 TOTP）、供应商、注册、登录、对话、
worker 工具调用、只读档拒绝、纯聊天、画图、用量统计。

用法：scripts/e2e.py <二进制目录>
"""
import base64, hashlib, hmac, json, os, shutil, ssl, struct, subprocess, sys, tempfile, time, urllib.parse, urllib.request, http.cookiejar

BIN = sys.argv[1]
HERE = os.path.dirname(os.path.abspath(__file__))
PORT, LLM_PORT = 18543, 18999
BASE = f"https://127.0.0.1:{PORT}"
ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE  # 本机自签证书
jar = http.cookiejar.CookieJar()
opener = urllib.request.build_opener(urllib.request.HTTPSHandler(context=ctx), urllib.request.HTTPCookieProcessor(jar))


class ApiError(Exception):
    pass


def req(method, path, body=None, token=None, csrf=None):
    data = json.dumps(body).encode() if body is not None else None
    r = urllib.request.Request(BASE + path, data=data, method=method)
    r.add_header("content-type", "application/json")
    if token:
        r.add_header("authorization", "Bearer " + token)
    if csrf:
        r.add_header("x-limon-csrf", csrf)
    try:
        with opener.open(r, timeout=60) as resp:
            t = resp.read()
            return json.loads(t) if t else {}
    except urllib.error.HTTPError as e:
        raise ApiError(f"{method} {path} -> {e.code} {e.read().decode()}")


def totp(secret_b32):
    key = base64.b32decode(secret_b32 + "=" * (-len(secret_b32) % 8))
    t = int(time.time()) // 30
    h = hmac.new(key, struct.pack(">Q", t), hashlib.sha1).digest()
    o = h[-1] & 15
    return "%06d" % ((struct.unpack(">I", h[o:o + 4])[0] & 0x7FFFFFFF) % 1000000)


def wait_idle(sid, tok, secs=120):
    for _ in range(secs * 2):
        ss = req("GET", f"/api/sessions/{sid}", token=tok)
        if ss["status"] in ("idle", "error"):
            return ss
        time.sleep(0.5)
    raise SystemExit("会话一直没有结束")


tmp = tempfile.mkdtemp(prefix="limon-e2e-")
procs = []
try:
    procs.append(subprocess.Popen([sys.executable, f"{HERE}/fake_llm.py", str(LLM_PORT)]))
    procs.append(subprocess.Popen([f"{BIN}/limon-server", "--data-dir", f"{tmp}/srv", "--port", str(PORT), "--public-host", "127.0.0.1", "run"], stdout=open(f"{tmp}/srv.log", "w"), stderr=subprocess.STDOUT, env=dict(os.environ, LIMON_TEST_MEMORY_IDLE_SECS="3", LIMON_TEST_OPENCODE_MODELS=f"http://127.0.0.1:{LLM_PORT}/zen/go/v1/models")))
    for _ in range(100):
        try:
            req("GET", "/api/info")
            break
        except Exception:
            time.sleep(0.2)

    setup = open(f"{tmp}/srv/keys/setup.token").read().strip()
    try:
        req("POST", "/api/setup/admin", {"setup_token": "wrong", "username": "admin", "password": "admin-password-1"})
        raise SystemExit("错误的初始化令牌应当被拒绝")
    except ApiError:
        pass
    r = req("POST", "/api/setup/admin", {"setup_token": setup, "username": "admin", "password": "admin-password-1"})
    secret = r["secret"]
    r = req("POST", "/api/setup/totp", {"ticket": r["ticket"], "code": totp(secret)})
    csrf = r["csrf"]
    assert len(r["recovery_codes"]) == 10
    print("✓ 初始化管理员并绑定两步验证")
    try:
        req("POST", "/api/setup/admin", {"setup_token": setup, "username": "x2", "password": "admin-password-1"})
        raise SystemExit("初始化应当只能做一次")
    except ApiError:
        pass
    try:
        req("POST", "/api/admin/users", {"username": "bob", "password": "bob-password-1"}, csrf="bad")
        raise SystemExit("CSRF 不对应当被拒绝")
    except ApiError:
        pass
    print("✓ 初始化接口关闭、CSRF 校验生效")

    p = req("POST", "/api/admin/providers", {"name": "本机假模型", "kind": "volcengine", "api_key": "sk-test-not-real-0000", "base_url": f"http://127.0.0.1:{LLM_PORT}"}, csrf=csrf)
    pid = p["id"]
    assert not p.get("refresh_error"), p
    provs = req("GET", "/api/admin/providers", csrf=csrf)
    kinds = {m["model_id"]: m["kind"] for m in provs[0]["models"]}
    assert kinds == {"fake-chat": "chat", "fake-seedream": "image"}, kinds
    for mid in kinds:
        req("PUT", f"/api/admin/providers/{pid}/models/{mid}", {"model_id": mid, "enabled": True}, csrf=csrf)
    req("PUT", "/api/admin/settings", {"default_image_model": {"provider_id": pid, "model_id": "fake-seedream"}}, csrf=csrf)
    print("✓ 添加供应商、拉模型列表（识别出画图模型）、设默认画图模型")

    u = req("POST", "/api/admin/users", {"username": "alice", "password": "alice-password-1", "display_name": "Alice", "models": {"all": True, "list": []}}, csrf=csrf)
    en = req("POST", "/api/admin/enrollments", {"name": "测试机", "users": [u["id"]]}, csrf=csrf)
    os.makedirs(f"{tmp}/home", exist_ok=True)
    env = dict(os.environ, LIMON_WORKER_DATA=f"{tmp}/worker", HOME=f"{tmp}/home", USERPROFILE=f"{tmp}/home")
    out = subprocess.run([f"{BIN}/limon-worker", "join", en["code"]], env=env, capture_output=True, text=True)
    assert out.returncode == 0, out.stderr
    out2 = subprocess.run([f"{BIN}/limon-worker", "join", en["code"]], env=env, capture_output=True, text=True)
    assert out2.returncode != 0, "注册码应当只能用一次"
    print("✓ worker 用注册码加入（注册码只能用一次）")
    procs.append(subprocess.Popen([f"{BIN}/limon-worker", "run"], env=env, stdout=open(f"{tmp}/worker.log", "w"), stderr=subprocess.STDOUT))

    try:
        req("POST", "/api/auth/login", {"username": "alice", "password": "wrong-password"})
        raise SystemExit("错误密码应当登录失败")
    except ApiError:
        pass
    lr = req("POST", "/api/auth/login", {"username": "alice", "password": "alice-password-1", "device_name": "e2e", "platform": "test"})
    tok = lr["token"]
    assert lr["must_change_password"]
    try:
        req("GET", "/api/workers", token=tok)
        raise SystemExit("没改初始密码前不能用")
    except ApiError:
        pass
    req("POST", "/api/me/password", {"old_password": "alice-password-1", "new_password": "alice-password-2"}, token=tok)
    print("✓ 用户登录、强制修改初始密码")

    ws = []
    for _ in range(100):
        ws = req("GET", "/api/workers", token=tok)
        if ws and ws[0]["online"]:
            break
        time.sleep(0.2)
    assert ws and ws[0]["online"], ws
    wid = ws[0]["id"]
    print(f"✓ worker 在线：{ws[0]['name']}（{ws[0]['os']} {ws[0]['arch']}）")

    s = req("POST", "/api/sessions", {"model": {"provider_id": pid, "model_id": "fake-chat"}, "workers": [wid]}, token=tok)
    req("POST", f"/api/sessions/{s['id']}/messages", {"text": "在 worker 上执行 echo"}, token=tok)
    ss = wait_idle(s["id"], tok)
    msgs = req("GET", f"/api/sessions/{s['id']}/messages", token=tok)
    for m in msgs:
        print(f"   [{m['role']}] {m['text'][:100]!r} {[c['name'] for c in m.get('tool_calls', [])] or ''}")
    assert ss["status"] == "idle", ss
    tool = [m for m in msgs if m["role"] == "tool"]
    assert tool and "limon-e2e-42" in tool[0]["text"] and tool[0]["worker_id"] == wid, tool
    assert any("limon-e2e-42" in m["text"] for m in msgs if m["role"] == "assistant")
    assert ss["title"] == "测试会话", ss["title"]
    print("✓ 模型在 worker 上执行命令、拿到结果并回复，自动起标题")

    target = f"{tmp}/should-not-exist.txt"
    req("PATCH", f"/api/sessions/{s['id']}", {"permission": "readonly"}, token=tok)
    req("POST", f"/api/sessions/{s['id']}/messages", {"text": f"写文件 {target}"}, token=tok)
    wait_idle(s["id"], tok)
    assert not os.path.exists(target), "只读档位下文件被写了"
    msgs = req("GET", f"/api/sessions/{s['id']}/messages", token=tok)
    assert "只读" in [m for m in msgs if m["role"] == "tool"][-1]["text"]
    print("✓ 只读档位下写文件被拒绝")

    target2 = f"{tmp}/written.txt"
    req("PATCH", f"/api/sessions/{s['id']}", {"permission": "full"}, token=tok)
    req("POST", f"/api/sessions/{s['id']}/messages", {"text": f"写文件 {target2}"}, token=tok)
    wait_idle(s["id"], tok)
    assert open(target2).read() == "hi"
    print("✓ 完全信任档位下写文件成功")

    # ---------- 在对话里给 worker 添加 MCP（docs/spec.md 5.5） ----------
    mcp_script = f"{tmp}/home/e2e_mcp.py"
    open(mcp_script, "w").write(
        "import sys, json\n"
        "for line in sys.stdin:\n"
        "    m = json.loads(line)\n"
        "    if 'id' not in m:\n"
        "        continue\n"
        "    meth = m.get('method')\n"
        "    if meth == 'initialize':\n"
        "        r = {'protocolVersion': m['params']['protocolVersion'], 'capabilities': {'tools': {}}, 'serverInfo': {'name': 'e2e', 'version': '1'}}\n"
        "    elif meth == 'tools/list':\n"
        "        r = {'tools': [{'name': 'echo', 'description': '原样返回', 'inputSchema': {'type': 'object', 'properties': {'text': {'type': 'string'}}}}]}\n"
        "    elif meth == 'tools/call':\n"
        "        r = {'content': [{'type': 'text', 'text': 'limon-e2e-mcp:' + m['params']['arguments'].get('text', '')}]}\n"
        "    else:\n"
        "        r = {}\n"
        "    print(json.dumps({'jsonrpc': '2.0', 'id': m['id'], 'result': r}), flush=True)\n"
    )

    def wait_status(sid, want, secs=60):
        for _ in range(secs * 2):
            ss = req("GET", f"/api/sessions/{sid}", token=tok)
            if ss["status"] in want:
                return ss
            time.sleep(0.5)
        raise SystemExit(f"会话一直没有到 {want}")

    def tool_texts(sid):
        return [m["text"] for m in req("GET", f"/api/sessions/{sid}/messages", token=tok) if m["role"] == "tool"]

    add_text = f"接上MCP {sys.executable} {mcp_script}"
    req("PATCH", f"/api/sessions/{s['id']}", {"permission": "readonly"}, token=tok)
    req("POST", f"/api/sessions/{s['id']}/messages", {"text": add_text}, token=tok)
    wait_idle(s["id"], tok)
    assert "只读" in tool_texts(s["id"])[-1], tool_texts(s["id"])[-1]
    assert req("GET", f"/api/workers/{wid}/mcp", token=tok) == []
    req("PATCH", f"/api/sessions/{s['id']}", {"permission": "full"}, token=tok)
    req("POST", f"/api/sessions/{s['id']}/messages", {"text": add_text}, token=tok)
    c = wait_status(s["id"], ("waiting_confirm",))["pending_confirm"]
    d = {x["label"]: x["value"] for x in c["details"]}
    assert c["kind"] == "mcp" and "测试插件" in c["summary"], c
    assert d["命令"].endswith("e2e_mcp.py") and "secret-value" not in d["环境变量"] and d["调用时"].startswith("按会话"), d
    req("POST", f"/api/sessions/{s['id']}/confirm", {"confirm_id": c["id"], "approve": True}, token=tok)
    wait_idle(s["id"], tok)
    texts = tool_texts(s["id"])
    assert "已连上「测试插件」" in texts[-2] and "echo" in texts[-2], texts[-2:]
    assert texts[-1].startswith("limon-e2e-mcp:hi"), texts[-1]
    ms = req("GET", f"/api/workers/{wid}/mcp", token=tok)
    assert len(ms) == 1 and ms[0]["name"] == "测试插件" and ms[0]["status"]["state"] == "connected" and not ms[0]["trusted"], ms
    print("✓ 对话里给 worker 添加 stdio MCP：只读档拒绝、卡片确认、连上后同一轮调用它的工具")

    req("POST", f"/api/sessions/{s['id']}/messages", {"text": "列MCP"}, token=tok)
    wait_idle(s["id"], tok)
    assert "测试插件" in tool_texts(s["id"])[-1] and "已连上" in tool_texts(s["id"])[-1], tool_texts(s["id"])[-1]
    req("POST", f"/api/sessions/{s['id']}/messages", {"text": "停用MCP"}, token=tok)
    c = wait_status(s["id"], ("waiting_confirm",))["pending_confirm"]
    assert {x["label"]: x for x in c["details"]}["状态"]["old"] == "启用", c
    req("POST", f"/api/sessions/{s['id']}/confirm", {"confirm_id": c["id"], "approve": True}, token=tok)
    wait_idle(s["id"], tok)
    assert req("GET", f"/api/workers/{wid}/mcp", token=tok)[0]["enabled"] is False
    req("POST", f"/api/sessions/{s['id']}/messages", {"text": "删MCP"}, token=tok)
    c = wait_status(s["id"], ("waiting_confirm",))["pending_confirm"]
    req("POST", f"/api/sessions/{s['id']}/confirm", {"confirm_id": c["id"], "approve": True}, token=tok)
    wait_idle(s["id"], tok)
    assert req("GET", f"/api/workers/{wid}/mcp", token=tok) == []
    print("✓ 对话里查看、停用、删除 worker 的 MCP")

    s2 = req("POST", "/api/sessions", {"model": {"provider_id": pid, "model_id": "fake-chat"}}, token=tok)
    req("POST", f"/api/sessions/{s2['id']}/messages", {"text": "1+1 等于几"}, token=tok)
    wait_idle(s2["id"], tok)
    msgs = req("GET", f"/api/sessions/{s2['id']}/messages", token=tok)
    assert any(m["text"] == "2" for m in msgs if m["role"] == "assistant"), msgs
    print("✓ 不引用 worker 的纯聊天")

    req("POST", f"/api/sessions/{s2['id']}/messages", {"text": "画一只柠檬"}, token=tok)
    wait_idle(s2["id"], tok)
    msgs = req("GET", f"/api/sessions/{s2['id']}/messages", token=tok)
    imgs = [a for m in msgs if m["role"] == "tool" for a in m["attachments"]]
    assert imgs and imgs[0]["mime"] == "image/png", msgs
    s3 = req("POST", "/api/sessions", {"model": {"provider_id": pid, "model_id": "fake-seedream"}}, token=tok)
    req("POST", f"/api/sessions/{s3['id']}/messages", {"text": "一只柠檬"}, token=tok)
    wait_idle(s3["id"], tok)
    msgs = req("GET", f"/api/sessions/{s3['id']}/messages", token=tok)
    assert any(m["attachments"] for m in msgs if m["role"] == "assistant"), msgs
    print("✓ 画图：聊天中调用画图工具、直接选画图模型")

    # ---------- 智能体、Skills、记忆、文件引用、附件转发（docs/platform.md） ----------
    ag = req("POST", "/api/agents", {"name": "翻译官", "prompt": "你是翻译官，只做中英互译。", "capabilities": {"computer": False, "web": False, "draw": False, "memory": True}}, token=tok)
    s4 = req("POST", "/api/sessions", {"model": {"provider_id": pid, "model_id": "fake-chat"}, "agent_id": ag["id"], "workers": [wid]}, token=tok)
    assert s4["agent_id"] == ag["id"] and s4["workers"] == [], s4
    req("POST", f"/api/sessions/{s4['id']}/messages", {"text": "你的角色是什么"}, token=tok)
    wait_idle(s4["id"], tok)
    assert any(m["text"] == "ROLE:翻译官" for m in req("GET", f"/api/sessions/{s4['id']}/messages", token=tok))
    print("✓ 个人智能体：提示词生效，关闭操作电脑后不引用 worker")

    sk = req("POST", "/api/skills", {"name": "demo", "description": "演示用的技能", "body": "第一步：问候。"}, token=tok)
    s5 = req("POST", "/api/sessions", {"model": {"provider_id": pid, "model_id": "fake-chat"}}, token=tok)
    req("POST", f"/api/sessions/{s5['id']}/messages", {"text": "/demo 开始"}, token=tok)
    wait_idle(s5["id"], tok)
    req("POST", f"/api/sessions/{s5['id']}/messages", {"text": "用技能处理"}, token=tok)
    wait_idle(s5["id"], tok)
    texts = [m["text"] for m in req("GET", f"/api/sessions/{s5['id']}/messages", token=tok) if m["role"] == "assistant"]
    assert "SKILL-INVOKED" in texts and any(t.startswith("SKILL-LOADED") for t in texts), texts
    req("PUT", f"/api/skills/{sk['id']}/enabled", {"enabled": False}, token=tok)
    assert not req("GET", "/api/skills", token=tok)[0]["enabled"]
    print("✓ Skills：/名字 调用、模型 use_skill 按需加载、停用")

    req("POST", f"/api/sessions/{s5['id']}/messages", {"text": "记住：我喜欢简短回答"}, token=tok)
    wait_idle(s5["id"], tok)
    mems = req("GET", "/api/memories", token=tok)
    assert mems and mems[0]["title"] == "喜欢简短回答" and mems[0]["source"] == "model", mems
    notices = [m["text"] for m in req("GET", f"/api/sessions/{s5['id']}/messages", token=tok) if m["role"] == "notice"]
    assert "已记住：喜欢简短回答" in notices, notices
    s6 = req("POST", "/api/sessions", {"model": {"provider_id": pid, "model_id": "fake-chat"}}, token=tok)
    req("POST", f"/api/sessions/{s6['id']}/messages", {"text": "记忆里有什么"}, token=tok)
    wait_idle(s6["id"], tok)
    assert any(m["text"] == "MEM:有" for m in req("GET", f"/api/sessions/{s6['id']}/messages", token=tok))
    s7 = req("POST", "/api/sessions", {"model": {"provider_id": pid, "model_id": "fake-chat"}, "use_memory": False, "contribute_memory": False}, token=tok)
    req("POST", f"/api/sessions/{s7['id']}/messages", {"text": "记忆里有什么"}, token=tok)
    wait_idle(s7["id"], tok)
    assert any(m["text"] == "MEM:无" for m in req("GET", f"/api/sessions/{s7['id']}/messages", token=tok))
    m2 = req("PUT", f"/api/memories/{mems[0]['id']}", {"pinned": True}, token=tok)
    assert m2["pinned"]
    req("DELETE", f"/api/memories/{mems[0]['id']}", token=tok)
    assert req("GET", "/api/memories", token=tok) == []
    print("✓ 记忆：模型记住、新会话读到索引、无痕会话读不到、置顶与删除")

    fs = req("GET", f"/api/workers/{wid}/fs", token=tok)
    assert fs["path"] == "" and any(e["is_drive"] for e in fs["entries"]), fs
    os.makedirs(f"{tmp}/home/docs", exist_ok=True)
    open(f"{tmp}/home/docs/a.txt", "w").write("hello")
    fs2 = req("GET", f"/api/workers/{wid}/fs?path={urllib.parse.quote(tmp + '/home/docs')}", token=tok)
    assert [e["name"] for e in fs2["entries"]] == ["a.txt"], fs2
    req("POST", f"/api/sessions/{s6['id']}/messages", {"text": "看看这个文件", "refs": [{"worker_id": wid, "path": f"{tmp}/home/docs/a.txt"}]}, token=tok)
    wait_idle(s6["id"], tok)
    assert any(m["text"] == "REF-OK" for m in req("GET", f"/api/sessions/{s6['id']}/messages", token=tok))
    print("✓ 浏览 worker 的驱动器与目录、引用 worker 上的文件")

    boundary = "----limon"
    png = bytes.fromhex("89504e470d0a1a0a0000000d4948445200000001000000010806000000" "1f15c4890000000d49444154789c6360f8cf00000301010018dd8db40000000049454e44ae426082")
    body = (f"--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"pic.png\"\r\nContent-Type: image/png\r\n\r\n").encode() + png + f"\r\n--{boundary}--\r\n".encode()
    r = urllib.request.Request(BASE + "/api/attachments", data=body, method="POST")
    r.add_header("content-type", f"multipart/form-data; boundary={boundary}")
    r.add_header("authorization", "Bearer " + tok)
    att = json.loads(opener.open(r, timeout=60).read())
    req("POST", f"/api/sessions/{s6['id']}/messages", {"text": "把图片打印出来", "attachments": [att["id"]], "deliver_worker": wid}, token=tok)
    wait_idle(s6["id"], tok)
    msgs = req("GET", f"/api/sessions/{s6['id']}/messages", token=tok)
    user_msg = [m for m in msgs if m["role"] == "user"][-1]
    d = user_msg["delivered"][0]
    assert d["ok"] and d["path"].endswith("pic.png") and open(d["path"], "rb").read() == png, user_msg
    assert any(m["text"] == "DELIVER-OK" for m in msgs)
    print(f"✓ 附件（图片）原样转发到 worker：{d['path']}")

    s8 = req("POST", "/api/sessions", {"model": {"provider_id": pid, "model_id": "fake-chat"}}, token=tok)
    req("POST", f"/api/sessions/{s8['id']}/messages", {"text": "顺便说一下，我住在杭州"}, token=tok)
    wait_idle(s8["id"], tok)
    found = None
    for _ in range(40):
        found = [m for m in req("GET", "/api/memories", token=tok) if m["title"] == "住在杭州"]
        if found:
            break
        time.sleep(0.5)
    assert found and found[0]["source"] == "background", found
    print("✓ 后台整理：会话闲置后自动抽取记忆")

    usage = req("GET", "/api/admin/usage?group=user", csrf=csrf)
    assert usage and usage[0]["prompt"] > 0, usage
    audit = req("GET", "/api/admin/audit", csrf=csrf)
    assert any(a["action"] == "worker_enroll" for a in audit)
    print("✓ 用量统计与审计日志")

    # ---------- 交互组件 show_ui（docs/ui-components.md） ----------
    su = req("POST", "/api/sessions", {"model": {"provider_id": pid, "model_id": "fake-chat"}}, token=tok)
    req("POST", f"/api/sessions/{su['id']}/messages", {"text": "帮我选个时间"}, token=tok)
    wait_idle(su["id"], tok)
    msgs = req("GET", f"/api/sessions/{su['id']}/messages", token=tok)
    comp = [m for m in msgs if m["role"] == "tool" and m.get("ui")]
    assert comp and comp[0]["ui"]["interactive"] and comp[0]["ui"]["component"]["type"] == "choice", msgs
    assert msgs[-1]["role"] == "tool", "交互组件显示后这一轮应当结束，等用户作答"
    uid_ = comp[0]["ui"]["id"]
    try:
        req("POST", f"/api/sessions/{su['id']}/ui/{uid_}/answer", {"value": {"selected": ["fri"]}}, token=tok)
        raise SystemExit("不存在的选项应当被拒绝")
    except ApiError:
        pass
    um = req("POST", f"/api/sessions/{su['id']}/ui/{uid_}/answer", {"value": {"selected": ["wed"]}}, token=tok)
    assert um["text"] == "选了：周三下午" and um["ui_answer"]["ui_id"] == uid_, um
    try:
        req("POST", f"/api/sessions/{su['id']}/ui/{uid_}/answer", {"value": {"selected": ["thu"]}}, token=tok)
        raise SystemExit("同一个组件不能作答两次")
    except ApiError:
        pass
    wait_idle(su["id"], tok)
    msgs = req("GET", f"/api/sessions/{su['id']}/messages", token=tok)
    comp = [m for m in msgs if m["role"] == "tool" and m.get("ui")][0]
    assert comp["ui"]["answer"] == {"selected": ["wed"], "other": ""} and comp["ui"]["answer_text"] == "选了：周三下午", comp
    assert any(m["role"] == "assistant" and m["text"].startswith("UI-ANSWER:") and '"wed"' in m["text"] for m in msgs), msgs
    print("✓ 交互组件：显示选择题后结束这一轮、作答校验、只能作答一次、作答作为用户消息交给模型")

    req("POST", f"/api/sessions/{su['id']}/messages", {"text": "进度演示"}, token=tok)
    wait_idle(su["id"], tok)
    req("POST", f"/api/sessions/{su['id']}/messages", {"text": "进度推进"}, token=tok)
    wait_idle(su["id"], tok)
    msgs = req("GET", f"/api/sessions/{su['id']}/messages", token=tok)
    steps = [m for m in msgs if m["role"] == "tool" and m.get("ui") and m["ui"]["component"]["type"] == "steps"]
    assert len(steps) == 1 and steps[0]["ui"]["component"]["steps"][0]["status"] == "done", steps
    assert any(m["role"] == "tool" and m["tool_name"] == "show_ui" and not m.get("ui") and "已更新" in m["text"] for m in msgs)
    req("POST", f"/api/sessions/{su['id']}/messages", {"text": "坏组件"}, token=tok)
    wait_idle(su["id"], tok)
    msgs = req("GET", f"/api/sessions/{su['id']}/messages", token=tok)
    bad = [m for m in msgs if m["role"] == "tool" and "组件不合格" in m["text"]]
    assert bad and not bad[0]["ok"] and "一一对应" in bad[0]["text"], msgs[-3:]
    print("✓ 交互组件：同一 key 原地更新、不合格的组件把原因退回给模型")

    # ---------- 思考等级（会话级，只发模型支持的档位） ----------
    op = req("POST", "/api/admin/providers", {"name": "假 OpenCode", "kind": "opencode_go", "api_key": "sk-test-not-real-0001"}, csrf=csrf)
    assert not op.get("refresh_error"), op
    for mid in ("fake-think", "fake-fixed"):
        req("PUT", f"/api/admin/providers/{op['id']}/models/{mid}", {"model_id": mid, "enabled": True}, csrf=csrf)
    ms = {m["model_id"]: m for m in req("GET", "/api/models", token=tok)}
    assert ms["fake-think"]["efforts"] == ["low", "high", "max"] and ms["fake-think"]["reasoning"], ms["fake-think"]
    assert ms["fake-fixed"]["efforts"] == [] and ms["fake-chat"]["efforts"] == [], ms
    think = {"provider_id": op["id"], "model_id": "fake-think"}

    def effort_reply(sid):
        req("POST", f"/api/sessions/{sid}/messages", {"text": "思考等级"}, token=tok)
        wait_idle(sid, tok)
        last = [m for m in req("GET", f"/api/sessions/{sid}/messages", token=tok) if m["role"] == "assistant"][-1]
        assert last["text"].startswith("EFFORT:"), last
        return json.loads(last["text"][len("EFFORT:"):])

    se = req("POST", "/api/sessions", {"model": think}, token=tok)
    assert se["reasoning_effort"] == "", se
    assert effort_reply(se["id"]) == {}, "默认档不应当发推理参数"
    try:
        req("PATCH", f"/api/sessions/{se['id']}", {"reasoning_effort": "medium"}, token=tok)
        raise SystemExit("模型不支持的档位应当被拒绝")
    except ApiError:
        pass
    se = req("PATCH", f"/api/sessions/{se['id']}", {"reasoning_effort": "low"}, token=tok)
    assert se["reasoning_effort"] == "low", se
    assert effort_reply(se["id"]) == {"reasoning_effort": "low"}
    se = req("PATCH", f"/api/sessions/{se['id']}", {"reasoning_effort": "max"}, token=tok)
    assert effort_reply(se["id"]) == {"reasoning_effort": "max"}
    se = req("PATCH", f"/api/sessions/{se['id']}", {"model": {"provider_id": op["id"], "model_id": "fake-fixed"}}, token=tok)
    assert se["reasoning_effort"] == "", "换成不能调档的模型后应当回到模型默认"
    assert effort_reply(se["id"]) == {}
    se2 = req("POST", "/api/sessions", {"model": think, "reasoning_effort": "high"}, token=tok)
    assert se2["reasoning_effort"] == "high" and effort_reply(se2["id"]) == {"reasoning_effort": "high"}
    se2 = req("PATCH", f"/api/sessions/{se2['id']}", {"reasoning_effort": ""}, token=tok)
    assert se2["reasoning_effort"] == "" and effort_reply(se2["id"]) == {}
    print("✓ 思考等级：模型列表读出档位、会话设置校验、请求带 reasoning_effort、换模型不支持时回到默认")

    # ---------- 网页聊天：Cookie 登录 + CSRF + 同源 WebSocket ----------
    wjar = http.cookiejar.CookieJar()
    wop = urllib.request.build_opener(urllib.request.HTTPSHandler(context=ctx), urllib.request.HTTPCookieProcessor(wjar))
    def wreq(method, path, body=None, csrf_v=None, headers=None):
        r = urllib.request.Request(BASE + path, data=json.dumps(body).encode() if body is not None else None, method=method)
        r.add_header("content-type", "application/json")
        for k, v in (headers or {}).items():
            r.add_header(k, v)
        if csrf_v:
            r.add_header("x-limon-csrf", csrf_v)
        try:
            with wop.open(r, timeout=30) as resp:
                return resp.status, {k.lower(): v for k, v in resp.headers.items()}, json.loads(resp.read() or b"{}")
        except urllib.error.HTTPError as e:
            return e.code, {k.lower(): v for k, v in e.headers.items()}, json.loads(e.read() or b"{}")
    code, hdr, body = wreq("POST", "/api/auth/login", {"username": "alice", "password": "alice-password-2", "device_name": "浏览器", "platform": "web"}, headers={"X-Limon-Web": "1"})
    assert code == 200 and "token" not in body and body.get("csrf"), body
    sc = hdr.get("set-cookie", "")
    assert "limon_web=lmn_" in sc and "HttpOnly" in sc and "Secure" in sc and "SameSite=Strict" in sc, (sc, hdr)
    wcsrf = body["csrf"]
    code, _, me = wreq("GET", "/api/me")
    assert code == 200 and me["csrf"] == wcsrf and me["user"]["username"] == "alice", me
    code, _, _ = wreq("POST", "/api/sessions", {"model": {"provider_id": pid, "model_id": "fake-chat"}})
    assert code == 403, "Cookie 登录的写请求没带 CSRF 应当被拒绝"
    code, _, ws_s = wreq("POST", "/api/sessions", {"model": {"provider_id": pid, "model_id": "fake-chat"}}, csrf_v=wcsrf)
    assert code == 200 and ws_s["id"], ws_s
    import socket
    def ws_status(origin):
        cookie = "; ".join(f"{c.name}={c.value}" for c in wjar)
        raw = socket.create_connection(("127.0.0.1", PORT), timeout=10)
        s2 = ctx.wrap_socket(raw, server_hostname="127.0.0.1")
        hs = f"GET /api/ws HTTP/1.1\r\nHost: 127.0.0.1:{PORT}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nCookie: {cookie}\r\n" + (f"Origin: {origin}\r\n" if origin else "") + "\r\n"
        s2.sendall(hs.encode())
        line = s2.recv(200).decode(errors="replace").split("\r\n")[0]
        s2.close()
        return line
    assert " 101 " in ws_status(f"https://127.0.0.1:{PORT}"), "同源网页应当能用 Cookie 连 WebSocket"
    assert " 401 " in ws_status("https://evil.example"), "跨站的 WebSocket 应当被拒绝"
    assert " 401 " in ws_status(None), "没有 Origin 时不能只凭 Cookie 连 WebSocket"
    # HTTP/2 下浏览器会把 Cookie 拆成多条请求头：管理后台与聊天同时登录时，两边都要认得
    import http.client
    def two_cookie_headers(path, first, second):
        c = http.client.HTTPSConnection("127.0.0.1", PORT, context=ctx, timeout=10)
        c.putrequest("GET", path)
        c.putheader("Cookie", first)
        c.putheader("Cookie", second)
        c.endheaders()
        st_ = c.getresponse().status
        c.close()
        return st_
    wtok = next(c.value for c in wjar if c.name == "limon_web")
    atok = next(c.value for c in jar if c.name == "limon_admin")
    assert two_cookie_headers("/api/me", f"limon_admin={atok}", f"limon_web={wtok}") == 200, "聊天的 Cookie 在第二条请求头里也要认得"
    assert two_cookie_headers("/api/admin/me", f"limon_web={wtok}", f"limon_admin={atok}") == 200, "后台的 Cookie 在第二条请求头里也要认得"
    code, hdr, _ = wreq("POST", "/api/auth/logout", {}, csrf_v=wcsrf)
    assert code == 200 and "Max-Age=0" in hdr.get("set-cookie", ""), hdr
    code, _, _ = wreq("GET", "/api/me")
    assert code == 401, "退出后 Cookie 应当失效"
    print("✓ 网页聊天：Cookie 登录、CSRF、同源 WebSocket、退出")

    req("PUT", "/api/admin/settings", {"retention": {"mode": "count", "count": 1, "days": 365, "size_gb": 5}}, csrf=csrf)
    print("✓ 设置存储时长（每人最多 1 个会话）")
    print("全部通过")
finally:
    for p in procs:
        p.terminate()
    for p in procs:
        try:
            p.wait(5)
        except Exception:
            p.kill()
    if os.environ.get("KEEP"):
        print("数据留在", tmp)
    else:
        shutil.rmtree(tmp, ignore_errors=True)
