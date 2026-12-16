#!/usr/bin/env python3
"""端到端测试：在聊天里建和管定时任务（docs/spec.md 8.1–8.3）。

- 聊天里 task_create 弹确认卡片（逐项列出设置），拒绝不写入、确认才建成，管理会话记成这个会话；
- task_update 的卡片标出改前改后；
- task_run 执行：执行会话有本任务的笔记与数据工具、没有管理工具，写的数据跨次保留；
- 执行结果作为卡片发回管理会话，模型在下一轮能看到；
- 管理会话删掉后照常执行，不报错，记录被清掉；
- task_delete 连同数据一起删；
- 新建的任务默认沿用同一个会话：每次执行接着上次的会话，会话删了下次新建一个再沿用；
  改过的任务设置下次执行就生效；从「每次新开」改成「沿用」时接着最近一次的会话并去掉标题里的时间。

用法：scripts/e2e_tasks.py <二进制目录>
"""
import os, subprocess, sys, tempfile, time

sys.argv = [sys.argv[0], sys.argv[1] if len(sys.argv) > 1 else "target/debug"]
HERE = os.path.dirname(os.path.abspath(__file__))
src = open(f"{HERE}/e2e.py").read()
g = {"__name__": "e2e_base", "__file__": f"{HERE}/e2e.py"}
exec(compile(src.split("\ntmp = tempfile.mkdtemp", 1)[0], f"{HERE}/e2e.py", "exec"), g)
req, totp, BIN, PORT, LLM_PORT = g["req"], g["totp"], g["BIN"], g["PORT"], g["LLM_PORT"]


def wait(sid, tok, want=("idle", "error"), secs=60):
    for _ in range(secs * 4):
        s = req("GET", f"/api/sessions/{sid}", token=tok)
        if s["status"] in want:
            return s
        time.sleep(0.25)
    raise SystemExit(f"会话一直没有到 {want}：{s['status']}")


def say(sid, tok, text, want=("idle", "error")):
    req("POST", f"/api/sessions/{sid}/messages", {"text": text}, token=tok)
    time.sleep(0.3)
    return wait(sid, tok, want)


def messages(sid, tok):
    r = req("GET", f"/api/sessions/{sid}/messages?limit=200", token=tok)
    return r["messages"] if isinstance(r, dict) else r


def last_text(sid, tok):
    return [m for m in messages(sid, tok) if m["role"] == "assistant" and m.get("text")][-1]["text"]


def wait_run(task_id, tok, n, secs=60):
    for _ in range(secs * 4):
        runs = req("GET", f"/api/tasks/{task_id}/runs", token=tok)
        done = [r for r in runs if r["status"] != "running"]
        if len(done) >= n:
            return runs
        time.sleep(0.25)
    raise SystemExit("任务一直没执行完")


