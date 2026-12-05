#!/usr/bin/env python3
"""生成 Limon 三个应用的图标（按 LemonIT 画法：深色底、柠檬切片一瓣绿、外圈断口）。

    python3 scripts/brand/gen-brand.py

主体：对话气泡（黄色描边，右上断口，左下小尾巴），里面一枚柠檬切片。
Limon Worker 右下角加「鼠标指针」角标，Limon Server 加「服务器」角标。
需要 rsvg-convert 与 magick。产物在 assets/brand/（提交入库），各端从这里取。
"""
import math
import os
import subprocess
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, '..', '..'))
OUT = os.path.join(ROOT, 'assets', 'brand')

BG = '#1F2328'
YELLOW = '#FFE73C'
GREEN = '#5AD94C'
BADGE = '#2C3238'


def pt(cx, cy, r, deg):
    a = math.radians(deg)
    return cx + r * math.cos(a), cy + r * math.sin(a)


def arc_path(cx, cy, r, a0, a1, steps=120):
    pts = [pt(cx, cy, r, a0 + (a1 - a0) * i / steps) for i in range(steps + 1)]
    return 'M' + ' L'.join(f'{x:.2f} {y:.2f}' for x, y in pts)


def wedge(cx, cy, r_in, r_out, a0, a1, steps=40):
    outer = [pt(cx, cy, r_out, a0 + (a1 - a0) * i / steps) for i in range(steps + 1)]
    inner = [pt(cx, cy, r_in, a1 - (a1 - a0) * i / steps) for i in range(steps + 1)] if r_in > 0 else [(cx, cy)]
    pts = outer + inner
    return 'M' + ' L'.join(f'{x:.2f} {y:.2f}' for x, y in pts) + ' Z'


def lemon(cx, cy, r):
    """柠檬切片：外皮环 + 6 瓣（瓣间留缝），右侧一瓣是绿色。"""
    parts = []
    # 外皮：一圈黄色实心环，里面一圈深色缝，再放瓣
    parts.append(f'<circle cx="{cx}" cy="{cy}" r="{r}" fill="{YELLOW}"/>')
    parts.append(f'<circle cx="{cx}" cy="{cy}" r="{r * 0.86:.2f}" fill="{BG}"/>')
    seam_deg = 7.5
    for k in range(6):
        a0 = -90 + k * 60 + seam_deg / 2 + 30
        a1 = a0 + 60 - seam_deg
        color = GREEN if k == 0 else YELLOW
        parts.append(f'<path d="{wedge(cx, cy, r * 0.13, r * 0.76, a0, a1)}" fill="{color}"/>')
    return '\n'.join(parts)


def bubble():
    """对话气泡：圆环（右上断口）+ 左下尾巴，一笔描出。"""
    cx, cy, r = 512, 470, 318
    sw = 58
    # 从断口一侧顺时针绕到尾巴起点
    gap_from, gap_to = -62, -30
    a_tail_start = 118
    a_tail_end = 150
    p1 = arc_path(cx, cy, r, gap_to, a_tail_start)
    tx0, ty0 = pt(cx, cy, r, a_tail_start)
    tip = (262, 862)
    tx1, ty1 = pt(cx, cy, r, a_tail_end)
    p2 = arc_path(cx, cy, r, a_tail_end, 360 + gap_from)
    d = f'{p1} L{tip[0]} {tip[1]} L{tx1:.2f} {ty1:.2f} ' + p2.replace('M', 'L', 1)
    return f'<path d="{d}" fill="none" stroke="{YELLOW}" stroke-width="{sw}" stroke-linecap="round" stroke-linejoin="round"/>', (cx, cy)


def badge(kind):
    cx, cy, r = 792, 792, 172
    s = [f'<circle cx="{cx}" cy="{cy}" r="{r + 26}" fill="{BG}"/>', f'<circle cx="{cx}" cy="{cy}" r="{r}" fill="{BADGE}"/>']
    if kind == 'worker':
        # 鼠标指针
        pts = [(0, 0), (0, 150), (38, 114), (64, 172), (92, 160), (66, 104), (116, 104)]
        ox, oy = cx - 50, cy - 92
        d = 'M' + ' L'.join(f'{ox + x} {oy + y}' for x, y in pts) + ' Z'
        s.append(f'<path d="{d}" fill="{YELLOW}" stroke="{YELLOW}" stroke-width="16" stroke-linejoin="round"/>')
    else:
        # 服务器：三层机柜
        for i in range(3):
            y = cy - 96 + i * 66
            s.append(f'<rect x="{cx - 92}" y="{y}" width="184" height="50" rx="14" fill="{YELLOW}"/>')
            s.append(f'<circle cx="{cx + 58}" cy="{y + 25}" r="9" fill="{BADGE}"/>')
            s.append(f'<rect x="{cx - 70}" y="{y + 19}" width="62" height="12" rx="6" fill="{BADGE}"/>')
    return '\n'.join(s)


