#!/usr/bin/env python3
"""生成 Limon 三个应用的图标（深色底，LemonIT 黄绿配色）。

    python3 scripts/brand/gen-brand.py

主体：柠檬宝宝（圆滚滚的柠檬果，头顶一根绿色闪电嫩芽，大眼睛、绿腮红、小微笑）。
Limon Worker 右下角加「鼠标指针」角标，Limon Server 加「服务器」角标。
另出透明底的吉祥物 limon-mascot.svg / limon-mascot-<尺寸>.png，界面里展示宝宝用。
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
# 图标主体（含角标）相对 1024 画布的缩放；安卓自适应图标在 control/android/scripts/gen_icon.py 里再按安全区缩一次
ART_SCALE = 0.74


# 主体：柠檬宝宝（圆滚滚的柠檬果，头顶一根绿色闪电嫩芽，大眼睛、绿腮红、小微笑）。
# 只用 path / circle，安卓 VectorDrawable 转换脚本（control/android/scripts/gen_icon.py）按 data-role 处理：
#   body 主体剪影（单色图标里保留）、hole 在单色图标里挖空、face / shine 只在彩色图标里出现
CX, CY = 512, 606
TILT = -18


def ellipse_path(cx, cy, rx, ry, rot=0.0, steps=120):
    c, s_ = math.cos(math.radians(rot)), math.sin(math.radians(rot))
    pts = []
    for i in range(steps):
        t = 2 * math.pi * i / steps
        x, y = rx * math.cos(t), ry * math.sin(t)
        pts.append((cx + x * c - y * s_, cy + x * s_ + y * c))
    return 'M' + ' L'.join(f'{x:.2f} {y:.2f}' for x, y in pts) + ' Z'


def rot_pt(x, y, deg=TILT):
    c, s_ = math.cos(math.radians(deg)), math.sin(math.radians(deg))
    dx, dy = x - CX, y - CY
    return CX + dx * c - dy * s_, CY + dx * s_ + dy * c


def bolt_d(pts):
    return 'M' + ' L'.join(f'{x} {y}' for x, y in pts) + ' Z'


SPROUT = [(560, 146), (470, 276), (526, 276), (500, 366), (598, 240), (542, 240)]


def eyes():
    er = 46
    return [(440, CY - 30, er), (584, CY - 30, er)]


def lemon_baby():
    parts = []
    rx, ry = 318, 262
    # 嫩芽在身体后面
    parts.append(f'<path data-role="body" d="{bolt_d(SPROUT)}" fill="{GREEN}" stroke="{GREEN}" stroke-width="34" stroke-linejoin="round"/>')
    for sx in (-1, 1):
        nx, ny = rot_pt(CX + sx * 322, CY)
        parts.append(f'<path data-role="body" d="{ellipse_path(nx, ny, 46, 40, TILT)}" fill="{YELLOW}"/>')
    parts.append(f'<path data-role="body" d="{ellipse_path(CX, CY, rx, ry, TILT)}" fill="{YELLOW}"/>')
    # 高光
    a = rot_pt(300, CY - 150)
    b = rot_pt(360, CY - 220)
    c = rot_pt(450, CY - 238)
    parts.append(f'<path data-role="shine" d="M{a[0]:.1f} {a[1]:.1f} Q{b[0]:.1f} {b[1]:.1f} {c[0]:.1f} {c[1]:.1f}" fill="none" stroke="#FFF29A" stroke-width="26" stroke-linecap="round"/>')
    # 五官
    for ex, ey, er in eyes():
        parts.append(f'<path data-role="hole" d="{ellipse_path(ex, ey, er * 0.82, er)}" fill="{BG}"/>')
        parts.append(f'<circle data-role="face" cx="{ex + er * 0.28:.1f}" cy="{ey - er * 0.38:.1f}" r="{er * 0.3:.1f}" fill="#FFFFFF"/>')
        parts.append(f'<circle data-role="face" cx="{ex - er * 0.25:.1f}" cy="{ey + er * 0.35:.1f}" r="{er * 0.12:.1f}" fill="#FFFFFF"/>')
    (ex1, ey, er), (ex2, _, _) = eyes()
    for bx in (ex1 - er * 1.25, ex2 + er * 1.25):
        parts.append(f'<path data-role="face" d="{ellipse_path(bx, ey + er * 1.25, er * 0.62, er * 0.38)}" fill="{GREEN}"/>')
    mx, my, mw = (ex1 + ex2) / 2, ey + 80, 34
    parts.append(f'<path data-role="face" d="M{mx - mw:.1f} {my:.1f} Q{mx:.1f} {my + mw * 0.9:.1f} {mx + mw:.1f} {my:.1f}" fill="none" stroke="{BG}" stroke-width="{mw * 0.42:.1f}" stroke-linecap="round"/>')
    return '\n'.join(parts)


def badge(kind):
    # 角标放在右下角，避开宝宝的腮红；内容按 172 半径画，整体缩到 150
    cx, cy, r = 820, 820, 172
    k = 150 / r
    s = [f'<g transform="translate({cx} {cy}) scale({k:.4f}) translate({-cx} {-cy})">',
         f'<circle cx="{cx}" cy="{cy}" r="{r + 26}" fill="{BG}"/>', f'<circle cx="{cx}" cy="{cy}" r="{r}" fill="{BADGE}"/>']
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
    s.append('</g>')
    return '\n'.join(s)


def icon_svg(kind, with_bg=True):
    body = [lemon_baby()]
    if kind != 'control':
        body.append(badge(kind))
    bg = f'<rect width="1024" height="1024" rx="230" fill="{BG}"/>' if with_bg else ''
    # 主体整体缩小，四周留出内边距：柠檬（含嫩芽、两头）外框约占图标边长的 53%，与 Lemi / Lemon Note 的留白一致
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">{bg}'
            f'<g transform="translate(512 512) scale({ART_SCALE}) translate(-512 -512)">' + '\n'.join(body) + '</g></svg>')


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
    # 吉祥物：透明底的柠檬宝宝（界面里用：头像、空白页、登录页等），裁到内容的正方形
    mascot = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="102 92 820 820">' + lemon_baby() + '</svg>')
    mp = os.path.join(OUT, 'limon-mascot.svg')
    open(mp, 'w').write(mascot + '\n')
    for n in [32, 48, 64, 96, 128, 192, 256, 512]:
        run('rsvg-convert', '-w', str(n), '-h', str(n), mp, '-o', os.path.join(OUT, f'limon-mascot-{n}.png'))
    # iOS：全出血、不透明（系统自己切圆角）
    ios = icon_svg('control').replace('rx="230"', 'rx="0"')
    open(os.path.join(tmp, 'ios.svg'), 'w').write(ios)
    run('rsvg-convert', '-w', '1024', '-h', '1024', '-b', BG, os.path.join(tmp, 'ios.svg'), '-o', os.path.join(tmp, 'ios.png'))
    run('magick', os.path.join(tmp, 'ios.png'), '-background', BG, '-alpha', 'remove', '-alpha', 'off', os.path.join(OUT, 'limon-ios-1024.png'))
    # 菜单栏模板图标（黑色剪影，眼睛挖空；系统自动反色）
    holes = ''.join(f'<path d="{ellipse_path(ex, ey, er * 0.82, er)}" fill="#000"/>' for ex, ey, er in eyes())
    tpl = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024"><defs><mask id="m"><rect width="1024" height="1024" fill="#fff"/>{holes}</mask></defs>'
           f'<g transform="translate(512 512) scale(1.12) translate(-512 -512)" mask="url(#m)">'
           f'<path d="{bolt_d(SPROUT)}" fill="#000" stroke="#000" stroke-width="34" stroke-linejoin="round"/>'
           + ''.join(f'<path d="{ellipse_path(*rot_pt(CX + sx * 322, CY), 46, 40, TILT)}" fill="#000"/>' for sx in (-1, 1))
           + f'<path d="{ellipse_path(CX, CY, 318, 262, TILT)}" fill="#000"/></g></svg>')
    open(os.path.join(OUT, 'tray-template.svg'), 'w').write(tpl + '\n')
    for n in [16, 32, 44, 64]:
        run('rsvg-convert', '-w', str(n), '-h', str(n), os.path.join(OUT, 'tray-template.svg'), '-o', os.path.join(OUT, f'tray-template-{n}.png'))


if __name__ == '__main__':
    main()
