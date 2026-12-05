#!/usr/bin/env python3
"""
从 assets/brand/limon-mascot.svg（柠檬宝宝，透明底）生成界面里用的 VectorDrawable：
  res/drawable/limon_mascot.xml        原样（深色界面用）
  res/drawable/limon_mascot_light.xml  浅色界面用：柠檬果身与腮外侧加一圈细的深黄描边，白底上轮廓不发虚
吉祥物只改 scripts/brand/gen-brand.py，再跑本脚本：python3 control/android/scripts/gen_mascot.py
"""
import os
import re
import sys
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", "..", ".."))
SRC = os.path.join(ROOT, "assets", "brand", "limon-mascot.svg")
RES = os.path.join(HERE, "..", "app", "src", "main", "res", "drawable")
NS = "{http://www.w3.org/2000/svg}"

# 浅色界面描边：颜色取智能体色表里的柠檬黄（AGENT_COLORS lemon），宽度按 820 视口计
OUTLINE_COLOR = "#E0C200"
OUTLINE_WIDTH = 14.0


def circle(cx, cy, r):
    return f"M{cx - r:.2f},{cy:.2f}a{r:.2f},{r:.2f} 0 1,0 {2 * r:.2f},0a{r:.2f},{r:.2f} 0 1,0 {-2 * r:.2f},0z"


def parse():
    root = ET.parse(SRC).getroot()
    vb = [float(x) for x in re.split(r"[ ,]+", root.get("viewBox").strip())]
    items = []
    for el in root:
        tag = el.tag.replace(NS, "")
        role = el.get("data-role", "")
        if tag == "path":
            items.append(dict(d=el.get("d"), fill=el.get("fill"), stroke=el.get("stroke"), sw=el.get("stroke-width"),
                              cap=el.get("stroke-linecap"), join=el.get("stroke-linejoin"), role=role))
        elif tag == "circle":
            items.append(dict(d=circle(float(el.get("cx")), float(el.get("cy")), float(el.get("r"))), fill=el.get("fill"),
                              stroke=None, sw=None, cap=None, join=None, role=role))
    return vb, items


def path_xml(i, fill=None, stroke=None, sw=None):
    fill = i.get("fill") if fill is None else fill
    stroke = i.get("stroke") if stroke is None else stroke
    sw = i.get("sw") if sw is None else sw
    a = [f'android:pathData="{i["d"]}"']
    if fill and fill != "none":
        a.append(f'android:fillColor="{fill}"')
    if stroke and stroke != "none":
        a += [f'android:strokeColor="{stroke}"', f'android:strokeWidth="{sw}"',
              f'android:strokeLineCap="{i.get("cap") or "round"}"', f'android:strokeLineJoin="{i.get("join") or "round"}"']
    return "        <path " + " ".join(a) + " />"


def vector(paths, vb):
    x, y, w, h = vb
    return ('<?xml version="1.0" encoding="utf-8"?>\n'
            '<!-- 由 control/android/scripts/gen_mascot.py 从 assets/brand/limon-mascot.svg 生成，不要手改 -->\n'
            f'<vector xmlns:android="http://schemas.android.com/apk/res/android" android:width="96dp" android:height="96dp" '
            f'android:viewportWidth="{w:g}" android:viewportHeight="{h:g}">\n'
            f'    <group android:translateX="{-x:g}" android:translateY="{-y:g}">\n'
            + "\n".join(paths) + "\n    </group>\n</vector>\n")


def main():
    vb, items = parse()
    if not any(i["role"] == "body" for i in items):
        raise SystemExit("limon-mascot.svg 里没有 data-role=body 的图形")
    plain = [path_xml(i) for i in items]
    # 描边：黄色果身（body 且是填充的）先画一遍加粗描边垫在最底下，外侧露出 OUTLINE_WIDTH/2 的一圈；嫩芽是绿色不需要
    under = [path_xml(i, fill="none", stroke=OUTLINE_COLOR, sw=f"{OUTLINE_WIDTH:g}") for i in items
             if i["role"] == "body" and i.get("fill") not in (None, "none") and not i.get("stroke")]
    os.makedirs(RES, exist_ok=True)
    open(os.path.join(RES, "limon_mascot.xml"), "w").write(vector(plain, vb))
    open(os.path.join(RES, "limon_mascot_light.xml"), "w").write(vector(under + plain, vb))
    print("ok")


if __name__ == "__main__":
    sys.exit(main())
