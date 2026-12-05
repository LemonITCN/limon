#!/usr/bin/env python3
"""
从 assets/brand/limon-foreground.svg 生成安卓自适应图标的 VectorDrawable：
  res/drawable/ic_launcher_foreground.xml   前景（原色）
  res/drawable/ic_launcher_monochrome.xml   单色层（安卓 13 主题图标；同一图形，外圈改成圆环）
  res/drawable/ic_notification.xml         通知小图标（单色，白色剪影）
背景是纯色 #1F2328（res/values/colors.xml 的 ic_launcher_background）。
改图标只改 scripts/brand/gen-brand.py，再跑本脚本：python3 control/android/scripts/gen_icon.py
"""
import os
import re
import sys
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", "..", ".."))
SRC = os.path.join(ROOT, "assets", "brand", "limon-foreground.svg")
RES = os.path.join(HERE, "..", "app", "src", "main", "res", "drawable")
NS = "{http://www.w3.org/2000/svg}"


def circle(cx, cy, r):
    return f"M{cx - r:.2f},{cy:.2f}a{r:.2f},{r:.2f} 0 1,0 {2 * r:.2f},0a{r:.2f},{r:.2f} 0 1,0 {-2 * r:.2f},0z"


def parse():
    root = ET.parse(SRC).getroot()
    g = root.find(NS + "g")
    m = re.match(r"translate\((\S+) (\S+)\) scale\((\S+)\) translate\((\S+) (\S+)\)", g.get("transform", ""))
    scale = float(m.group(3)) if m else 1.0
    items = []
    for el in g:
        tag = el.tag.replace(NS, "")
        if tag == "path":
            items.append(dict(d=el.get("d"), fill=el.get("fill"), stroke=el.get("stroke"), sw=el.get("stroke-width"), kind="path"))
        elif tag == "circle":
            items.append(dict(d=circle(float(el.get("cx")), float(el.get("cy")), float(el.get("r"))), fill=el.get("fill"), kind="circle",
                              cx=float(el.get("cx")), cy=float(el.get("cy")), r=float(el.get("r"))))
    return scale, items


def path_xml(d, fill=None, stroke=None, sw=None):
    a = [f'android:pathData="{d}"']
    if fill and fill != "none":
        a.append(f'android:fillColor="{fill}"')
    if stroke:
        a += [f'android:strokeColor="{stroke}"', f'android:strokeWidth="{sw}"', 'android:strokeLineCap="round"', 'android:strokeLineJoin="round"']
    return "        <path " + " ".join(a) + " />"


def vector(paths, scale, size="108dp", tint=None):
    head = f'<?xml version="1.0" encoding="utf-8"?>\n<!-- 由 control/android/scripts/gen_icon.py 从 assets/brand/limon-foreground.svg 生成，不要手改 -->\n'
    t = f' android:tint="{tint}"' if tint else ""
    return (head + f'<vector xmlns:android="http://schemas.android.com/apk/res/android" android:width="{size}" android:height="{size}" '
            f'android:viewportWidth="1024" android:viewportHeight="1024"{t}>\n'
            f'    <group android:pivotX="512" android:pivotY="512" android:scaleX="{scale}" android:scaleY="{scale}">\n'
            + "\n".join(paths) + "\n    </group>\n</vector>\n")


def main():
    scale, items = parse()
    # 前景：原样
    fg = [path_xml(i["d"], i.get("fill"), i.get("stroke"), i.get("sw")) for i in items]
    # 单色：深色内圆换成「外圈圆环」，其余一律白色
    circles = [i for i in items if i["kind"] == "circle"]
    outer, inner = circles[0], circles[1]
    ring_r = (outer["r"] + inner["r"]) / 2
    ring_w = outer["r"] - inner["r"]
    mono = []
    for i in items:
        if i is inner:
            continue
        if i is outer:
            mono.append(path_xml(circle(i["cx"], i["cy"], ring_r), None, "#FFFFFFFF", f"{ring_w:.2f}"))
        elif i.get("stroke"):
            mono.append(path_xml(i["d"], None, "#FFFFFFFF", i.get("sw")))
        else:
            mono.append(path_xml(i["d"], "#FFFFFFFF"))
    os.makedirs(RES, exist_ok=True)
    open(os.path.join(RES, "ic_launcher_foreground.xml"), "w").write(vector(fg, scale))
    open(os.path.join(RES, "ic_launcher_monochrome.xml"), "w").write(vector(mono, scale))
    # 通知图标：24dp，图形放大到填满（去掉自适应图标的安全边距）
    open(os.path.join(RES, "ic_notification.xml"), "w").write(vector(mono, 1.4, size="24dp"))
    print("ok")


if __name__ == "__main__":
    sys.exit(main())
