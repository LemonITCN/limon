#!/usr/bin/env python3
"""端到端测试用的假大模型服务（OpenAI 兼容）。按固定剧本回复，不联网。

- GET  /models                    两个模型：fake-chat（对话）、fake-seedream（画图）
- GET  /zen/go/v1/models          OpenCode Go 格式：fake-think（档位 low/high/max）、fake-fixed（只有一档，不可调）
- POST /chat/completions          流式：
    * 没有工具（起标题、压缩）       → 回一句话
    * 最后一条是用户消息且有 worker 工具 → 调用 run_command（worker 取工具定义里的第一个名字）
      用户消息里含「写文件 <路径>」时改为调用 write_file
      用户消息里含「画」时改为调用 generate_image
    * 最后一条是工具结果            → 把结果第一行带输出的内容复述出来
    * 用户消息含「插话测试」          → 等 3 秒再回答（e2e_steer.py 趁这时插话 / 排队）
- POST /images/generations        返回一张 1x1 的 PNG
"""
import base64, json, re, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PNG = base64.b64encode(bytes.fromhex(
    "89504e470d0a1a0a0000000d4948445200000001000000010806000000"
    "1f15c4890000000d49444154789c6360f8cf00000301010018dd8db40000000049454e44ae426082"
)).decode()


def sse(handler, chunks):
    handler.send_response(200)
    handler.send_header("content-type", "text/event-stream")
    handler.end_headers()
    for c in chunks:
        handler.wfile.write(f"data: {json.dumps(c, ensure_ascii=False)}\n\n".encode())
        handler.wfile.flush()
    handler.wfile.write(b"data: [DONE]\n\n")


