#!/usr/bin/env python3
"""Generates the original ColorOSIcons icon set (light + dark) as SVG, then PNG.

Usage:  python3 tools/gen_icons.py
Needs:  python3 + playwright (chromium) only for the PNG step.

Output: layout/Library/ColorOSIcons/Pack/{light,dark}/<bundleID>.png (512x512, square,
        no rounding - the tweak clips them to the icon shape).
"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SVG_DIR = ROOT / "tools" / "svg"
PACK = ROOT / "layout" / "Library" / "ColorOSIcons" / "Pack"
PREVIEW = ROOT / "docs" / "preview.png"

DARK_TILE = ("#34353B", "#17171B")
NEUTRAL_DARK_LIGHT = ("#3A3D45", "#1B1D22")


# ---------------------------------------------------------------- glyphs
# m: F = main glyph color, H = hole color (same gradient as the tile -> exact cut-outs),
#    dark = bool, A = accent color of the app.

def g_phone(m):
    # Telephone handset: shallow arched handle, two wide rounded pads, rotated 45 deg.
    F = m["F"]
    return (f'<g transform="translate(512 512) rotate(45) scale(1.08) translate(-512 -470)">'
            f'<path d="M 262 450 C 262 600 762 600 762 450" fill="none" stroke="{F}" stroke-width="140"/>'
            f'<rect x="172" y="290" width="190" height="270" rx="66" fill="{F}"/>'
            f'<rect x="662" y="290" width="190" height="270" rx="66" fill="{F}"/>'
            f'</g>')


def g_messages(m):
    F = m["F"]
    return (f'<ellipse cx="512" cy="470" rx="340" ry="262" fill="{F}"/>'
            f'<path d="M 250 640 L 190 800 L 410 700 Z" fill="{F}" stroke="{F}" stroke-width="30" stroke-linejoin="round"/>')


def needle(cx, cy, size, top, bottom, rot=45):
    s = size
    return (f'<g transform="rotate({rot} {cx} {cy})">'
            f'<polygon points="{cx},{cy-s} {cx+s*0.2},{cy} {cx-s*0.2},{cy}" fill="{top}"/>'
            f'<polygon points="{cx},{cy+s} {cx+s*0.2},{cy} {cx-s*0.2},{cy}" fill="{bottom}"/></g>')


def g_safari(m):
    F = m["F"]
    ticks = "".join(
        f'<line x1="512" y1="170" x2="512" y2="{210 if i % 3 else 235}" stroke="{F}" stroke-width="26" '
        f'stroke-linecap="round" transform="rotate({i*30} 512 512)" opacity="0.8"/>' for i in range(12))
    return (f'<circle cx="512" cy="512" r="350" fill="none" stroke="{F}" stroke-width="40"/>{ticks}'
            + needle(512, 512, 250, "#FF4D4F", F))


def g_camera(m):
    F, H = m["F"], m["H"]
    return (f'<rect x="150" y="330" width="724" height="450" rx="100" fill="{F}"/>'
            f'<rect x="372" y="250" width="280" height="130" rx="50" fill="{F}"/>'
            f'<circle cx="512" cy="560" r="160" fill="{H}"/><circle cx="512" cy="560" r="105" fill="{F}"/>'
            f'<circle cx="745" cy="440" r="28" fill="{H}"/>')


def g_photos(m):
    F = m["F"]
    sun = "#FFC93C"
    return (f'<circle cx="690" cy="330" r="82" fill="{sun}"/>'
            f'<polygon points="170,790 430,380 590,620 700,470 860,790" fill="{F}" stroke="{F}" '
            f'stroke-width="36" stroke-linejoin="round"/>')


def g_settings(m):
    F, H = m["F"], m["H"]
    teeth = "".join(
        f'<rect x="452" y="170" width="120" height="150" rx="34" fill="{F}" transform="rotate({k*45} 512 512)"/>'
        for k in range(8))
    return f'{teeth}<circle cx="512" cy="512" r="290" fill="{F}"/><circle cx="512" cy="512" r="125" fill="{H}"/>'


def g_mail(m):
    F, H = m["F"], m["H"]
    return (f'<rect x="150" y="270" width="724" height="484" rx="96" fill="{F}"/>'
            f'<path d="M 190 340 L 512 590 L 834 340" fill="none" stroke="{H}" stroke-width="46" '
            f'stroke-linecap="round" stroke-linejoin="round"/>')


def g_calendar(m):
    dot = "#FFFFFF" if m["dark"] else "#3A3A40"
    dots = "".join(
        f'<circle cx="{x}" cy="{y}" r="38" fill="{"#FF3B30" if (x, y) == (704, 780) else dot}"/>'
        for y in (480, 630, 780) for x in (320, 512, 704))
    return ('<path d="M 190 310 a 120 120 0 0 1 120 -120 H 714 a 120 120 0 0 1 120 120 V 360 H 190 Z" fill="#FF3B30"/>'
            + dots)


def g_clock(m):
    ring = "#4C9BFF"
    return (f'<circle cx="512" cy="512" r="320" fill="none" stroke="{ring}" stroke-width="64"/>'
            f'<line x1="512" y1="512" x2="512" y2="300" stroke="#FFFFFF" stroke-width="44" stroke-linecap="round"/>'
            f'<line x1="512" y1="512" x2="660" y2="590" stroke="#FFFFFF" stroke-width="44" stroke-linecap="round"/>'
            f'<circle cx="512" cy="512" r="32" fill="{ring}"/>')


def cloud(fill, ox=0, oy=0):
    return (f'<g transform="translate({ox} {oy})" fill="{fill}">'
            f'<circle cx="380" cy="640" r="125"/><circle cx="560" cy="560" r="170"/><circle cx="735" cy="650" r="115"/>'
            f'<rect x="380" y="640" width="355" height="125"/><rect x="380" y="640" width="1" height="1"/></g>')


def g_weather(m):
    cl = "#FFFFFF" if not m["dark"] else "#8CC8FF"
    return (f'<circle cx="360" cy="390" r="150" fill="#FFC93C"/>' + cloud(cl, 0, 30))


def g_files(m):
    F = m["F"]
    return (f'<path d="M 170 330 a 70 70 0 0 1 70 -70 H 400 l 96 96 H 784 a 70 70 0 0 1 70 70 V 700 '
            f'a 70 70 0 0 1 -70 70 H 240 a 70 70 0 0 1 -70 -70 Z" fill="{F}" opacity="0.6"/>'
            f'<rect x="170" y="420" width="684" height="350" rx="72" fill="{F}"/>')


def g_calculator(m):
    c = "#FFFFFF" if m["dark"] else "#3A3A40"
    s = f'stroke="{c}" stroke-width="38" stroke-linecap="round"'
    return (f'<line x1="265" y1="340" x2="415" y2="340" {s}/><line x1="340" y1="265" x2="340" y2="415" {s}/>'
            f'<line x1="610" y1="340" x2="760" y2="340" {s}/>'
            f'<line x1="285" y1="625" x2="395" y2="735" {s}/><line x1="395" y1="625" x2="285" y2="735" {s}/>'
            f'<circle cx="685" cy="685" r="115" fill="#FF9F0A"/>'
            f'<line x1="635" y1="660" x2="735" y2="660" stroke="#fff" stroke-width="34" stroke-linecap="round"/>'
            f'<line x1="635" y1="712" x2="735" y2="712" stroke="#fff" stroke-width="34" stroke-linecap="round"/>')


def g_music(m):
    F = m["F"]
    return (f'<ellipse cx="400" cy="720" rx="118" ry="90" fill="{F}" transform="rotate(-20 400 720)"/>'
            f'<rect x="478" y="290" width="58" height="440" fill="{F}"/>'
            f'<path d="M 536 290 C 630 345 770 360 770 540 C 710 450 630 440 536 425 Z" fill="{F}"/>')


def g_notes(m):
    F = m["F"]
    s = f'stroke="{F}" stroke-width="46" stroke-linecap="round"'
    return (f'<line x1="260" y1="360" x2="764" y2="360" {s}/><line x1="260" y1="512" x2="764" y2="512" {s}/>'
            f'<line x1="260" y1="664" x2="560" y2="664" {s}/>')


def g_maps(m):
    F, H = m["F"], m["H"]
    return (f'<path d="M 512 850 C 420 730 312 610 312 440 a 200 200 0 0 1 400 0 C 712 610 604 730 512 850 Z" fill="{F}"/>'
            f'<circle cx="512" cy="440" r="82" fill="{H}"/>')


def g_contacts(m):
    F = m["F"]
    return (f'<circle cx="512" cy="380" r="135" fill="{F}"/>'
            f'<path d="M 232 810 C 232 640 362 565 512 565 C 662 565 792 640 792 810 Z" fill="{F}"/>')


def g_reminders(m):
    F = m["F"]
    return (f'<circle cx="512" cy="512" r="290" fill="none" stroke="{F}" stroke-width="56"/>'
            f'<path d="M 370 520 L 475 625 L 665 405" fill="none" stroke="{F}" stroke-width="72" '
            f'stroke-linecap="round" stroke-linejoin="round"/>')


def g_appstore(m):
    F = m["F"]
    s = f'stroke="{F}" stroke-width="76" stroke-linecap="round" stroke-linejoin="round" fill="none"'
    return (f'<path d="M 330 780 L 512 262 L 694 780" {s}/>'
            f'<line x1="372" y1="610" x2="652" y2="610" {s}/>')


def g_wallet(m):
    front = "#4C9BFF" if not m["dark"] else m["A"]
    return (f'<rect x="190" y="240" width="644" height="170" rx="46" fill="#FF5A5F"/>'
            f'<rect x="190" y="330" width="644" height="170" rx="46" fill="#FFB020"/>'
            f'<rect x="190" y="420" width="644" height="170" rx="46" fill="#34C759"/>'
            f'<rect x="190" y="510" width="644" height="290" rx="64" fill="{front}"/>'
            f'<rect x="600" y="620" width="150" height="70" rx="35" fill="#FFFFFF" opacity="0.9"/>')


def g_health(m):
    return ('<path d="M 512 810 C 250 620 180 500 180 395 C 180 295 255 235 340 235 C 420 235 480 285 512 345 '
            'C 544 285 604 235 684 235 C 769 235 844 295 844 395 C 844 500 774 620 512 810 Z" fill="#FF4D6D"/>')


def g_tv(m):
    F = m["F"]
    return (f'<polygon points="400,310 400,730 770,520" fill="{F}" stroke="{F}" stroke-width="70" stroke-linejoin="round"/>')


def g_podcasts(m):
    F = m["F"]
    s = f'fill="none" stroke="{F}" stroke-width="54" stroke-linecap="round"'
    return (f'<circle cx="512" cy="420" r="80" fill="{F}"/>'
            f'<path d="M 322 420 A 190 190 0 1 1 702 420" {s}/>'
            f'<path d="M 212 420 A 300 300 0 1 1 812 420" {s} opacity="0.7"/>'
            f'<line x1="512" y1="560" x2="512" y2="820" stroke="{F}" stroke-width="96" stroke-linecap="round"/>')


def g_voicememos(m):
    c = "#FF5A5F" if m["dark"] else "#FFFFFF"
    hs = [120, 260, 420, 300, 540, 380, 200, 340, 140]
    bars = "".join(
        f'<rect x="{200 + i*68}" y="{512 - h/2}" width="40" height="{h}" rx="20" fill="{c}"/>' for i, h in enumerate(hs))
    return bars + '<circle cx="512" cy="840" r="26" fill="#FF3B30"/>'


def g_compass(m):
    ring = "#FFFFFF" if not m["dark"] else "#E6E6EC"
    ticks = "".join(
        f'<line x1="512" y1="180" x2="512" y2="{225 if i % 3 else 255}" stroke="{ring}" stroke-width="26" '
        f'stroke-linecap="round" transform="rotate({i*30} 512 512)" opacity="0.85"/>' for i in range(12))
    return (f'<circle cx="512" cy="512" r="345" fill="none" stroke="{ring}" stroke-width="34" opacity="0.5"/>{ticks}'
            + needle(512, 512, 230, "#FF3B30", ring, 30))


def g_stocks(m):
    return ('<polygon points="170,790 170,720 350,520 500,610 680,360 850,270 850,790" fill="#34C759" opacity="0.18"/>'
            '<polyline points="170,720 350,520 500,610 680,360 850,270" fill="none" stroke="#34C759" '
            'stroke-width="58" stroke-linecap="round" stroke-linejoin="round"/>'
            '<circle cx="850" cy="270" r="44" fill="#34C759"/>')


def g_books(m):
    F = m["F"]
    return (f'<path d="M 490 340 C 410 290 290 280 180 310 V 740 C 290 712 410 722 490 780 Z" fill="{F}"/>'
            f'<path d="M 534 340 C 614 290 734 280 844 310 V 740 C 734 712 614 722 534 780 Z" fill="{F}"/>')


def g_facetime(m):
    F = m["F"]
    return (f'<rect x="160" y="330" width="470" height="364" rx="90" fill="{F}"/>'
            f'<path d="M 670 480 L 840 360 V 664 L 670 544 Z" fill="{F}" stroke="{F}" stroke-width="40" stroke-linejoin="round"/>')


def g_shortcuts(m):
    F = m["F"]
    return (f'<rect x="362" y="150" width="300" height="300" rx="76" fill="{F}" opacity="0.6" transform="rotate(45 512 300)"/>'
            f'<rect x="362" y="574" width="300" height="300" rx="76" fill="{F}" transform="rotate(45 512 724)"/>')


def g_findmy(m):
    F = m["F"]
    return (f'<circle cx="512" cy="512" r="330" fill="none" stroke="{F}" stroke-width="44" opacity="0.5"/>'
            f'<circle cx="512" cy="512" r="205" fill="none" stroke="{F}" stroke-width="44" opacity="0.8"/>'
            f'<circle cx="512" cy="512" r="82" fill="{F}"/>')


def g_fitness(m):
    def ring(r, color, v):
        return (f'<circle cx="512" cy="512" r="{r}" fill="none" stroke="{color}" stroke-width="60" opacity="0.22"/>'
                f'<circle cx="512" cy="512" r="{r}" fill="none" stroke="{color}" stroke-width="60" stroke-linecap="round" '
                f'pathLength="100" stroke-dasharray="{v} 100" transform="rotate(-90 512 512)"/>')
    return ring(330, "#FF2D55", 78) + ring(240, "#A5F03C", 66) + ring(150, "#2EE6D6", 54)


def g_tips(m):
    F, H = m["F"], m["H"]
    return (f'<circle cx="512" cy="425" r="200" fill="{F}"/>'
            f'<rect x="420" y="590" width="184" height="100" rx="30" fill="{F}"/>'
            f'<rect x="436" y="720" width="152" height="64" rx="32" fill="{F}"/>'
            f'<line x1="446" y1="590" x2="578" y2="590" stroke="{H}" stroke-width="16"/>')


def g_home(m):
    F, H = m["F"], m["H"]
    return (f'<path d="M 200 520 L 512 250 L 824 520 H 744 V 780 H 280 V 520 Z" fill="{F}" stroke="{F}" '
            f'stroke-width="40" stroke-linejoin="round"/>'
            f'<rect x="452" y="590" width="120" height="190" rx="34" fill="{H}"/>')


def g_translate(m):
    F, H = m["F"], m["H"]
    return (f'<rect x="160" y="220" width="460" height="380" rx="96" fill="{F}" opacity="0.75"/>'
            f'<rect x="404" y="424" width="460" height="380" rx="96" fill="{F}" stroke="{H}" stroke-width="26"/>'
            f'<line x1="480" y1="560" x2="788" y2="560" stroke="{H}" stroke-width="40" stroke-linecap="round"/>'
            f'<line x1="480" y1="670" x2="680" y2="670" stroke="{H}" stroke-width="40" stroke-linecap="round"/>')


def g_measure(m):
    F = m["F"]
    ticks = "".join(
        f'<line x1="{262 + i*70}" y1="400" x2="{262 + i*70}" y2="{470 if i % 2 else 505}" stroke="{F}" '
        f'stroke-width="26" stroke-linecap="round"/>' for i in range(9))
    return (f'<g transform="rotate(-28 512 512)"><rect x="170" y="390" width="684" height="244" rx="48" '
            f'fill="none" stroke="{F}" stroke-width="40"/>{ticks}</g>')


def g_gamecenter(m):
    F, H = m["F"], m["H"]
    return (f'<rect x="140" y="320" width="744" height="384" rx="190" fill="{F}"/>'
            f'<rect x="290" y="480" width="150" height="46" rx="12" fill="{H}"/>'
            f'<rect x="342" y="428" width="46" height="150" rx="12" fill="{H}"/>'
            f'<circle cx="650" cy="470" r="34" fill="{H}"/><circle cx="730" cy="540" r="34" fill="{H}"/>')


# ----------------------------------------------------------- icon table
# (bundle id, light tile gradient, accent used on dark tile, glyph)
WHITE_TILE = ("#FFFFFF", "#ECEEF2")
ICONS = [
    ("com.apple.mobilephone",     ("#46E07C", "#18B04F"), "#3DDC6B", g_phone),
    ("com.apple.MobileSMS",       ("#46E07C", "#18B04F"), "#3DDC6B", g_messages),
    ("com.apple.facetime",        ("#46E07C", "#18B04F"), "#3DDC6B", g_facetime),
    ("com.apple.mobilesafari",    ("#52B6FF", "#1F6FEB"), "#4DA8FF", g_safari),
    ("com.apple.camera",          ("#9A9CA6", "#5D5F68"), "#C9CBD3", g_camera),
    ("com.apple.mobileslideshow", ("#58B8FF", "#2557E8"), "#4DA8FF", g_photos),
    ("com.apple.Preferences",     ("#A3A5AE", "#6B6E78"), "#C9CBD3", g_settings),
    ("com.apple.mobilemail",      ("#4DB2FF", "#1A5FE0"), "#4DA8FF", g_mail),
    ("com.apple.mobilecal",       WHITE_TILE,             "#FF3B30", g_calendar),
    ("com.apple.mobiletimer",     ("#2C3240", "#12151B"), "#4C9BFF", g_clock),
    ("com.apple.weather",         ("#59B9FF", "#2F7CF0"), "#7FC4FF", g_weather),
    ("com.apple.DocumentsApp",    ("#4FA9FF", "#1C61E6"), "#4DA8FF", g_files),
    ("com.apple.calculator",      WHITE_TILE,             "#FF9F0A", g_calculator),
    ("com.apple.Music",           ("#FF6678", "#E11D48"), "#FF5A6A", g_music),
    ("com.apple.mobilenotes",     ("#FFD84D", "#F5A800"), "#FFD84D", g_notes),
    ("com.apple.Maps",            ("#52D68F", "#1B93E8"), "#4DDB95", g_maps),
    ("com.apple.MobileAddressBook", ("#FFA64D", "#F2780C"), "#FFA64D", g_contacts),
    ("com.apple.reminders",       ("#FFB84D", "#FF8A00"), "#FFA64D", g_reminders),
    ("com.apple.AppStore",        ("#47B8FF", "#1C63EE"), "#4DA8FF", g_appstore),
    ("com.apple.Passbook",        NEUTRAL_DARK_LIGHT,     "#4C9BFF", g_wallet),
    ("com.apple.Health",          WHITE_TILE,             "#FF4D6D", g_health),
    ("com.apple.tv",              ("#9A78FF", "#5B2EE0"), "#A78BFF", g_tv),
    ("com.apple.podcasts",        ("#D872FF", "#8A2BE2"), "#D58BFF", g_podcasts),
    ("com.apple.VoiceMemos",      NEUTRAL_DARK_LIGHT,     "#FF5A5F", g_voicememos),
    ("com.apple.compass",         NEUTRAL_DARK_LIGHT,     "#E6E6EC", g_compass),
    ("com.apple.stocks",          NEUTRAL_DARK_LIGHT,     "#34C759", g_stocks),
    ("com.apple.iBooks",          ("#FFAE55", "#F57C00"), "#FFA64D", g_books),
    ("com.apple.shortcuts",       ("#FF72C0", "#7A4DFF"), "#C58BFF", g_shortcuts),
    ("com.apple.findmy",          ("#52DE8A", "#13A74A"), "#3DDC6B", g_findmy),
    ("com.apple.Fitness",         NEUTRAL_DARK_LIGHT,     "#FF2D55", g_fitness),
    ("com.apple.tips",            ("#FFDD55", "#F59E0B"), "#FFD84D", g_tips),
    ("com.apple.Home",            ("#FFB84D", "#F2780C"), "#FFA64D", g_home),
    ("com.apple.Translate",       ("#52A9FF", "#2358E6"), "#4DA8FF", g_translate),
    ("com.apple.measure",         NEUTRAL_DARK_LIGHT,     "#FFD60A", g_measure),
    ("com.apple.gamecenter",      ("#8A74FF", "#4338CA"), "#A78BFF", g_gamecenter),
]


def build_svg(bid, light_bg, accent, glyph, mode):
    dark = mode == "dark"
    c1, c2 = DARK_TILE if dark else light_bg
    F = accent if dark else "#FFFFFF"
    m = {"F": F, "H": "url(#bg)", "dark": dark, "A": accent}
    hl = ""
    if not dark:
        hl = '<rect width="1024" height="1024" fill="url(#hl)"/>'
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">'
        '<defs>'
        f'<linearGradient id="bg" gradientUnits="userSpaceOnUse" x1="0" y1="0" x2="180" y2="1024">'
        f'<stop offset="0" stop-color="{c1}"/><stop offset="1" stop-color="{c2}"/></linearGradient>'
        '<linearGradient id="hl" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#fff" stop-opacity="0.22"/>'
        '<stop offset="0.5" stop-color="#fff" stop-opacity="0"/></linearGradient>'
        '</defs>'
        '<rect width="1024" height="1024" fill="url(#bg)"/>' + hl + glyph(m) + '</svg>')


def main():
    svgs = {}
    for bid, bg, acc, fn in ICONS:
        for mode in ("light", "dark"):
            svgs[(bid, mode)] = build_svg(bid, bg, acc, fn, mode)
            d = SVG_DIR / mode
            d.mkdir(parents=True, exist_ok=True)
            (d / f"{bid}.svg").write_text(svgs[(bid, mode)], encoding="utf-8")
    print(f"svg: {len(svgs)} files")

    from playwright.sync_api import sync_playwright
    with sync_playwright() as p:
        b = p.chromium.launch()
        pg = b.new_page(viewport={"width": 512, "height": 512}, device_scale_factor=1)
        for (bid, mode), svg in svgs.items():
            out = PACK / mode
            out.mkdir(parents=True, exist_ok=True)
            pg.set_content(
                '<html><body style="margin:0;background:transparent">'
                + svg.replace('viewBox="0 0 1024 1024" width="1024" height="1024"',
                              'viewBox="0 0 1024 1024" width="512" height="512"') + '</body></html>')
            pg.screenshot(path=str(out / f"{bid}.png"), clip={"x": 0, "y": 0, "width": 512, "height": 512})

        # contact sheet preview (rounded like on a home screen)
        def sheet(mode, bgcol):
            cells = "".join(
                f'<div style="width:120px;height:120px;border-radius:28px;overflow:hidden;">'
                f'<img src="file://{PACK}/{mode}/{bid}.png" width="120" height="120"></div>'
                for bid, *_ in ICONS)
            return (f'<div style="background:{bgcol};padding:20px;display:grid;grid-template-columns:repeat(6,120px);'
                    f'gap:20px;">{cells}</div>')
        PREVIEW.parent.mkdir(parents=True, exist_ok=True)
        html = PREVIEW.with_suffix(".html")
        html.write_text('<body style="margin:0;display:flex">' + sheet("light", "#8fa6c4") + sheet("dark", "#1d2430")
                        + '</body>')
        pg2 = b.new_page(viewport={"width": 1760, "height": 600})
        pg2.goto(html.as_uri())
        pg2.wait_for_timeout(500)
        pg2.screenshot(path=str(PREVIEW), full_page=True)
        html.unlink()
        b.close()
    print("png done ->", PACK)


if __name__ == "__main__":
    sys.exit(main())
