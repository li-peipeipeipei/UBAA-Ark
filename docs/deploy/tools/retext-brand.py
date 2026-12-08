#!/usr/bin/env python3
"""在已生成的商店介绍图上无损改品牌字样。

背景：原始带壳截图已丢失，但成品图是「渐变背景 + 文字 + 设备图」三层叠加，
文字区与设备图不重叠。用与生成时完全一致的渐变覆盖文字区后按原参数重绘，
设备图像素完全不触碰。

支持三套版式，参数与 make-appstore-shots.py 一一对应：
    appstore : 1290x2796  竖版，文字在顶部居中，设备图 y>=0.178H
    agc      : 1080x1920  竖版，文字在顶部居中，设备图 y>=0.315H
    tablet   : 1920x1280  横版，文字在左侧，平板图 x>=0.34W

用法：
    python retext-brand.py --layout appstore --shots <dir> --config <json>
    python retext-brand.py --layout agc      --shots <dir> --config <json>
    python retext-brand.py --layout tablet   --shots <dir> --config <json>
"""
import argparse
import importlib.util
import json
import os

from PIL import Image, ImageDraw

HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location(
    'maker', os.path.join(HERE, 'make-appstore-shots.py'))
maker = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(maker)


def colors(item):
    blue_first = item.get('tone', 'gray-first') == 'blue-first'
    return ((maker.BRAND_BLUE, maker.TITLE_DARK) if blue_first
            else (maker.TITLE_DARK, maker.BRAND_BLUE))


def retext_appstore(item, p):
    im = Image.open(p).convert('RGB')
    W, H = im.size
    bg = maker.vertical_gradient((W, H), maker.BG_TOP, maker.BG_BOTTOM)
    cover_y = int(H * 0.172)                      # 设备图顶边 0.178H，无阴影
    im.paste(bg.crop((0, 0, W, cover_y)), (0, 0))

    d = ImageDraw.Draw(im)
    c_first, c_second = colors(item)
    y = int(H * 0.043)
    maker.text(d, (W // 2, y), item.get('brand', 'UBAA'),
               maker.font(maker.FONT_BOLD, 46), maker.BRAND_BLUE)
    y += int(H * 0.030)
    maker.text(d, (W // 2, y), item['title'],
               maker.font(maker.FONT_BOLD, 100), c_first)
    y += int(H * 0.036)
    maker.text(d, (W // 2, y), item['title2'],
               maker.font(maker.FONT_BOLD, 100), c_second)
    y += int(H * 0.037)
    maker.text(d, (W // 2, y), item['subtitle'],
               maker.font(maker.FONT_REG, 42), maker.SUB_GRAY)
    im.save(p, 'PNG', optimize=True)
    return W, H


def retext_agc(item, p):
    im = Image.open(p).convert('RGB')
    W, H = im.size
    bg = maker.vertical_gradient((W, H), maker.BG_TOP, maker.BG_BOTTOM)
    cover_y = int(H * 0.300)                      # 设备图顶边 0.315H
    im.paste(bg.crop((0, 0, W, cover_y)), (0, 0))

    d = ImageDraw.Draw(im)
    c_first, c_second = colors(item)
    y = int(H * 0.094)                            # 与当前 render_agc_phone 一致
    maker.text(d, (W // 2, y), item.get('brand', 'UBAA'),
               maker.font(maker.FONT_BOLD, 40), maker.BRAND_BLUE)
    y += int(H * 0.042)
    maker.text(d, (W // 2, y), item['title'],
               maker.font(maker.FONT_BOLD, 82), c_first)
    y += int(H * 0.050)
    maker.text(d, (W // 2, y), item['title2'],
               maker.font(maker.FONT_BOLD, 82), c_second)
    y += int(H * 0.036)
    maker.text(d, (W // 2, y), item['subtitle'],
               maker.font(maker.FONT_REG, 34), maker.SUB_GRAY)
    im.save(p, 'PNG', optimize=True)
    return W, H


def retext_tablet(item, p):
    im = Image.open(p).convert('RGB')
    W, H = im.size
    bg = maker.horizontal_gradient((W, H), maker.BG_TOP, maker.BG_BOTTOM)
    cover_x = int(W * 0.335)                      # 平板图左边约 0.34W
    im.paste(bg.crop((0, 0, cover_x, H)), (0, 0))

    d = ImageDraw.Draw(im)
    c_first, c_second = colors(item)
    text_w = int(W * 0.235)
    x = int(W * 0.055)
    y = int(H * 0.295)
    d.text((x, y), item.get('brand', 'UBAA'),
           font=maker.font(maker.FONT_BOLD, 42), fill=maker.BRAND_BLUE)
    y += int(H * 0.13)
    d.text((x, y), item['title'],
           font=maker.font(maker.FONT_BOLD, 58), fill=c_first)
    y += int(H * 0.115)
    d.text((x, y), item['title2'],
           font=maker.font(maker.FONT_BOLD, 58), fill=c_second)
    y += int(H * 0.085)
    sub_font = maker.font(maker.FONT_REG, 32)
    for line in maker.wrap_text(d, item['subtitle'], sub_font, text_w):
        d.text((x, y), line, font=sub_font, fill=maker.SUB_GRAY)
        y += int(32 * 1.5)
    im.save(p, 'PNG', optimize=True)
    return W, H


LAYOUTS = {
    'appstore': (retext_appstore, '_appstore.png'),
    'agc': (retext_agc, '_agc.png'),
    'tablet': (retext_tablet, '_tablet.png'),
}


def main() -> int:
    ap = argparse.ArgumentParser(description='无损改商店图的品牌字样')
    ap.add_argument('--layout', required=True, choices=list(LAYOUTS))
    ap.add_argument('--shots', required=True, help='成品图目录')
    ap.add_argument('--config', required=True, help='配置 JSON')
    args = ap.parse_args()

    fn, suffix = LAYOUTS[args.layout]
    outdir = os.path.abspath(args.shots)
    with open(args.config, encoding='utf-8') as f:
        items = json.load(f)

    n = 0
    for item in items:
        stem = os.path.splitext(item['file'])[0]
        p = os.path.join(outdir, stem + suffix)
        if not os.path.exists(p):
            print(f'  [跳过] 缺图: {p}')
            continue
        W, H = fn(item, p)
        print(f'  {os.path.basename(p)}  {W}x{H}  brand={item.get("brand")}')
        n += 1
    print(f'\n完成：{n} 张')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