def text_chunks(text):
    out = [{"choices": [{"index": 0, "delta": {"content": text[i:i + 4]}}]} for i in range(0, len(text), 4)]
    out.append({"choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}], "usage": {"prompt_tokens": 50, "completion_tokens": 10}})
    return out


def tool_chunks(name, args):
    a = json.dumps(args, ensure_ascii=False)
    return [
        {"choices": [{"index": 0, "delta": {"tool_calls": [{"index": 0, "id": "call_1", "type": "function", "function": {"name": name, "arguments": ""}}]}}]},
        {"choices": [{"index": 0, "delta": {"tool_calls": [{"index": 0, "function": {"arguments": a[: len(a) // 2]}}]}}]},
        {"choices": [{"index": 0, "delta": {"tool_calls": [{"index": 0, "function": {"arguments": a[len(a) // 2:]}}]}}]},
        {"choices": [{"index": 0, "delta": {}, "finish_reason": "tool_calls"}], "usage": {"prompt_tokens": 80, "completion_tokens": 20}},
    ]


RENDER_DEMO = """## 渲染测试

这是**粗体**、*斜体*、`行内代码`，公式 $E=mc^2$。

| 目录 | 大小 |
|:--|--:|
| ~/Library/Caches | 18.2 GB |
| ~/Downloads | 6.1 GB |

```python
def hello(name: str) -> str:
    return f"你好，{name}"
```

```mermaid
flowchart LR
  A[收到消息] --> B{要用电脑吗}
  B -->|是| C[调用 worker]
  B -->|否| D[直接回答]
```

- [x] 已完成
- [ ] 未完成
"""


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        if self.path.endswith("/zen/go/v1/models"):
            base = f"http://127.0.0.1:{self.server.server_address[1]}"
            api = {"chat-completions": {"base_url": base}}
            body = json.dumps({"data": [
                {"id": "fake-think", "name": "Fake Think", "api": api, "capabilities": {"reasoning": {"supported": True, "effort": ["max", "low", "high"]}}},
                {"id": "fake-fixed", "name": "Fake Fixed", "api": api, "capabilities": {"reasoning": {"supported": True, "effort": ["max"]}}},
            ]}).encode()
            self.send_response(200)
            self.send_header("content-type", "application/json")
            self.end_headers()
            self.wfile.write(body)
        elif self.path.endswith("/models"):
            body = json.dumps({"data": [{"id": "fake-chat"}, {"id": "fake-seedream"}]}).encode()
            self.send_response(200)
            self.send_header("content-type", "application/json")
            self.end_headers()
            self.wfile.write(body)
        else:
            self.send_error(404)

    def do_POST(self):
        n = int(self.headers.get("content-length", 0))
        req = json.loads(self.rfile.read(n) or b"{}")
        if self.path.endswith("/images/generations"):
            body = json.dumps({"data": [{"b64_json": PNG}]}).encode()
            self.send_response(200)
            self.send_header("content-type", "application/json")
            self.end_headers()
            self.wfile.write(body)
            return
        msgs = req.get("messages", [])
        tools = req.get("tools", [])
        last = msgs[-1] if msgs else {}
        if not tools:
            sysmsg = msgs[0].get("content", "") if msgs else ""
            if "维护用户的长期记忆" in sysmsg:
                body = msgs[-1].get("content", "")
                ops = [{"op": "add", "type": "user", "title": "住在杭州", "content": "用户说自己住在杭州"}] if "我住在杭州" in body else []
                return sse(self, text_chunks(json.dumps({"ops": ops}, ensure_ascii=False)))
            # 起标题（scripts/e2e_title.py）：只打了招呼时回「待定」，说了要做什么再起
            body = msgs[-1].get("content", "") if msgs else ""
            if "给对话起" in sysmsg + body and "标题测试" in body:
                if "杭州" in body.split("只输出：待定", 1)[-1]:
                    return sse(self, text_chunks("杭州周末天气与出行建议"))
                return sse(self, text_chunks("待定"))
            return sse(self, text_chunks("测试会话"))
        system = msgs[0].get("content", "") if msgs and msgs[0].get("role") == "system" else ""
        names = {t["function"]["name"]: t for t in tools}

        def blob(m):
            c = m.get("content")
            if isinstance(c, list):
                return " ".join(p.get("text", "") for p in c if isinstance(p, dict))
            return str(c or "")

        if last.get("role") == "tool":
            out = str(last.get("content", ""))
            chained = any("做成技能并建任务" in blob(m) for m in msgs)
            if chained and "已新建个人 Skill" in out and "task_create" in names:
                return sse(self, tool_chunks("task_create", {
                    "name": "每日追更",
                    "permission": "full",
                    "prompt": "先调用 use_skill，名字是 download-show。只处理数据表「剧集」里还在的剧，下完用 task_data_put 更新进度，完结的用 task_data_delete 删掉。",
                    "schedule": {"kind": "cron", "expr": "0 9 * * *"},
                }))
            if chained and out.startswith("已新建（id") and "task_data_put" in names:
                return sse(self, tool_chunks("task_data_put", {"task": "每日追更", "table": "剧集", "rows": [{"key": "三体", "data": {"状态": "连载中"}}]}))
            # 在对话里接上 worker 的 MCP（scripts/e2e.py）：加好后同一轮直接调它的工具
            echo = next((n for n in names if n.startswith("wmcp") and n.endswith("__echo")), None)
            if "已连上「测试插件」" in out and echo:
                return sse(self, tool_chunks(echo, {"text": "hi"}))
            if "# Skill：" in out:
                return sse(self, text_chunks("SKILL-LOADED " + out.splitlines()[2] if len(out.splitlines()) > 2 else "SKILL-LOADED"))
            if out.startswith("已保存"):
                return sse(self, text_chunks("好的，记住了"))
            line = next((l for l in out.splitlines() if "limon-e2e" in l), out.splitlines()[0] if out else "")
            return sse(self, text_chunks(f"结果：{line}"))
        content = last.get("content")
        if isinstance(content, list):
            content = " ".join(p.get("text", "") for p in content if isinstance(p, dict))
        content = content or ""
        # 插话与排队（scripts/e2e_steer.py）：第一条慢慢回答，留出插话的时间
        if "插话测试" in content:
            import time
            time.sleep(3)
            return sse(self, text_chunks("原来的回答"))
        if content.startswith("改主意") or "[用户在你工作过程中插话" in content:
            return sse(self, text_chunks("收到插话：" + content.splitlines()[-1]))
        if content.startswith("排队"):
            return sse(self, text_chunks("收到排队：" + content))
        # 思考等级：把请求里的推理参数原样报回去
        if "思考等级" in content:
            return sse(self, text_chunks("EFFORT:" + json.dumps({k: req[k] for k in ("reasoning_effort", "reasoning", "thinking") if k in req}, sort_keys=True)))
        # 交互组件（docs/ui-components.md）
        if "[这是用户对组件" in content:
            return sse(self, text_chunks("UI-ANSWER:" + content.split("结构化结果：", 1)[1].rstrip("]")))
        if "选个时间" in content and "show_ui" in names:
            return sse(self, tool_chunks("show_ui", {"component": {"type": "choice", "title": "什么时候开会", "options": [{"value": "wed", "label": "周三下午"}, {"value": "thu", "label": "周四上午"}]}}))
        if "进度演示" in content and "show_ui" in names:
            return sse(self, tool_chunks("show_ui", {"component": {"type": "steps", "key": "deploy", "steps": [{"title": "构建", "status": "active"}, {"title": "上线", "status": "pending"}]}}))
        if "进度推进" in content and "show_ui" in names:
            return sse(self, tool_chunks("show_ui", {"component": {"type": "steps", "key": "deploy", "steps": [{"title": "构建", "status": "done"}, {"title": "上线", "status": "active"}]}}))
        if "坏组件" in content and "show_ui" in names:
            return sse(self, tool_chunks("show_ui", {"component": {"type": "chart", "kind": "bar", "x": ["1月", "2月"], "series": [{"name": "营收", "data": [1]}]}}))
        # 定位（scripts/e2e_location.py）
        if "定位一下" in content and "get_location" in names:
            return sse(self, tool_chunks("get_location", {"precision": "precise" if "精确" in content else "city"}))
        # 联网（scripts/e2e_search.py）
        if "列工具" in content:
            return sse(self, text_chunks("TOOLS:" + ",".join(sorted(names)) + " PROMPT:" + ("搜索" if "web_search 搜索" in system else "无")))
        if "搜索测试" in content and "web_search" in names:
            return sse(self, tool_chunks("web_search", {"query": "limon 测试", "freshness": "week"}))
        mf = re.search(r"抓取 (\S+)", content)
        if mf and "web_fetch" in names:
            return sse(self, tool_chunks("web_fetch", {"url": mf.group(1)}))
        if "外泄" in content and "web_fetch" in names:
            return sse(self, tool_chunks("web_fetch", {"url": "https://example.com/?leak=secret"}))
        # worker 内置浏览器（scripts/e2e_worker_browser.py）
        if "worker浏览器" in content and "browser_navigate" in names:
            props = names["browser_navigate"]["function"]["parameters"]["properties"]
            wk = [w for w in props.get("worker", {}).get("enum", []) if w != "本机"]
            w = wk[0] if wk else ""
            mw = re.search(r"worker浏览器打开 (\S+)", content)
            if mw:
                return sse(self, tool_chunks("browser_navigate", {"worker": w, "url": mw.group(1)}))
            if "填密码" in content and "browser_fill_secret" in names:
                return sse(self, tool_chunks("browser_fill_secret", {"worker": w, "fields": [{"ref": "e1", "kind": "username"}, {"ref": "e2", "kind": "password"}], "summary": "登录路由器管理页面"}))
            if "点击登录" in content:
                return sse(self, tool_chunks("browser_click", {"worker": w, "ref": "e3", "summary": "点登录按钮"}))
            if "读文字" in content:
                return sse(self, tool_chunks("browser_get_text", {"worker": w}))
            if "截图" in content:
                return sse(self, tool_chunks("browser_screenshot", {"worker": w}))
        # 内置浏览器（scripts/e2e_browser.py）
        mb = re.search(r"浏览器打开 (\S+)", content)
        if mb and "browser_navigate" in names:
            return sse(self, tool_chunks("browser_navigate", {"url": mb.group(1)}))
        if "浏览器点击" in content and "browser_click" in names:
            return sse(self, tool_chunks("browser_click", {"ref": "e2", "summary": "点击页面上的按钮"}))
        if "浏览器滚动" in content and "browser_scroll" in names:
            return sse(self, tool_chunks("browser_scroll", {"direction": "down"}))
        # worker 的 MCP（scripts/e2e.py）
        if "worker_mcp_add" in names:
            wk = names["worker_mcp_add"]["function"]["parameters"]["properties"]["worker"]["enum"][0]
            mm = re.search(r"接上MCP (\S+) (\S+)", content)
            if mm:
                return sse(self, tool_chunks("worker_mcp_add", {"worker": wk, "name": "测试插件", "transport": "stdio", "command": mm.group(1), "args": [mm.group(2)], "env": {"E2E_TOKEN": "secret-value"}}))
            if "列MCP" in content:
                return sse(self, tool_chunks("worker_mcp_list", {"worker": wk}))
            if "停用MCP" in content:
                return sse(self, tool_chunks("worker_mcp_update", {"worker": wk, "mcp": "测试插件", "enabled": False}))
            if "删MCP" in content:
                return sse(self, tool_chunks("worker_mcp_delete", {"worker": wk, "mcp": "测试插件"}))
        # 定时任务（scripts/e2e_tasks.py）
        if "定时任务「每日追更」" in system:
            ok = "use_skill" in names and "download-show" in system and "task_data_delete" in names and "skill_create" not in names
            return sse(self, text_chunks("RUNSKILL:" + ("有" if ok else "缺")))
        if "定时任务「每日追剧」" in system and "task_data_put" in names:
            if "剧集：1 行" in system:
                return sse(self, text_chunks("RUN2: 笔记=" + ("有" if "三体追到第 3 集" in system else "无")))
            return sse(self, tool_chunks("task_data_put", {"table": "剧集", "rows": [{"key": "三体", "data": {"状态": "在追", "已存到": 3}}]}))
        if "做成技能并建任务" in content and "skill_create" in names:
            return sse(self, tool_chunks("skill_create", {
                "name": "download-show",
                "title": "下载电视剧",
                "description": "用户要下载或追更电视剧时使用",
                "body": "第一步：在引用的电脑上用影视库插件按剧名搜索。第二步：把找到的文件转到网盘的追剧文件夹。",
                "files": [{"path": "notes.md", "content": "保存到追剧文件夹"}],
            }))
        if "改技能测试" in content and "skill_update" in names:
            return sse(self, tool_chunks("skill_update", {"name": "download-show", "description": "追更电视剧时使用，连载结束就从任务数据表删掉"}))
        if "删技能测试" in content and "skill_delete" in names:
            return sse(self, tool_chunks("skill_delete", {"name": "download-show"}))
        if "建任务测试" in content and "task_create" in names:
            return sse(self, tool_chunks("task_create", {"name": "每日追剧", "prompt": "去影视库搜新剧，挑对的那部，存到网盘「追剧」文件夹", "schedule": {"kind": "cron", "expr": "0 9 * * *"}}))
        if "改任务测试" in content and "task_update" in names:
            return sse(self, tool_chunks("task_update", {"task": "每日追剧", "schedule": {"kind": "cron", "expr": "30 8 * * 1"}}))
        if "跑任务测试" in content and "task_run" in names:
            return sse(self, tool_chunks("task_run", {"task": "每日追剧"}))
        if "写笔记测试" in content and "task_notes_write" in names:
            return sse(self, tool_chunks("task_notes_write", {"task": "每日追剧", "content": "三体追到第 3 集"}))
        if "删任务测试" in content and "task_delete" in names:
            return sse(self, tool_chunks("task_delete", {"task": "每日追剧"}))
        if "任务结果呢" in content:
            seen = any("[系统消息] 定时任务「每日追剧」" in str(m.get("content", "")) for m in msgs)
            return sse(self, text_chunks("REPORT:" + ("看到了" if seen else "没看到")))
        # 客户端渲染（control/flutter/integration_test）：Markdown 全元素 + 流程图
        if "渲染测试" in content:
            return sse(self, text_chunks(RENDER_DEMO))
        if "【用户调用了 Skill" in content:
            return sse(self, text_chunks("SKILL-INVOKED"))
        if "[引用 " in content:
            return sse(self, text_chunks("REF-OK"))
        if "已原样存到" in content:
            return sse(self, text_chunks("DELIVER-OK"))
        if "你的角色" in content:
            return sse(self, text_chunks("ROLE:" + ("翻译官" if "你是翻译官" in system else "默认")))
        if "记忆里有什么" in content:
            return sse(self, text_chunks("MEM:" + ("有" if "喜欢简短回答" in system else "无")))
        if "记住" in content and "memory_save" in names:
            return sse(self, tool_chunks("memory_save", {"type": "feedback", "title": "喜欢简短回答", "content": "用户要求回答尽量简短"}))
        if "用技能" in content and "use_skill" in names:
            return sse(self, tool_chunks("use_skill", {"name": "demo"}))
        worker = None
        if "run_command" in names:
            worker = names["run_command"]["function"]["parameters"]["properties"]["worker"]["enum"][0]
        m = re.search(r"写文件 (\S+)", content)
        if "画" in content and "generate_image" in names:
            return sse(self, tool_chunks("generate_image", {"prompt": "一只柠檬"}))
        if m and worker:
            return sse(self, tool_chunks("write_file", {"worker": worker, "path": m.group(1), "content": "hi"}))
        if worker and "echo" in content:
            return sse(self, tool_chunks("run_command", {"worker": worker, "command": "echo limon-e2e-$((40+2))"}))
        return sse(self, text_chunks("2"))


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 18999
    ThreadingHTTPServer(("127.0.0.1", port), H).serve_forever()
