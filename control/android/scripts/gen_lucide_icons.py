#!/usr/bin/env python3
"""
把 Lucide 图标（https://lucide.dev ，ISC 许可）的 SVG 转成 Compose ImageVector 代码。

用法：
    python3 scripts/gen_lucide_icons.py <lucide-static 的 icons 目录> app/src/main/java/cn/lemonit/limon/ui/icons/Lucide.kt

SVG 取自 npm 包 lucide-static（icons/<名字>.svg），只生成下面 NAMES 里界面用到的那些。
生成的图标是线描（stroke），线宽取 STROKE；FILLED 里列出的图标另外生成实心版本（名字加 Fill 后缀）。
"""
import os
import re
import sys
import xml.etree.ElementTree as ET

# 同时生成实心版本（SF Symbols 里的 .fill）
# 实心版本只填充闭合图形（圆、矩形、以 z 结尾的路径），其余笔画照旧描线；
# FILL_ALL 里的连开放路径也一起填充（如人像的半圆身体）
FILLED = {"square", "message-square", "bell", "calendar-clock", "settings", "server", "pin"}
FILL_ALL = set()

NAMES = """
message-square message-square-plus monitor laptop server calendar-clock bell bell-off settings plus square-pen send
arrow-up square paperclip image image-plus camera file folder-open x check chevron-left chevron-right chevron-down
chevron-up ellipsis ellipsis-vertical pin pin-off pencil trash-2 circle-alert clock refresh-cw log-out shield
shield-check shield-alert eye lock lock-open fingerprint scan-face qr-code scan-line history plug puzzle cpu
sliders-horizontal panel-left at-sign info user key-round smartphone mail palette sun moon sun-moon download
external-link copy play circle-check circle-x ban arrow-down globe terminal sparkles bot list-checks check-check
triangle-alert rotate-cw link user-round scan hard-drive wrench circle-dot loader-circle circle-help log-in
square-terminal folder hard-drive file-up eye-off upload arrow-left brain-circuit file-text
""".split()

# 智能体可选的图标（docs/platform.md 1.1 的 40 个名字，各端同一张表），另生成 AgentIcons.byName
AGENT_ICONS = """
bot sparkles code terminal languages book-open pen-line file-text search globe brain lightbulb calculator chart-line
database server monitor cpu shield wrench palette image camera music mail calendar clock briefcase graduation-cap heart
star rocket map shopping-cart messages-square list-checks folder user flask-conical scale
""".split()

NUM = r"-?(?:\d+\.?\d*|\.\d+)(?:e-?\d+)?"


def normalize_arcs(d):
    """把弧线命令里紧挨着写的标志位（如 a4 4 0 01-3-4）拆开：Compose 的 PathParser 不认这种简写。"""
    out = []
    i, n = 0, len(d)
    cmd = None
    num_re = re.compile(NUM)
    while i < n:
        c = d[i]
        if c.isalpha():
            cmd = c
            out.append(c)
            i += 1
            continue
        if c in " ,\t\n":
            i += 1
            continue
        if cmd in ("a", "A"):
            # 一组 7 个参数：rx ry rot large sweep x y
            vals = []
            while len(vals) < 7 and i < n:
                while i < n and d[i] in " ,\t\n":
                    i += 1
                if len(vals) in (3, 4):
                    vals.append(d[i]); i += 1
                else:
                    m = num_re.match(d, i)
                    vals.append(m.group(0)); i = m.end()
            out.append(" " + " ".join(vals) + " ")
            continue
        m = num_re.match(d, i)
        out.append(" " + m.group(0))
        i = m.end()
    return "".join(out).strip()


def fmt(v):
    s = ("%.4f" % float(v)).rstrip("0").rstrip(".")
    return "0" if s in ("-0", "") else s


def circle(cx, cy, r):
    cx, cy, r = float(cx), float(cy), float(r)
    return f"M{fmt(cx - r)} {fmt(cy)}a{fmt(r)} {fmt(r)} 0 1 0 {fmt(2 * r)} 0a{fmt(r)} {fmt(r)} 0 1 0 {fmt(-2 * r)} 0z"


def ellipse(cx, cy, rx, ry):
    cx, cy, rx, ry = map(float, (cx, cy, rx, ry))
    return f"M{fmt(cx - rx)} {fmt(cy)}a{fmt(rx)} {fmt(ry)} 0 1 0 {fmt(2 * rx)} 0a{fmt(rx)} {fmt(ry)} 0 1 0 {fmt(-2 * rx)} 0z"


