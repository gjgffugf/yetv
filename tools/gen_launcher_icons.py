#!/usr/bin/env python3
"""【第七十八轮】用用户提供的第 2 幅图生成 Android 各密度启动图标。

源图：assets/app_icon_source.png（用户原图裁剪出的 1024² 圆角方形，
深色底 + 淡紫月牙 + 播放圆 + 星点 + 月牙内虚线路径）。
产出：mipmap-{mdpi..xxxhdpi}/ic_launcher.png、ic_launcher_round.png，
自适应前景 drawable/ic_launcher_foreground.png，背景色写进 values/colors.xml。

用法：python3 tools/gen_launcher_icons.py <项目根目录>
"""
import os
import sys

from PIL import Image, ImageDraw

SIZES = {
    'mipmap-mdpi': 48,
    'mipmap-hdpi': 72,
    'mipmap-xhdpi': 96,
    'mipmap-xxhdpi': 144,
    'mipmap-xxxhdpi': 192,
}


def rounded_alpha(size, radius_ratio=0.22):
    m = Image.new('L', (size, size), 0)
    ImageDraw.Draw(m).rounded_rectangle(
        (0, 0, size - 1, size - 1),
        radius=int(size * radius_ratio), fill=255)
    return m


def make_source(raw_path, out_path, size=1024):
    im = Image.open(raw_path).convert('RGB')
    w, h = im.size
    # 中心行/列亮区给出主体圆角方形边界；裁成正方形。
    cx, cy = w // 2, h // 2
    side = 1296
    box = (cx - side // 2, cy - side // 2, cx + side // 2, cy + side // 2)
    im = im.crop(box).resize((size, size), Image.LANCZOS).convert('RGBA')
    im.putalpha(rounded_alpha(size))
    im.save(out_path)
    return im


def round_icon(src, size):
    # 圆形启动器：先用主体深紫铺满圆底，再贴接近原尺寸的图案（不放大、
    # 不裁掉月牙尖），最后按圆遮罩；四角不会露系统底色。
    inner = int(size * 0.96)
    scaled = src.resize((inner, inner), Image.LANCZOS)
    canvas = Image.new('RGBA', (size, size), (21, 8, 54, 255))
    canvas.alpha_composite(scaled, ((size - inner) // 2, (size - inner) // 2))
    mask = Image.new('L', (size, size), 0)
    ImageDraw.Draw(mask).ellipse((0, 0, size - 1, size - 1), fill=255)
    canvas.putalpha(Image.composite(
        canvas.getchannel('A'), Image.new('L', (size, size), 0), mask))
    return canvas


def foreground(src, size=432):
    # 自适应图标 66% 安全区：图案缩到 69% 居中，圆角外由系统遮罩裁掉。
    inner = int(size * 0.69)
    scaled = src.resize((inner, inner), Image.LANCZOS)
    canvas = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    canvas.alpha_composite(scaled, ((size - inner) // 2, (size - inner) // 2))
    return canvas


def main():
    root = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else '.')
    raw = os.path.join(root, 'assets/app_icon_source.png')
    if not os.path.isfile(raw):
        # 也接受外部原始截图路径（第 2 幅图）
        raise SystemExit('缺 assets/app_icon_source.png')
    src_png = os.path.join(root, 'assets/app_icon.png')
    src = make_source(raw, src_png)
    res = os.path.join(root, 'android/app/src/main/res')
    for folder, size in SIZES.items():
        d = os.path.join(res, folder)
        os.makedirs(d, exist_ok=True)
        src.resize((size, size), Image.LANCZOS).save(
            os.path.join(d, 'ic_launcher.png'))
        round_icon(src, size).save(os.path.join(d, 'ic_launcher_round.png'))
    foreground(src).save(os.path.join(res, 'drawable/ic_launcher_foreground.png'))
    colors = os.path.join(res, 'values/colors.xml')
    with open(colors, 'w', encoding='utf-8') as f:
        f.write('<?xml version="1.0" encoding="utf-8"?>\n'
                '<resources>\n'
                '    <!-- 【第七十八轮】与第 2 幅图主体深紫底一致 -->\n'
                '    <color name="ic_launcher_background">#FF150836</color>\n'
                '</resources>\n')
    print('图标已生成：', ', '.join('%s=%d' % kv for kv in SIZES.items()))


if __name__ == '__main__':
    main()
