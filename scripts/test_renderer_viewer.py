#!/usr/bin/env python3
"""测试对话渲染器的查看器（docs/renderer.md「查看器」，无头 Chromium，需要 playwright）。

先构建渲染器：scripts/build-renderer.sh
用法：python3 scripts/test_renderer_viewer.py [截图目录]
"""
import base64, json, os, sys
from playwright.sync_api import sync_playwright

HERE = os.path.dirname(os.path.abspath(__file__))
HTML = os.path.join(HERE, "..", "control", "shared", "renderer", "dist", "renderer.html")
SHOTS = sys.argv[1] if len(sys.argv) > 1 else ""

# 两张 PNG（1x1 红、蓝像素放大看不出差别没关系，只看切换）
RED = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg=="
BLUE = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPj/HwADAgH/eL9GtQAAAABJRU5ErkJggg=="
SVG = '<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100"><rect width="200" height="100" fill="#3DB83A"/><circle cx="100" cy="50" r="30" fill="#fff"/></svg>'
VIDEO = b"\x00\x00\x00\x18ftypmp42" + b"\x00" * 3000  # 不是真视频，只测分块拼装与播放器出现

msg = lambda **k: dict({"session_id": "s", "reasoning": "", "tool_calls": [], "tool_call_id": "", "tool_name": "", "ok": True, "attachments": [], "created_at": 1765180800000}, **k)
MESSAGES = [
    msg(id="u1", seq=1, role="user", text="画两张图再给个 SVG"),
    msg(id="a1", seq=2, role="assistant", text="好的：\n\n```svg\n" + SVG + "\n```\n",
        attachments=[{"id": "img1", "name": "红.png", "mime": "image/png", "size": 70},
                     {"id": "img2", "name": "蓝.png", "mime": "image/png", "size": 70},
                     {"id": "vid1", "name": "演示.mp4", "mime": "video/mp4", "size": len(VIDEO)},
                     {"id": "big", "name": "大视频.mp4", "mime": "video/mp4", "size": 80 << 20}]),
    msg(id="a2", seq=3, role="assistant", text="另一条消息", attachments=[{"id": "img3", "name": "另一张.png", "mime": "image/png", "size": 70}]),
]
IMAGES = {"img1": RED, "img2": BLUE, "img3": RED}


def posts(page, typ):
    return [json.loads(s) for s in page.evaluate("window.__posts") if json.loads(s).get("type") == typ]


def serve(page):
    """扮演宿主：回应 needImage / needMedia。"""
    for p in [json.loads(s) for s in page.evaluate("window.__posts.splice(0)")]:
        page.evaluate("p => window.__seen.push(p)", json.dumps(p))
        if p["type"] == "needImage":
            page.evaluate("([i,u]) => window.limon.setImage(i,u)", [p["id"], "data:image/png;base64," + IMAGES[p["id"]]])
        elif p["type"] == "needMedia":
            b = base64.b64encode(VIDEO).decode()
            half = len(b) // 2 // 4 * 4
            page.evaluate("([i,c]) => window.limon.mediaChunk(i,c,false)", [p["id"], b[:half]])
            page.evaluate("([i,c]) => window.limon.mediaChunk(i,c,true)", [p["id"], b[half:]])


def seen(page, typ):
    return [json.loads(s) for s in page.evaluate("window.__seen") if json.loads(s).get("type") == typ]