def rect(x, y, w, h, rx, ry):
    x, y, w, h = map(float, (x, y, w, h))
    rx = float(rx) if rx is not None else (float(ry) if ry is not None else 0.0)
    ry = float(ry) if ry is not None else rx
    rx, ry = min(rx, w / 2), min(ry, h / 2)
    if rx == 0 and ry == 0:
        return f"M{fmt(x)} {fmt(y)}h{fmt(w)}v{fmt(h)}h{fmt(-w)}z"
    return (
        f"M{fmt(x + rx)} {fmt(y)}h{fmt(w - 2 * rx)}a{fmt(rx)} {fmt(ry)} 0 0 1 {fmt(rx)} {fmt(ry)}"
        f"v{fmt(h - 2 * ry)}a{fmt(rx)} {fmt(ry)} 0 0 1 {fmt(-rx)} {fmt(ry)}"
        f"h{fmt(-(w - 2 * rx))}a{fmt(rx)} {fmt(ry)} 0 0 1 {fmt(-rx)} {fmt(-ry)}"
        f"v{fmt(-(h - 2 * ry))}a{fmt(rx)} {fmt(ry)} 0 0 1 {fmt(rx)} {fmt(-ry)}z"
    )


def points(pts, close):
    nums = re.findall(NUM, pts)
    pairs = [(nums[i], nums[i + 1]) for i in range(0, len(nums) - 1, 2)]
    d = "M" + " L".join(f"{fmt(a)} {fmt(b)}" for a, b in pairs)
    return d + ("z" if close else "")


def elements(svg_path):
    tree = ET.parse(svg_path)
    out = []
    for el in tree.getroot().iter():
        tag = el.tag.split("}")[-1]
        a = el.attrib
        filled = a.get("fill") == "currentColor"
        if tag == "path":
            d = normalize_arcs(a["d"])
        elif tag == "circle":
            d = circle(a["cx"], a["cy"], a["r"])
        elif tag == "ellipse":
            d = ellipse(a["cx"], a["cy"], a["rx"], a["ry"])
        elif tag == "rect":
            d = rect(a.get("x", 0), a.get("y", 0), a["width"], a["height"], a.get("rx"), a.get("ry"))
        elif tag == "line":
            d = f"M{fmt(a['x1'])} {fmt(a['y1'])}L{fmt(a['x2'])} {fmt(a['y2'])}"
        elif tag == "polyline":
            d = points(a["points"], close=False)
        elif tag == "polygon":
            d = points(a["points"], close=True)
        else:
            continue
        closed = tag in ("circle", "ellipse", "rect", "polygon") or d.strip()[-1:] in ("z", "Z")
        out.append((d, filled, closed))
    return out


def kname(name):
    parts = re.split(r"[-_]", name)
    s = "".join(p[:1].upper() + p[1:] for p in parts)
    return ("I" + s) if s[:1].isdigit() else s


def main():
    src, dst = sys.argv[1], sys.argv[2]
    names = sorted(set(NAMES) | set(AGENT_ICONS))
    lines = [
        "// 本文件由 scripts/gen_lucide_icons.py 生成，不要手改。",
        "// 图标来自 Lucide（https://lucide.dev ，lucide-static 1.74.0），ISC 许可：",
        "// Copyright (c) for portions of Lucide are held by Cole Bemis 2013-2022 as part of Feather (MIT).",
        "// All other copyright (c) for Lucide are held by Lucide Contributors 2022.",
        "package cn.lemonit.limon.ui.icons",
        "",
        "import androidx.compose.ui.graphics.vector.ImageVector",
        "",
        "/** 线描图标（Lucide 形状，圆端）；*Fill 为实心版本。由 [GlyphBuilder] 组装。 */",
        "@Suppress(\"unused\")",
        "object Lucide {",
    ]
    for n in names:
        els = elements(os.path.join(src, n + ".svg"))
        body = ", ".join(f'P("{d}"{", true" if f else ""})' for d, f, _ in els)
        lines.append(f'    val {kname(n)}: ImageVector by lazy {{ GlyphBuilder.build("{n}", {body}) }}')
        if n in FILLED:
            fb = ", ".join(f'P("{d}"{", true" if (f or c or n in FILL_ALL) else ""})' for d, f, c in els)
            lines.append(f'    val {kname(n)}Fill: ImageVector by lazy {{ GlyphBuilder.build("{n}.fill", {fb}) }}')
    lines.append("}")
    lines.append("")
    lines.append("/** 智能体图标：按 Lucide 名字取（docs/platform.md 1.1），不认识的名字用 bot。 */")
    lines.append("object AgentIcons {")
    lines.append("    val NAMES: List<String> = listOf(" + ", ".join('"%s"' % n for n in AGENT_ICONS) + ")")
    lines.append("")
    lines.append("    fun byName(name: String?): ImageVector = when (name) {")
    for n in AGENT_ICONS:
        lines.append(f'        "{n}" -> Lucide.{kname(n)}')
    lines.append("        else -> Lucide.Bot")
    lines.append("    }")
    lines.append("}")
    with open(dst, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    print(f"{len(names)} icons -> {dst}")


if __name__ == "__main__":
    main()
