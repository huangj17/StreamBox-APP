"""从 assets/icon.png 生成带留白的图标 / 启动页 logo。

更新 Logo 后在 client/ 下运行：
    python3 tool/make_logo_variants.py
    dart run flutter_launcher_icons
    dart run flutter_native_splash:create

- icon_ios.png：iOS 桌面图标。系统把整张图铺满圆角方块，logo 占 62%。
- icon_launch.png：iOS 与 Android 11 及以下启动页。生成器按 4 倍图处理，
  1024px 画布显示为 256pt，logo 高 44%，约 112pt。
- icon_splash.png：Android 12+ 启动页。1152px 画布显示为 240dp（可见圆 160dp），
  logo 高 42%，约 100dp。
"""

from pathlib import Path

from PIL import Image

ASSETS = Path(__file__).resolve().parent.parent / "assets"

VARIANTS = {
    "icon_ios.png": (1024, 0.62),
    "icon_launch.png": (1024, 0.44),
    "icon_splash.png": (1152, 0.42),
}


def main() -> None:
    source = Image.open(ASSETS / "icon.png").convert("RGBA")
    logo = source.crop(source.getchannel("A").getbbox())
    for name, (canvas, ratio) in VARIANTS.items():
        scale = canvas * ratio / max(logo.size)
        size = (round(logo.width * scale), round(logo.height * scale))
        resized = logo.resize(size, Image.LANCZOS)
        out = Image.new("RGBA", (canvas, canvas), (0, 0, 0, 0))
        out.paste(resized, ((canvas - size[0]) // 2, (canvas - size[1]) // 2), resized)
        out.save(ASSETS / name)
        print(f"{name}: {canvas}px, logo {size[0]}x{size[1]}")


if __name__ == "__main__":
    main()
