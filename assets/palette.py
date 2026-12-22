#!/usr/bin/env python3
# 把 assets/palette.json 的颜色写进各处界面代码，再重画图标（图标需要 rsvg-convert 和 Pillow）。
#   python3 assets/palette.py            写入
#   python3 assets/palette.py --check    只检查有没有哪处没同步，不改文件
#   --root 目录                           换一份代码目录（做配色预览时用）
import json, os, re, subprocess, sys

root = sys.argv[sys.argv.index('--root') + 1] if '--root' in sys.argv else os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
check = '--check' in sys.argv
P = json.load(open(os.path.join(root, 'assets/palette.json'), encoding='utf-8'))
B, L, D = P['brand'], P['light'], P['dark']
stale = []


def put(text, pattern, value, count=1):
    # pattern 的第 1、2 组是要保留的前后文，中间换成 value
    out, n = re.subn(pattern, lambda m: m.group(1) + value + m.group(2), text)
    if n != count: raise SystemExit('找不到要换的颜色（%d 处，应为 %d）：%s' % (n, count, pattern))
    return out


def edit(path, fn):
    p = os.path.join(root, path)
    old = open(p, encoding='utf-8', newline='').read()
    new = fn(old)
    if new == old: return
    stale.append(path)
    if not check: open(p, 'w', encoding='utf-8', newline='').write(new)


def cs(c): return '0x' + c[1:].upper()


def kit_art(s):   # 托盘和脚本窗口里那份一样的 C#
    for name, key in (('LogoOn', 'base'), ('LogoInk', 'ink'), ('LogoDot', 'terminus')):
        s = put(s, r'(\b' + name + r' = C\()0x[0-9A-F]{6}(\))', cs(B[key]))
    for fn, t in (('Dark', D), ('Light', L)):
        head, body, tail = re.fullmatch(r'(?s)(.*public static Palette ' + fn + r'\(\)\s*\{)(.*?)(return p;.*)', s).groups()
        for name, v in (('Accent', t['accent']), ('Fill', t['fill']), ('OnFill', t['onFill']), ('HeadOn', t['head']),
                        ('HeadInk', B['ink']), ('Terminus', B['terminus'])):
            body = put(body, r'(\bp\.' + name + r' = C\()0x[0-9A-F]{6}(\))', cs(v))
        s = head + body + tail
    return s


def swift(s):
    for name, v in (('on', B['base']), ('ink', B['ink']), ('terminus', B['terminus'])):
        s = put(s, r'(static let ' + name + r' = NSColor\(rgb: )0x[0-9A-F]{6}(\))', cs(v))
    for name in ('fill', 'onFill', 'accent'):
        s = put(s, r'(static let ' + name + r' = dynamic\()light: 0x[0-9A-F]{6}, dark: 0x[0-9A-F]{6}(\))', 'light: %s, dark: %s' % (cs(L[name]), cs(D[name])))
    return s


def panel(s):   # zashboard 主题
    for scheme, t in (('light', L), ('dark', D)):
        head, body, tail = re.fullmatch(r"(?s)(.*var " + scheme + r" = theme\()(.*?)(\}\);.*)", s).groups()
        for name, v in (('primary', t['panel']), ('primary-content', t['onPanel']), ('secondary', B['terminus']), ('secondary-content', B['onTerminus']), ('accent', t['panel']),
                        ('accent-content', t['onPanel']), ('info', t['panel']), ('info-content', t['onPanel'])):
            body = put(body, r"('" + name + r"': ')#[0-9a-f]{6}(')", v.lower())
        s = head + body + tail
    return s


edit('tray/MihomoTray.cs', kit_art)
edit('scripts/kit-ui.ps1', kit_art)
edit('macos/menubar/MihomoBar.swift', swift)
edit('scripts/panel-branding.ps1', panel)


def css():   # 助手网页（kit/web）的颜色变量，页面里只用变量，不写死颜色
    def block(t): return ''.join('  --%s: %s;\n' % (k, v.lower()) for k, v in (
        ('accent', t['accent']), ('fill', t['fill']), ('on-fill', t['onFill']), ('head', t['head']), ('head-ink', B['ink']),
        ('terminus', B['terminus']), ('on-terminus', B['onTerminus'])))
    return ('/* 由 assets/palette.py 按 assets/palette.json 生成，不要手改 */\n:root {\n' + block(L) + '}\n'
            '@media (prefers-color-scheme: dark) {\n:root:not([data-theme=light]) {\n' + block(D) + '}\n}\n:root[data-theme=dark] {\n' + block(D) + '}\n')


def generated(path, text):
    p = os.path.join(root, path)
    if os.path.exists(p) and open(p, encoding='utf-8').read() == text: return
    stale.append(path)
    if not check: open(p, 'w', encoding='utf-8', newline='\n').write(text)


generated('kit/web/palette.css', css())
for svg in ('assets/icon/app.svg', 'assets/icon/app-small.svg', 'panel-icon.svg'):
    s = open(os.path.join(root, svg), encoding='utf-8').read()
    if not all(c in s for c in ((B['base'],) if 'small' in svg else (B['top'], B['bottom'])) + (B['ink'], B['terminus'])): stale.append(svg)
if check:
    generated('kit/web/icon.svg', open(os.path.join(root, 'assets/icon/app.svg'), encoding='utf-8').read())
    if stale: raise SystemExit('这些文件的颜色和 assets/palette.json 不一致，运行 python3 assets/palette.py：' + '、'.join(stale))
    print('颜色一致')
else:
    subprocess.run([sys.executable, os.path.join(root, 'assets/icon/build.py')], check=True)
    generated('kit/web/icon.svg', open(os.path.join(root, 'assets/icon/app.svg'), encoding='utf-8').read())
    print('已写入：' + ('、'.join(stale) or '没有变化'))
