"""NAV-11: the bundled sprite holds every image the style names (shields, POI glyphs, one-way arrow), 1x and 2x alike."""
import json
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[1] / "app/Lowbridge/Lowbridge"
SPRITES = ROOT / "MapAssets/sprites"
STYLE = (ROOT / "MapStyle.swift").read_text()


def index(suffix):
    return json.loads((SPRITES / f"light{suffix}.json").read_text())


def test_shields_and_night_copies_exist():
    for suffix in ("", "@2x"):
        idx = index(suffix)
        for kind in ("US:I", "US:US", "US:state", "generic_shield"):
            for n in range(1, 6):
                assert f"{kind}-{n}char" in idx and f"night-{kind}-{n}char" in idx, (suffix, kind, n)


def test_every_poi_icon_in_the_style_is_an_sdf_image():
    icons = set(re.findall(r'icon: "(poi-[a-z]+)"', STYLE)) | {"oneway"}
    assert len(icons) >= 14
    for suffix in ("", "@2x"):
        idx = index(suffix)
        for name in icons:
            assert idx[name].get("sdf") is True, (suffix, name)


def test_sprite_pngs_cover_their_index():
    from PIL import Image
    for suffix in ("", "@2x"):
        im = Image.open(SPRITES / f"light{suffix}.png")
        for name, v in index(suffix).items():
            assert v["x"] + v["width"] <= im.width and v["y"] + v["height"] <= im.height, (suffix, name)


def test_glyph_range_for_okina():
    for font in ("NotoSansRegular", "NotoSansMedium"):
        assert (ROOT / "MapAssets/glyphs" / font / "512-767.pbf").stat().st_size > 100
