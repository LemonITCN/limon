#!/usr/bin/env python3
"""真实模型测试：本机起服务器与 worker，接 OpenCode Go，走一遍对话、worker 工具、标题、记忆、Skills、智能体、
文件引用、附件理解。Key 从文件读，不打印、不落盘到测试目录以外。

用法：scripts/real-model-test.py <二进制目录> <Key 文件> [模型 ID ...]
不传模型时自动挑一个支持的；传多个就逐个测。
"""
import base64, hashlib, hmac, json, os, ssl, struct, subprocess, sys, tempfile, time, urllib.request, http.cookiejar, shutil

BIN, KEY_FILE = sys.argv[1], sys.argv[2]
WANT = sys.argv[3:]
PORT = 18577
BASE = f"https://127.0.0.1:{PORT}"
ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE
opener = urllib.request.build_opener(urllib.request.HTTPSHandler(context=ctx), urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
fails = []


def req(method, path, body=None, token=None, csrf=None, timeout=120):
    r = urllib.request.Request(BASE + path, data=json.dumps(body).encode() if body is not None else None, method=method)
    r.add_header("content-type", "application/json")
    if token:
        r.add_header("authorization", "Bearer " + token)
    if csrf:
        r.add_header("x-limon-csrf", csrf)
    try:
        with opener.open(r, timeout=timeout) as resp:
            t = resp.read()
            return json.loads(t) if t else {}
    except urllib.error.HTTPError as e:
        raise SystemExit(f"{method} {path} -> {e.code} {e.read().decode()}")


def totp(s):
    key = base64.b32decode(s + "=" * (-len(s) % 8))
    h = hmac.new(key, struct.pack(">Q", int(time.time()) // 30), hashlib.sha1).digest()
    o = h[-1] & 15
    return "%06d" % ((struct.unpack(">I", h[o:o + 4])[0] & 0x7FFFFFFF) % 1000000)


def ask(sid, tok, text, secs=300, **extra):
    req("POST", f"/api/sessions/{sid}/messages", dict(text=text, **extra), token=tok)
    t0 = time.time()
    while time.time() - t0 < secs:
        ss = req("GET", f"/api/sessions/{sid}", token=tok)
        if ss.get("pending_confirm"):
            print("   （有待确认的操作，自动拒绝）")
            req("POST", f"/api/sessions/{sid}/confirm", {"confirm_id": ss["pending_confirm"]["id"], "approve": False}, token=tok)
        if ss["status"] in ("idle", "error"):
            break
        time.sleep(1)
    msgs = req("GET", f"/api/sessions/{sid}/messages?limit=200", token=tok)
    seen = [m for m in msgs if m["seq"] > ask.last.get(sid, 0)]
    if msgs:
        ask.last[sid] = msgs[-1]["seq"]
    for m in seen:
        calls = [c["name"] for c in m.get("tool_calls") or []]
        print(f"   [{m['role']}] {m['text'][:160]!r}{' ' + str(calls) if calls else ''}")
    return ss, seen


ask.last = {}


def check(ok, name):
    print(("✓ " if ok else "✗ ") + name)
    if not ok:
        fails.append(name)


def reply(seen):
    return "\n".join(m["text"] for m in seen if m["role"] == "assistant")


key = open(KEY_FILE).read().strip()
tmp = tempfile.mkdtemp(prefix="limon-real-")
procs = []
try:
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
    p = req("POST", "/api/admin/providers", {"name": "OpenCode Go", "kind": "opencode_go", "api_key": key}, csrf=csrf)
    pid = p["id"]
    del key
    check(not p.get("refresh_error"), f"OpenCode Go 拉模型列表 {p.get('refresh_error') or ''}")
    models = req("GET", "/api/admin/providers", csrf=csrf)[0]["models"]
    print("   模型：" + "，".join(f"{m['model_id']}{'' if m.get('supported', True) else '(不支持)'}" for m in models))
    chosen = WANT or [next(m["model_id"] for m in models if m.get("supported", True) and m["kind"] == "chat")]
    for mid in chosen:
        req("PUT", f"/api/admin/providers/{pid}/models/{mid}", {"model_id": mid, "enabled": True}, csrf=csrf)

    u = req("POST", "/api/admin/users", {"username": "alice", "password": "alice-password-1", "models": {"all": True, "list": []}}, csrf=csrf)
    en = req("POST", "/api/admin/enrollments", {"name": "测试机", "users": [u["id"]]}, csrf=csrf)
    home = f"{tmp}/home"
    os.makedirs(f"{home}/docs")
    open(f"{home}/docs/notes.txt", "w").write("会议纪要\n暗号是 PINEAPPLE-3141。\n下次会议：周五下午三点。\n")
    env = dict(os.environ, LIMON_WORKER_DATA=f"{tmp}/worker", HOME=home, USERPROFILE=home)
    assert subprocess.run([f"{BIN}/limon-worker", "join", en["code"]], env=env, capture_output=True).returncode == 0
    procs.append(subprocess.Popen([f"{BIN}/limon-worker", "run"], env=env, stdout=open(f"{tmp}/worker.log", "w"), stderr=subprocess.STDOUT))
    tok = req("POST", "/api/auth/login", {"username": "alice", "password": "alice-password-1", "device_name": "real", "platform": "test"})["token"]
    req("POST", "/api/me/password", {"old_password": "alice-password-1", "new_password": "alice-password-2"}, token=tok)
    for _ in range(100):
        ws = req("GET", "/api/workers", token=tok)
        if ws and ws[0]["online"]:
            break
        time.sleep(0.2)
    wid = ws[0]["id"]

    for mid in chosen:
        print(f"\n===== 模型 {mid} =====")
        model = {"provider_id": pid, "model_id": mid}

        s = req("POST", "/api/sessions", {"model": model}, token=tok)
        ss, seen = ask(s["id"], tok, "1+1 等于几？只回答一个数字。")
        check(ss["status"] == "idle" and "2" in reply(seen), "纯聊天")

        s = req("POST", "/api/sessions", {"model": model, "workers": [wid]}, token=tok)
        ss, seen = ask(s["id"], tok, "在我引用的电脑上运行命令 `echo limon-real-7788`，告诉我输出。")
        tool = [m for m in seen if m["role"] == "tool"]
        check(any("limon-real-7788" in m["text"] for m in tool) and "limon-real-7788" in reply(seen), "worker 执行命令并回复结果")
        ss, seen = ask(s["id"], tok, "列一下这台电脑主目录下 docs 文件夹里有什么文件。")
        check("notes.txt" in reply(seen), "worker 列目录")
        time.sleep(3)
        title = req("GET", f"/api/sessions/{s['id']}", token=tok)["title"]
        check(bool(title) and title != "新会话", f"自动标题：{title}")

        s = req("POST", "/api/sessions", {"model": model, "workers": [wid]}, token=tok)
        ss, seen = ask(s["id"], tok, "看一下我引用的这个文件，暗号是什么？", refs=[{"worker_id": wid, "path": f"{home}/docs/notes.txt"}])
        check("PINEAPPLE-3141" in reply(seen), "引用 worker 上的文件")

        boundary = "----limon"
        body = (f"--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"plan.txt\"\r\nContent-Type: text/plain\r\n\r\n").encode() + "项目代号：青柠计划\n预算：42 万元\n".encode() + f"\r\n--{boundary}--\r\n".encode()
        r = urllib.request.Request(BASE + "/api/attachments", data=body, method="POST")
        r.add_header("content-type", f"multipart/form-data; boundary={boundary}")
        r.add_header("authorization", "Bearer " + tok)
        att = json.loads(opener.open(r, timeout=60).read())
        s = req("POST", "/api/sessions", {"model": model}, token=tok)
        ss, seen = ask(s["id"], tok, "附件里的预算是多少？", attachments=[att["id"]])
        check("42" in reply(seen), "上传的附件")

        s = req("POST", "/api/sessions", {"model": model}, token=tok)
        ss, seen = ask(s["id"], tok, "请记住：我最喜欢的水果是山竹。")
        mems = req("GET", "/api/memories", token=tok)
        check(any("山竹" in m["title"] + m["content"] for m in mems), "对话中记忆：记住")
        s = req("POST", "/api/sessions", {"model": model}, token=tok)
        ss, seen = ask(s["id"], tok, "我最喜欢的水果是什么？")
        check("山竹" in reply(seen), "新会话用上记忆")
        for m in mems:
            req("DELETE", f"/api/memories/{m['id']}", token=tok)

        name = "greet-" + mid.replace(".", "-").replace("/", "-")[:40].lower()
        req("POST", "/api/skills", {"name": name, "description": "用户要打招呼时使用", "body": "回复的第一行必须是 LEMON-SKILL-OK，然后再正常回复。"}, token=tok)
        s = req("POST", "/api/sessions", {"model": model}, token=tok)
        ss, seen = ask(s["id"], tok, f"/{name} 你好")
        check("LEMON-SKILL-OK" in reply(seen), "/名字 调用 Skill")

        ag = req("POST", "/api/agents", {"name": "海盗", "prompt": "你是一个海盗。每句回答都必须以「啊哈！」开头。", "capabilities": {"computer": False, "web": False, "draw": False, "memory": False}}, token=tok)
        s = req("POST", "/api/sessions", {"model": model, "agent_id": ag["id"]}, token=tok)
        ss, seen = ask(s["id"], tok, "今天天气怎么样？")
        check("啊哈" in reply(seen), "智能体提示词生效")
        # 交互组件
        s = req("POST", "/api/sessions", {"model": model}, token=tok)
        ss, seen = ask(s["id"], tok, "下周要和客户开个会，周二上午、周三下午、周四上午都可以，你让我选一个。")
        comp = [m for m in seen if m["role"] == "tool" and m.get("ui")]
        ok = bool(comp) and comp[0]["ui"]["interactive"]
        check(ok, f"主动用交互组件让用户选（{comp[0]['ui']['component'].get('type') if comp else '没有用组件'}）")
        if ok:
            c = comp[0]["ui"]["component"]
            value = {"selected": [c["options"][1]["value"]]} if c["type"] == "choice" else None
            if value:
                req("POST", f"/api/sessions/{s['id']}/ui/{comp[0]['ui']['id']}/answer", {"value": value}, token=tok)
                ss, seen = ask(s["id"], tok, None) if False else (None, None)
                t0 = time.time()
                while time.time() - t0 < 300 and req("GET", f"/api/sessions/{s['id']}", token=tok)["status"] not in ("idle", "error"):
                    time.sleep(1)
                msgs = req("GET", f"/api/sessions/{s['id']}/messages?limit=200", token=tok)
                last = [m for m in msgs if m["role"] == "assistant" and m["text"]]
                label = c["options"][1]["label"]
                print(f"   作答后回复：{(last[-1]['text'] if last else '')[:160]!r}")
                if not last:
                    for m in msgs[-6:]:
                        print(f"   [{m['role']}] {m['text'][:200]!r} {[c['name'] for c in m.get('tool_calls') or []]}")
                    print("   会话状态：", req("GET", f"/api/sessions/{s['id']}", token=tok).get("status"))
                check(bool(last) and any(w in last[-1]["text"] for w in [label[:2], label[-2:]]), f"作答「{label}」后模型接着往下做")
        s = req("POST", "/api/sessions", {"model": model}, token=tok)
        ss, seen = ask(s["id"], tok, "用图表对比一下：北京 2189 万、上海 2487 万、广州 1882 万、深圳 1779 万（常住人口）。")
        comp = [m for m in seen if m["role"] == "tool" and m.get("ui")]
        bad = [m for m in seen if m["role"] == "tool" and "组件不合格" in m["text"]]
        check(any(m["ui"]["component"]["type"] in ("chart", "table") for m in comp), f"数据对比用图表或表格（{[m['ui']['component']['type'] for m in comp]}，退回 {len(bad)} 次）")
        u = req("GET", "/api/admin/usage", csrf=csrf)
        print(f"   用量：{json.dumps(u, ensure_ascii=False)[:300]}")
finally:
    for p in procs:
        p.terminate()
    for p in procs:
        try:
            p.wait(5)
        except Exception:
            p.kill()
    errs = [l for l in open(f"{tmp}/srv.log", errors="replace") if " ERROR " in l or " WARN " in l]
    if errs:
        print("\n服务器日志里的警告与错误：")
        print("".join(errs[-30:]))
    shutil.rmtree(tmp, ignore_errors=True)

print(f"\n{'全部通过' if not fails else '失败：' + '，'.join(fails)}")
sys.exit(1 if fails else 0)