tmp = tempfile.mkdtemp(prefix="limon-e2e-tasks-")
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

    sid = req("POST", "/api/sessions", {"model": model, "permission": "confirm"}, token=a)["id"]
    tools = say(sid, a, "列工具")
    names = last_text(sid, a)
    for t in ("task_create", "task_update", "task_delete", "task_run", "task_list", "task_data_put", "task_data_query", "task_data_delete", "skill_create", "skill_update", "skill_delete", "skill_file_write"):
        assert t in names, f"普通会话要有 {t}：{names}"
    print("✓ 普通会话有定时任务和 Skill 管理工具")

    # 新建：先拒绝
    s = say(sid, a, "建任务测试", want=("waiting_confirm",))
    c = s["pending_confirm"]
    assert c["kind"] == "task" and "每日追剧" in c["summary"], c
    labels = {d["label"]: d["value"] for d in c["details"]}
    assert labels["计划"] == "每天 09:00" and labels["档位"] == "危险操作要确认" and "影视库" in labels["要求"], labels
    req("POST", f"/api/sessions/{sid}/confirm", {"confirm_id": c["id"], "approve": False}, token=a)
    wait(sid, a)
    assert req("GET", "/api/tasks", token=a) == [], "拒绝后不能建成"
    print("✓ 新建弹卡片逐项列出设置，拒绝了不写入")

    s = say(sid, a, "建任务测试", want=("waiting_confirm",))
    req("POST", f"/api/sessions/{sid}/confirm", {"confirm_id": s["pending_confirm"]["id"], "approve": True}, token=a)
    wait(sid, a)
    tasks = req("GET", "/api/tasks", token=a)
    assert len(tasks) == 1 and tasks[0]["name"] == "每日追剧" and tasks[0]["origin_session_id"] == sid, tasks
    assert tasks[0]["permission"] == "confirm" and tasks[0]["model"] == model, tasks[0]
    tid = tasks[0]["id"]
    assert req("GET", f"/api/tasks/{tid}/runs", token=a) == [], "新建后不能自动试跑"
    assert tasks[0]["reuse_session"] is True, "聊天里新建的任务默认沿用同一个会话"
    print("✓ 确认后建成，模型和档位沿用会话，管理会话是这个会话，没有自动试跑")

    # 修改：卡片标出改前改后
    s = say(sid, a, "改任务测试", want=("waiting_confirm",))
    d = {x["label"]: x for x in s["pending_confirm"]["details"]}
    assert d["计划"]["old"] == "每天 09:00" and d["计划"]["value"] == "每周一 08:30", d
    req("POST", f"/api/sessions/{sid}/confirm", {"confirm_id": s["pending_confirm"]["id"], "approve": True}, token=a)
    wait(sid, a)
    assert req("GET", f"/api/tasks/{tid}", token=a)["schedule"]["expr"] == "30 8 * * 1"
    print("✓ 修改弹卡片标出改前改后，确认后生效")

    # 执行：第一次写数据表
    say(sid, a, "跑任务测试")
    runs = wait_run(tid, a, 1)
    assert runs[0]["status"] == "success", runs
    run_sid = runs[0]["session_id"]
    rows = req("GET", f"/api/tasks/{tid}/data?table=%E5%89%A7%E9%9B%86", token=a)
    assert rows["total"] == 1 and rows["rows"][0]["key"] == "三体" and rows["rows"][0]["data"]["已存到"] == 3, rows
    # 执行会话没有管理工具
    run_tools = [c["name"] for m in messages(run_sid, a) if m["role"] == "assistant" for c in m.get("tool_calls", [])]
    assert run_tools == ["task_data_put"], run_tools
    print("✓ 执行时写了本任务的数据表")

    # 结果卡片发回管理会话
    for _ in range(40):
        reports = [m for m in messages(sid, a) if m["role"] == "notice" and m.get("task_report")]
        if reports:
            break
        time.sleep(0.25)
    rep = reports[-1]["task_report"]
    assert rep["task_name"] == "每日追剧" and rep["status"] == "success" and rep["session_id"] == run_sid, rep
    say(sid, a, "任务结果呢")
    assert last_text(sid, a) == "REPORT:看到了", last_text(sid, a)
    print("✓ 结果卡片发回管理会话，模型下一轮能看到")

    # 聊天里写笔记；第二次执行看到笔记和数据表
    say(sid, a, "写笔记测试")
    assert req("GET", f"/api/tasks/{tid}", token=a)["notes"] == "三体追到第 3 集"
    req("POST", f"/api/tasks/{tid}/run", token=a)
    runs = wait_run(tid, a, 2)
    assert last_text(runs[0]["session_id"], a) == "RUN2: 笔记=有", last_text(runs[0]["session_id"], a)
    print("✓ 聊天里能改笔记；下一次执行看得到笔记和数据表")

    # 默认沿用：第二次执行接着第一次的会话，标题是任务名
    assert runs[0]["session_id"] == run_sid, runs
    assert req("GET", f"/api/sessions/{run_sid}", token=a)["title"] == "每日追剧"
    assert len([m for m in messages(run_sid, a) if m["role"] == "user"]) == 2
    print("✓ 默认沿用同一个会话：第二次执行接着第一次的会话")

    # 管理会话删掉后照常执行
    req("DELETE", f"/api/sessions/{sid}", token=a)
    req("POST", f"/api/tasks/{tid}/run", token=a)
    runs = wait_run(tid, a, 3)
    assert runs[0]["status"] == "success", runs[0]
    t = req("GET", f"/api/tasks/{tid}", token=a)
    assert t["origin_session_id"] is None, t["origin_session_id"]
    print("✓ 管理会话删掉后照常执行、不报错，记录被清掉")
    assert runs[0]["session_id"] == run_sid, runs

    # 沿用的会话被删：下一次新建一个，再下一次接着新的
    req("DELETE", f"/api/sessions/{run_sid}", token=a)
    req("POST", f"/api/tasks/{tid}/run", token=a)
    runs = wait_run(tid, a, 4)
    new_sid = runs[0]["session_id"]
    assert runs[0]["status"] == "success" and new_sid != run_sid, runs[0]
    assert req("GET", f"/api/sessions/{new_sid}", token=a)["title"] == "每日追剧"
    req("POST", f"/api/tasks/{tid}/run", token=a)
    runs = wait_run(tid, a, 5)
    assert runs[0]["session_id"] == new_sid, runs[0]
    print("✓ 沿用的会话被删后，下一次新建一个，之后接着用新的")

    # 任务改了档位：沿用的会话下一次执行按新设置跑
    body = {k: t[k] for k in ("name", "workers", "model", "prompt", "permission", "disabled_mcp", "schedule", "missed", "reuse_session", "notify", "enabled")}
    req("PUT", f"/api/tasks/{tid}", {**body, "permission": "full"}, token=a)
    req("POST", f"/api/tasks/{tid}/run", token=a)
    runs = wait_run(tid, a, 6)
    assert runs[0]["session_id"] == new_sid and req("GET", f"/api/sessions/{new_sid}", token=a)["permission"] == "full", runs[0]
    print("✓ 任务改了设置，沿用的会话下一次按新设置执行")

    # 每次新开的任务：每次一个新会话；改成沿用后接着最近一次的会话，标题去掉时间
    each = req("POST", "/api/tasks", {**body, "name": "每次新开", "reuse_session": False}, token=a)
    assert each["reuse_session"] is False, each
    eid = each["id"]
    req("POST", f"/api/tasks/{eid}/run", token=a)
    wait_run(eid, a, 1)
    req("POST", f"/api/tasks/{eid}/run", token=a)
    runs = wait_run(eid, a, 2)
    old_sid, last_sid = runs[1]["session_id"], runs[0]["session_id"]
    assert old_sid != last_sid, runs
    assert req("GET", f"/api/sessions/{last_sid}", token=a)["title"].startswith("每次新开 · ")
    req("PUT", f"/api/tasks/{eid}", {**body, "name": "每次新开", "reuse_session": True}, token=a)
    assert req("GET", f"/api/sessions/{last_sid}", token=a)["title"] == "每次新开"
    assert req("GET", f"/api/sessions/{old_sid}", token=a)["title"].startswith("每次新开 · "), "更早的会话不动"
    req("POST", f"/api/tasks/{eid}/run", token=a)
    runs = wait_run(eid, a, 3)
    assert runs[0]["session_id"] == last_sid, runs[0]
    # 不传 reuse_session 时按沿用
    dflt = {k: v for k, v in body.items() if k != "reuse_session"}
    made = req("POST", "/api/tasks", {**dflt, "name": "没传会话设置"}, token=a)
    assert made["reuse_session"] is True, made
    for x in (eid, made["id"]):
        req("DELETE", f"/api/tasks/{x}", token=a)
    print("✓ 每次新开的任务改成沿用后，接着最近一次的会话并去掉标题里的时间；更早的会话不动")

    # 在新会话里删除：连同数据
    sid2 = req("POST", "/api/sessions", {"model": model}, token=a)["id"]
    s = say(sid2, a, "删任务测试", want=("waiting_confirm",))
    d = {x["label"]: x["value"] for x in s["pending_confirm"]["details"]}
    assert "1 张数据表共 1 行" in d["一起删掉"], d
    req("POST", f"/api/sessions/{sid2}/confirm", {"confirm_id": s["pending_confirm"]["id"], "approve": True}, token=a)
    wait(sid2, a)
    assert req("GET", "/api/tasks", token=a) == []
    print("✓ 删除弹卡片说明连带删掉的数据，确认后删掉")

    # 做成 Skill，再建成定时任务，清单写进任务数据表；执行时能看到 Skill，不能改 Skill
    sid3 = req("POST", "/api/sessions", {"model": model, "permission": "confirm"}, token=a)["id"]
    s = say(sid3, a, "做成技能并建任务", want=("waiting_confirm",))
    assert s["pending_confirm"]["kind"] == "skill" and "download-show" in s["pending_confirm"]["summary"], s["pending_confirm"]
    req("POST", f"/api/sessions/{sid3}/confirm", {"confirm_id": s["pending_confirm"]["id"], "approve": False}, token=a)
    wait(sid3, a)
    assert not any(x["name"] == "download-show" for x in req("GET", "/api/skills", token=a))
    print("✓ 保存 Skill 会弹卡片，拒绝后不写入")

    s = say(sid3, a, "做成技能并建任务", want=("waiting_confirm",))
    first = s["pending_confirm"]["id"]
    labels = {d["label"]: d["value"] for d in s["pending_confirm"]["details"]}
    assert labels["名字"] == "download-show" and "影视库" in labels["正文"] and "notes.md" in labels["附件"], labels
    req("POST", f"/api/sessions/{sid3}/confirm", {"confirm_id": first, "approve": True}, token=a)
    task_card = None
    for _ in range(80):
        cur = req("GET", f"/api/sessions/{sid3}", token=a)
        c = cur.get("pending_confirm")
        if c and c["id"] != first and c["kind"] == "task":
            task_card = c
            break
        if cur["status"] in ("idle", "error") and not c:
            raise SystemExit(f"确认 Skill 之后没有弹出定时任务卡片：{last_text(sid3, a)}")
        time.sleep(0.25)
    assert task_card["summary"].endswith("每日追更") or "每日追更" in task_card["summary"], task_card
    td = {d["label"]: d["value"] for d in task_card["details"]}
    assert td["档位"] == "完全信任" and "use_skill" in td["要求"] and "download-show" in td["要求"], td
    req("POST", f"/api/sessions/{sid3}/confirm", {"confirm_id": task_card["id"], "approve": True}, token=a)
    wait(sid3, a)
    sks = [x for x in req("GET", "/api/skills", token=a) if x["name"] == "download-show"]
    assert len(sks) == 1 and sks[0]["body"].startswith("第一步") and any(f["path"] == "notes.md" for f in sks[0]["files"]), sks
    tasks = [t for t in req("GET", "/api/tasks", token=a) if t["name"] == "每日追更"]
    assert len(tasks) == 1 and tasks[0]["permission"] == "full", tasks
    show_id = tasks[0]["id"]
    rows = req("GET", f"/api/tasks/{show_id}/data?table=%E5%89%A7%E9%9B%86", token=a)
    assert rows["total"] == 1 and rows["rows"][0]["key"] == "三体" and rows["rows"][0]["data"]["状态"] == "连载中", rows
    print("✓ 确认 Skill 后接着建成定时任务，剧集清单写进了任务数据表")

    req("POST", f"/api/tasks/{show_id}/run", token=a)
    runs = wait_run(show_id, a, 1)
    assert runs[0]["status"] == "success", runs[0]
    assert last_text(runs[0]["session_id"], a) == "RUNSKILL:有", last_text(runs[0]["session_id"], a)
    print("✓ 定时任务执行时能 use_skill、能改数据表，不能新建 Skill")

    s = say(sid3, a, "改技能测试", want=("waiting_confirm",))
    d = {x["label"]: x for x in s["pending_confirm"]["details"]}
    assert "连载结束" in d["什么时候用"]["value"] and d["什么时候用"].get("old"), d
    req("POST", f"/api/sessions/{sid3}/confirm", {"confirm_id": s["pending_confirm"]["id"], "approve": True}, token=a)
    wait(sid3, a)
    assert "连载结束" in [x for x in req("GET", "/api/skills", token=a) if x["name"] == "download-show"][0]["description"]
    print("✓ 修改 Skill 的卡片标出改前改后")

    s = say(sid3, a, "删技能测试", want=("waiting_confirm",))
    req("POST", f"/api/sessions/{sid3}/confirm", {"confirm_id": s["pending_confirm"]["id"], "approve": True}, token=a)
    wait(sid3, a)
    assert not any(x["name"] == "download-show" for x in req("GET", "/api/skills", token=a))
    req("POST", f"/api/tasks/{show_id}/run", token=a)
    runs = wait_run(show_id, a, 2)
    assert last_text(runs[0]["session_id"], a) == "RUNSKILL:缺", last_text(runs[0]["session_id"], a)
    print("✓ 删除 Skill 后，定时任务不再看到它")
    print("全部通过")
finally:
    for pr in procs:
        pr.terminate()