with sync_playwright() as pw:
    try:
        b = pw.chromium.launch()
    except Exception:
        b = pw.chromium.launch(channel="chrome")  # 没装 Playwright 自带的 Chromium 时用本机 Chrome
    for compact in (False, True):
        ctx = b.new_context(viewport={"width": 390, "height": 760} if compact else {"width": 1000, "height": 700}, has_touch=compact)
        page = ctx.new_page()
        page.add_init_script("window.__posts=[];window.__seen=[];window.LimonAndroid={postMessage:s=>window.__posts.push(s)}")
        page.goto("file://" + os.path.abspath(HTML))
        page.wait_for_function("window.limon")
        page.evaluate("c => window.limon.setTheme({dark:false, platform:'android', fontSize:15, compact:c})", compact)
        page.evaluate("m => window.limon.setMessages(m, false)", MESSAGES)
        page.wait_for_timeout(300)
        serve(page)
        page.wait_for_timeout(200)

        # 超过 50 MB 的视频仍是文件条
        assert page.locator('.att-file:has-text("大视频.mp4")').count() == 1
        assert page.locator(".att-video").count() == 1

        # 点第一张附件图：同一条消息里 SVG + 2 张图 + 1 个视频 = 4 项，从第 2 项开始
        page.click('.att-img[data-id="img1"]')
        page.wait_for_selector(".viewer.show")
        serve(page)
        assert page.inner_text(".vw-count") == "2 / 4", page.inner_text(".vw-count")
        assert page.inner_text(".vw-name") == "红.png"
        assert any(p["id"] == "img1" and p["thumb"] is False for p in seen(page, "needImage")), "要请求原图"

        # 切到下一张（键盘 / 滑动）
        if compact:
            box = page.locator(".vw-track").bounding_box()
            y = box["y"] + box["height"] / 2
            page.mouse.move(300, y); page.mouse.down(); page.mouse.move(150, y, steps=8); page.mouse.move(60, y, steps=4); page.mouse.up()
        else:
            page.keyboard.press("ArrowRight")
        page.wait_for_timeout(350)
        assert page.inner_text(".vw-count") == "3 / 4", page.inner_text(".vw-count")
        assert page.inner_text(".vw-name") == "蓝.png"

        # 放大：滚轮（桌面）或双击
        if compact:
            page.mouse.dblclick(195, 380)
        else:
            page.mouse.move(500, 350)
            page.mouse.wheel(0, -400)
        page.wait_for_timeout(300)
        tr = page.evaluate("document.querySelectorAll('.vw-slide img')[2].style.transform")
        assert "scale(1)" not in tr and "scale" in tr, tr

        # 视频：分块到达后出现播放器
        page.keyboard.press("ArrowRight") if not compact else page.evaluate("1")
        if compact:
            page.mouse.dblclick(195, 380)  # 先还原
            page.wait_for_timeout(300)
            box = page.locator(".vw-track").bounding_box()
            y = box["y"] + box["height"] / 2
            page.mouse.move(300, y); page.mouse.down(); page.mouse.move(150, y, steps=8); page.mouse.move(60, y, steps=4); page.mouse.up()
        page.wait_for_timeout(350)
        assert page.inner_text(".vw-count") == "4 / 4", page.inner_text(".vw-count")
        serve(page)
        page.wait_for_selector(".vw-slide video")
        assert seen(page, "needMedia")[0]["id"] == "vid1"
        if SHOTS:
            page.screenshot(path=os.path.join(SHOTS, f"viewer-video-{'phone' if compact else 'desktop'}.png"))

        # 回到第一项 SVG，保存成 PNG
        for _ in range(3):
            page.keyboard.press("ArrowLeft")
        page.wait_for_timeout(350)
        assert page.inner_text(".vw-count") == "1 / 4"
        if SHOTS:
            page.screenshot(path=os.path.join(SHOTS, f"viewer-svg-{'phone' if compact else 'desktop'}.png"))
        page.click('[data-vw="save"]')
        page.wait_for_timeout(500)
        serve(page)
        sv = seen(page, "saveImage")
        assert sv and sv[0]["mime"] == "image/png" and sv[0]["name"].endswith(".png"), sv
        png = base64.b64decode(sv[0]["data"])
        assert png[:4] == b"\x89PNG", png[:8]
        w = int.from_bytes(png[16:20], "big")
        assert w >= 2048, f"SVG 要按高清导出，宽 {w}"

        # 附件图保存走 download
        page.keyboard.press("ArrowRight")
        page.wait_for_timeout(300)
        page.click('[data-vw="save"]')
        serve(page)
        assert seen(page, "download")[-1]["id"] == "img1"

        # 关闭
        page.keyboard.press("Escape")
        page.wait_for_timeout(300)
        assert page.locator(".viewer").count() == 0

        # 另一条消息里的图只有它自己
        page.click('.att-img[data-id="img3"]')
        page.wait_for_selector(".viewer.show")
        assert page.inner_text(".vw-count") == "", "只有一张时不显示计数"
        if compact:
            # 手机上点一下关闭
            page.mouse.click(195, 380)
            page.wait_for_timeout(600)
            assert page.locator(".viewer").count() == 0
        print(f"✓ {'手机' if compact else '桌面'}：打开、切换、缩放、视频、保存、关闭")
        ctx.close()
    b.close()
print("全部通过")