def icon_svg(kind, with_bg=True):
    b, (cx, cy) = bubble()
    body = [b, lemon(cx, cy, 214)]
    if kind != 'control':
        body.append(badge(kind))
    bg = f'<rect width="1024" height="1024" rx="230" fill="{BG}"/>' if with_bg else ''
    # 主体整体缩一点，留出系统图标网格的边距
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">{bg}'
            f'<g transform="translate(512 512) scale(0.9) translate(-512 -512)">' + '\n'.join(body) + '</g></svg>')


def run(*cmd):
    subprocess.run(cmd, check=True)


def main():
    os.makedirs(OUT, exist_ok=True)
    tmp = tempfile.mkdtemp()
    for kind, name in [('control', 'limon'), ('worker', 'limon-worker'), ('server', 'limon-server')]:
        svg = icon_svg(kind)
        path = os.path.join(OUT, f'{name}.svg')
        open(path, 'w').write(svg + '\n')
        fg = os.path.join(OUT, f'{name}-foreground.svg')
        open(fg, 'w').write(icon_svg(kind, with_bg=False) + '\n')
        # 各尺寸 PNG
        for n in [16, 32, 48, 64, 128, 256, 512, 1024]:
            run('rsvg-convert', '-w', str(n), '-h', str(n), path, '-o', os.path.join(OUT, f'{name}-{n}.png'))
        # Windows .ico
        pngs = []
        for n in [16, 20, 24, 32, 40, 48, 64, 128, 256]:
            f = os.path.join(tmp, f'{name}-{n}.png')
            run('rsvg-convert', '-w', str(n), '-h', str(n), path, '-o', f)
            pngs.append(f)
        run('magick', *pngs, os.path.join(OUT, f'{name}.ico'))
        # macOS：按系统图标网格留白（824 主体 + 投影）
        body = os.path.join(tmp, f'{name}-body.png')
        run('rsvg-convert', '-w', '824', '-h', '824', path, '-o', body)
        run('magick', '-size', '1024x1024', 'xc:none', '(', body, '-background', 'black', '-shadow', '35x14+0+10', ')', '-geometry', '+82+96', '-composite',
            body, '-geometry', '+100+100', '-composite', '-strip', os.path.join(OUT, f'{name}-macos-1024.png'))
        # 托盘 / 菜单栏用的单色模板图标（只有气泡与切片轮廓）
        print('写入', name)
    # iOS：全出血、不透明（系统自己切圆角）
    ios = icon_svg('control').replace('rx="230"', 'rx="0"')
    open(os.path.join(tmp, 'ios.svg'), 'w').write(ios)
    run('rsvg-convert', '-w', '1024', '-h', '1024', '-b', BG, os.path.join(tmp, 'ios.svg'), '-o', os.path.join(tmp, 'ios.png'))
    run('magick', os.path.join(tmp, 'ios.png'), '-background', BG, '-alpha', 'remove', '-alpha', 'off', os.path.join(OUT, 'limon-ios-1024.png'))
    # 菜单栏模板图标（黑色，系统自动反色）
    b, (cx, cy) = bubble()
    tpl = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024"><g transform="translate(512 512) scale(1.12) translate(-512 -512)">'
           + b.replace(YELLOW, '#000000') + f'<circle cx="{cx}" cy="{cy}" r="150" fill="#000000"/></g></svg>')
    open(os.path.join(OUT, 'tray-template.svg'), 'w').write(tpl + '\n')
    for n in [16, 32, 44, 64]:
        run('rsvg-convert', '-w', str(n), '-h', str(n), os.path.join(OUT, 'tray-template.svg'), '-o', os.path.join(OUT, f'tray-template-{n}.png'))


if __name__ == '__main__':
    main()
