#!/usr/bin/env python3
"""隨口 Windows 版的圖示（docs/dictation.md §12）：從 Resources/Suikou/IconSource/suikou-icon-1024.png 做
windows/src/Shiyin.App/Assets/Suikou 的 Suikou.ico 和 Suikou.png（通知用）。系統匣「麥克風暫停中」的 MicPaused.ico 在 make-mic-paused-icon.py 加 --suikou 產生。

原圖是照 macOS 的格線放的（四周留白、有陰影），Windows 的圖示要滿一點：裁掉留白。32 px 以下整張縮小時泡泡裡的線會糊成一團，
改成只裁泡泡那一塊，再套一次圓角。需要 Pillow：
    python3 scripts/suikou/make-windows-icon.py
"""
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "windows/src/Shiyin.App/Assets/Suikou"
SIZES = [16, 20, 24, 32, 40, 48, 64, 128, 256]
PLATE = (100, 100, 924, 924)      # 圓角方塊（macOS 格線的 824 方塊）
BUBBLE = (190, 190, 834, 834)     # 泡泡和一點邊
SMALL = 32


def rounded(im: Image.Image, size: int, inset: float) -> Image.Image:
    """縮到 size，四周留 inset（比例），套圓角"""
    s = size * 8
    pad = round(s * inset)
    box = s - 2 * pad
    canvas = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    mask = Image.new("L", (box, box), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, box - 1, box - 1], radius=box * 0.22, fill=255)
    plate = im.resize((box, box), Image.LANCZOS)
    canvas.paste(plate, (pad, pad), mask)
    # 米白的底在淺色工作列上會跟背景混在一起：描一圈淡淡的邊
    ImageDraw.Draw(canvas).rounded_rectangle([pad, pad, pad + box - 1, pad + box - 1], radius=box * 0.22,
                                             outline=(0xC9, 0xC0, 0xB3, 255), width=max(8, round(s * 0.012)))
    return canvas.resize((size, size), Image.LANCZOS)


source = Image.open(ROOT / "Resources/Suikou/IconSource/suikou-icon-1024.png").convert("RGBA")
flat = Image.new("RGBA", source.size, (0xF1, 0xEE, 0xE6, 255))   # 圓角外面透明的地方補成同一個米白
flat.alpha_composite(source)
OUT.mkdir(parents=True, exist_ok=True)
images = [rounded(flat.crop(BUBBLE if n <= SMALL else PLATE), n, 0 if n <= SMALL else 0.03) for n in SIZES]
images[-1].save(OUT / "Suikou.ico", format="ICO", sizes=[(n, n) for n in SIZES], append_images=images[:-1])
images[-1].save(OUT / "Suikou.png")

