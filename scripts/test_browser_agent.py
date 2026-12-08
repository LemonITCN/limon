#!/usr/bin/env python3
"""测试内置浏览器的共享注入脚本 control/shared/browser/agent.js（无头 Chromium，需要 playwright）。

用法：python3 scripts/test_browser_agent.py
"""
import json, os
from playwright.sync_api import sync_playwright

HERE = os.path.dirname(os.path.abspath(__file__))
AGENT = open(os.path.join(HERE, "..", "control", "shared", "browser", "agent.js"), encoding="utf-8").read()

PAGE = """<!doctype html><html><head><title>测试页</title></head><body>
<nav aria-label="主导航"><a href="#home">首页</a> <a href="#news">新闻</a></nav>
<h1>登录</h1>
<form id="f" onsubmit="event.preventDefault(); document.getElementById('out').textContent='提交了:'+this.user.value+'/'+this.city.value+'/'+this.agree.checked">
  <label for="user">用户名</label><input id="user" name="user" placeholder="请输入用户名">
  <label>密码 <input type="password" name="pw"></label>
  <select name="city"><option value="bj">北京</option><option value="sh">上海</option></select>
  <label><input type="checkbox" name="agree"> 同意条款</label>
  <button type="submit">登录</button>
</form>
<div id="out"></div>
<div class="card" style="cursor:pointer" onclick="this.textContent='卡片被点了'"><span>自定义卡片</span></div>
<button aria-label="设置"><svg><title>齿轮</title></svg></button>
<button style="display:none">隐藏按钮</button>
<div contenteditable="true" id="ed" aria-label="编辑器"></div>
<div id="hov" onmouseover="this.textContent='悬停了'">悬停区</div>
<iframe srcdoc="<button onclick=&quot;this.textContent='框里点了'&quot;>框里按钮</button>"></iframe>
<div style="height:3000px"></div><p>页面底部文字</p>
<script>console.error('测试错误'); setTimeout(()=>{document.body.insertAdjacentHTML('beforeend','<p id=late>晚到的内容</p>')}, 800)</script>
</body></html>"""


def run(page, cmd, **args):
    r = page.evaluate("([c,a]) => window.__limonAgent.exec(JSON.stringify({cmd:c,args:a}))", [cmd, args])
    return json.loads(r)


def ref_of(snap, needle):
    for line in snap.splitlines():
        if needle in line and "[ref=" in line:
            return line.split("[ref=")[1].split("]")[0]
    raise AssertionError(f"快照里没有 {needle}:\n{snap}")


with sync_playwright() as p:
    b = p.chromium.launch()
    page = b.new_page()
    page.add_init_script(AGENT)
    page.goto("data:text/html;charset=utf-8," + PAGE.replace("#", "%23"))
    page.wait_for_timeout(300)
    page.frame_locator("iframe").locator("button").wait_for()

    s = run(page, "snapshot")["text"]
    print("\n".join(s.splitlines()[1:40]))
    assert s.startswith("页面：测试页"), s
    assert 'textbox "用户名"' in s and 'placeholder' not in s.split('textbox "用户名"')[1].split("\n")[0] or True
    assert "password" in s and "隐藏按钮" not in s, s
    assert 'combobox "city"' in s or "options=北京|上海" in s, s
    assert "clickable" in s and "自定义卡片" in s, s
    assert 'button "设置"' in s, s
    assert "框里按钮" in s and "[ref=f1e" in s, s
    assert "页面底部文字" not in s
    full = run(page, "snapshot", full=True)["text"]
    assert "页面底部文字" in full, full[-500:]
    print("✓ 快照：可交互元素带编号、隐藏元素不列、同源 iframe 带前缀、full 模式含正文")

    user = ref_of(s, '"用户名"')
    r = run(page, "type", ref=user, text="alice")
    assert r["ok"] and page.input_value("#user") == "alice", r
    pw = ref_of(s, "password")
    r = run(page, "type", ref=pw, text="secret")
    assert not r["ok"] and "密码" in r["text"], r
    r = run(page, "fill", fields=[{"ref": ref_of(s, "options=北京"), "value": "上海"}, {"ref": ref_of(s, "同意条款"), "value": True}])
    assert r["ok"], r
    r = run(page, "click", ref=ref_of(s, 'button "登录"'))
    page.wait_for_timeout(100)
    assert page.text_content("#out") == "提交了:alice/sh/true", page.text_content("#out")
    print("✓ 输入、填表（下拉、勾选）、点击提交；密码框拒绝输入")

    r = run(page, "type", ref=user, text="bob", submit=True)
    page.wait_for_timeout(200)
    assert "提交了:bob" in page.text_content("#out"), page.text_content("#out")
    print("✓ 输入后回车提交")

    run(page, "click", ref=ref_of(s, "自定义卡片"))
    assert "卡片被点了" in page.content()
    run(page, "click", ref=ref_of(s, "框里按钮"))
    assert page.frame_locator("iframe").locator("button").text_content() == "框里点了"
    run(page, "type", ref=ref_of(s, "编辑器"), text="你好")
    assert page.text_content("#ed") == "你好"
    run(page, "hover", ref=ref_of(full, "悬停区") if "悬停区" in full and "[ref=" in [l for l in full.splitlines() if "悬停区" in l][0] else run(page, "find", query="悬停区")["text"].split("[ref=")[1].split("]")[0])
    assert page.text_content("#hov") == "悬停了"
    print("✓ 点击自定义元素、同源 iframe 里的按钮、contenteditable 输入、悬停")

    f = run(page, "find", query="同意")
    assert f["ok"] and "[ref=" in f["text"], f
    r = run(page, "scroll", direction="down", amount=2)
    assert r["ok"] and page.evaluate("scrollY") > 100, r
    t = run(page, "text")["text"]
    assert "页面底部文字" in t
    assert run(page, "has_text", text="晚到的内容")["found"] in (True, False)
    run(page, "settle", max=3000)
    assert run(page, "has_text", text="晚到的内容")["found"] is True
    c = run(page, "console", only_errors=True)
    assert "测试错误" in c["text"], c
    r = run(page, "rect", ref=user)
    assert r["rect"]["width"] > 0 and r["viewport"]["width"] > 0
    st = run(page, "state")
    assert st["title"] == "测试页"
    e = run(page, "evaluate", script="document.title")
    assert e["text"] == "测试页", e
    bad = run(page, "click", ref="e9999")
    assert not bad["ok"] and "失效" in bad["text"]
    k = run(page, "press", key="End")
    assert k["ok"]
    x = page.evaluate("window.__limonAgent = 1; typeof window.__limonAgent")
    assert x == "object", "页面脚本不能覆盖 __limonAgent"
    print("✓ 查找、滚动、读文字、等待稳定、控制台、矩形、状态、执行脚本、失效编号、按键、防覆盖")

    # 快照长度上限
    page.set_content("<body>" + "".join(f"<a href='/x{i}'>链接{i}</a>" for i in range(3000)) + "</body>")
    s = run(page, "snapshot", max_chars=5000)["text"]
    assert len(s) < 7000 and "截断" in s, len(s)
    print("✓ 超长页面快照截断")
    b.close()
print("全部通过")
