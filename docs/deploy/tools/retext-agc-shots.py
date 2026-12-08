#!/usr/bin/env python3
"""在已生成的 AGC 手机竖版成品图上重绘文字，调整文字块的垂直位置。

用途：当原始带壳截图已丢失、但成品图仍在时，无损调整文字位置。
原理：AGC 竖版是「渐变背景 + 顶部文字 + 居中手机图」三层叠加，
      文字区（y < 0.30H）与手机图（y >= 0.315H）不重叠。
      先用完全一致的渐变覆盖文字区，再按 shots-config.json 在新位置重绘。

用法：
    python retext-agc-shots.py --shots <成品图目录> --config <shots-config.json>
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

# 与 render_agc_phone 保持一致
TEXT_TOP_RATIO = 0.094
TEXT_COVER_BOTTOM_RATIO = 0.30     # 手机图顶边在 0.315H，覆盖到此之前不碰手机
FONT_SIZE_BRAND = 40
FONT_SIZE_TITLE = 82
FONT_SIZE_SUB = 34
STEP_TITLE = 0.042
STEP_TITLE2 = 0.050
STEP_SUB = 0.036


def main() -> int:
    ap = argparse.ArgumentParser(description='重绘 AGC 竖版文字位置')
    ap.add_argument('--shots', required=True, help='成品图目录')
    ap.add_argument('--config', required=True, help='shots-config.json')
    args = ap.parse_args()

    outdir = os.path.abspath(args.shots)
    with open(args.config, encoding='utf-8') as f:
        items = json.load(f)

    for item in items:
        stem = os.path.splitext(item['file'])[0]
        p = os.path.join(outdir, f'{stem}_agc.png')
        if not os.path.exists(p):
            print(f'  [跳过] 缺图: {p}')
            continue

        im = Image.open(p).convert('RGB')
        W, H = im.size
        bg = maker.vertical_gradient((W, H), maker.BG_TOP, maker.BG_BOTTOM)

        # 1) 覆盖旧文字区（背景渐变与生成时完全一致，无接缝）
        cover_y = int(H * TEXT_COVER_BOTTOM_RATIO)
        im.paste(bg.crop((0, 0, W, cover_y)), (0, 0))

        # 2) 在新位置重绘文字
        d = ImageDraw.Draw(im)
        blue_first = item.get('tone', 'gray-first') == 'blue-first'
        c_first, c_second = ((maker.BRAND_BLUE, maker.TITLE_DARK) if blue_first
                             else (maker.TITLE_DARK, maker.BRAND_BLUE))
        y = int(H * TEXT_TOP_RATIO)
        maker.text(d, (W // 2, y), item.get('brand', 'UBAA'),
                   maker.font(maker.FONT_BOLD, FONT_SIZE_BRAND), maker.BRAND_BLUE)
        y += int(H * STEP_TITLE)
        maker.text(d, (W // 2, y), item['title'],
                   maker.font(maker.FONT_BOLD, FONT_SIZE_TITLE), c_first)
        y += int(H * STEP_TITLE2)
        maker.text(d, (W // 2, y), item['title2'],
                   maker.font(maker.FONT_BOLD, FONT_SIZE_TITLE), c_second)
        y += int(H * STEP_SUB)
        maker.text(d, (W // 2, y), item['subtitle'],
                   maker.font(maker.FONT_REG, FONT_SIZE_SUB), maker.SUB_GRAY)

        im.save(p, 'PNG', optimize=True)
        print(f'  {p}  ({W}x{H}) 文字下移 {int(H*0.046)}px')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
