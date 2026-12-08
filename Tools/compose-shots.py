"""Složí snímky výřezu na čisté pozadí pro web (16:10, karta 4:3, OG 1200×630).
Použití: python3 Tools/compose-shots.py <složka se snímky raw-*.png> <výstupní složka> <ikona 1024 png>"""
import sys, os
from PIL import Image, ImageDraw, ImageFilter

src, out, icon_path = sys.argv[1], sys.argv[2], sys.argv[3]
os.makedirs(out, exist_ok=True)

def background(w, h):
    # teplý „podvečerní“ gradient jako tapeta macOS
    top, bottom = (196, 186, 172), (92, 96, 104)
    img = Image.new('RGB', (w, h))
    d = ImageDraw.Draw(img)
    for y in range(h):
        t = y / (h - 1)
        d.line([(0, y), (w, y)], fill=tuple(int(top[i] * (1 - t) + bottom[i] * t) for i in range(3)))
    glow = Image.new('L', (w, h), 0)
    ImageDraw.Draw(glow).ellipse([w * 0.15, -h * 0.35, w * 0.85, h * 0.55], fill=90)
    glow = glow.filter(ImageFilter.GaussianBlur(w / 12))
    warm = Image.new('RGB', (w, h), (255, 170, 110))
    return Image.composite(warm, img, glow)

def notch_panel(raw, hide_artwork=False):
    """Vyřízne rozbalený výřez (černý tvar + stín) z horní části snímku 1920×1200."""
    im = Image.open(raw).convert('RGB')
    W, H = im.size
    # Rozbalený výřez má 704 × 290 bodů (680 + 2×12 uši, výška s patičkou); snímek je 2× a výřez je uprostřed.
    pw, ph = 704 * 2, 290 * 2
    box = ((W - pw) // 2 - 40, 0, (W + pw) // 2 + 40, ph + 60)
    panel = im.crop(box)
    # alfa maska: černý panel (+ okraj) neprůhledný, zbytek průhledný → vlastní stín
    mask = Image.new('L', panel.size, 0)
    md = ImageDraw.Draw(mask)
    pw, ph = panel.size
    md.rounded_rectangle([64, -60, pw - 64, ph - 60], radius=56, fill=255)
    panel.putalpha(mask)
    if hide_artwork: cover_artwork(panel)
    return panel

def cover_artwork(panel):
    """Obal alba (cizí dílo) nahradí neutrálním přechodem s notou."""
    px = panel.load()
    x0, x1, y0, y1 = 90, 340, 60, 520
    xs, ys = [], []
    for y in range(y0, y1, 2):
        for x in range(x0, x1, 2):
            r, g, b, a = px[x, y]
            if r + g + b > 150: xs.append(x); ys.append(y)
    if not xs: return
    by0, by1 = min(ys) - 2, max(ys) + 2
    bx0 = min(xs) - 2; bx1 = bx0 + (by1 - by0)   # obal je čtverec
    w, h = bx1 - bx0, by1 - by0
    grad = Image.new('RGBA', (w, h))
    gd = ImageDraw.Draw(grad)
    for i in range(h):
        t = i / max(h - 1, 1)
        gd.line([(0, i), (w, i)], fill=(int(142 * (1 - t) + 52 * t), int(68 * (1 - t) + 152 * t), int(173 * (1 - t) + 219 * t), 255))
    m = Image.new('L', (w, h), 0); ImageDraw.Draw(m).rounded_rectangle([0, 0, w - 1, h - 1], radius=int(w * 0.14), fill=255)
    # jednoduchá nota
    nd = ImageDraw.Draw(grad)
    cx, cy, u = w * 0.5, h * 0.5, w / 10
    nd.ellipse([cx - 2.2 * u, cy + 0.6 * u, cx - 0.2 * u, cy + 2.2 * u], fill=(255, 255, 255, 220))
    nd.rectangle([cx - 0.6 * u, cy - 2.4 * u, cx - 0.2 * u, cy + 1.4 * u], fill=(255, 255, 255, 220))
    nd.polygon([(cx - 0.2 * u, cy - 2.4 * u), (cx + 1.8 * u, cy - 1.6 * u), (cx + 1.8 * u, cy - 0.8 * u), (cx - 0.2 * u, cy - 1.6 * u)], fill=(255, 255, 255, 220))
    panel.paste((0, 0, 0, 255), (bx0, by0, bx1, by1))
    panel.paste(grad, (bx0, by0), m)

def place(canvas, panel, scale, y=0):
    p = panel.resize((int(panel.width * scale), int(panel.height * scale)), Image.LANCZOS)
    shadow = Image.new('RGBA', canvas.size, (0, 0, 0, 0))
    sx = (canvas.width - p.width) // 2
    sh = Image.new('RGBA', p.size, (0, 0, 0, 150)); sh.putalpha(p.getchannel('A').point(lambda a: a * 0.55))
    shadow.paste(sh, (sx, y + int(18 * scale)), sh)
    shadow = shadow.filter(ImageFilter.GaussianBlur(28 * scale))
    canvas.paste(shadow, (0, 0), shadow)
    canvas.paste(p, (sx, y), p)

def save_sizes(img, stem, widths=(960, 1440, 1920)):
    for w in widths:
        h = round(img.height * w / img.width)
        img.resize((w, h), Image.LANCZOS).save(f'{out}/{stem}-{w}.webp', 'WEBP', quality=86, method=6)

shots = {'01-domu': 'raw-home.png', '02-mhd': 'raw-transit.png', '03-ukoly': 'raw-tasks.png'}
panels = {}
for stem, f in shots.items():
    panels[stem] = notch_panel(os.path.join(src, f), hide_artwork=(stem == '01-domu'))
    c = background(1920, 1200).convert('RGBA')
    place(c, panels[stem], 1920 * 0.86 / panels[stem].width, y=0)
    save_sizes(c.convert('RGB'), stem)

# Nastavení: okno na pozadí
s = Image.open(os.path.join(src, 'raw-settings.png')).convert('RGBA')
c = background(1920, 1200).convert('RGBA')
scale = min(1700 / s.width, 1080 / s.height)
s2 = s.resize((int(s.width * scale), int(s.height * scale)), Image.LANCZOS)
m = Image.new('L', s2.size, 0); ImageDraw.Draw(m).rounded_rectangle([0, 0, s2.width, s2.height], radius=int(24 * scale), fill=255)
s2.putalpha(m)
x, y = (1920 - s2.width) // 2, (1200 - s2.height) // 2
sh = Image.new('RGBA', c.size, (0, 0, 0, 0)); sh.paste(Image.new('RGBA', s2.size, (0, 0, 0, 140)), (x, y + 20), m)
c.paste(sh.filter(ImageFilter.GaussianBlur(30)), (0, 0), sh.filter(ImageFilter.GaussianBlur(30)))
c.paste(s2, (x, y), s2)
save_sizes(c.convert('RGB'), '04-nastaveni')

# Karta na úvod (4:3) a OG obrázek
card = background(1200, 900).convert('RGBA')
place(card, panels['01-domu'], 1200 * 0.94 / panels['01-domu'].width, y=0)
card.convert('RGB').save(f'{out}/zarez-card.webp', 'WEBP', quality=86, method=6)
og = background(1200, 630).convert('RGBA')
place(og, panels['01-domu'], 1200 * 0.80 / panels['01-domu'].width, y=0)
ic = Image.open(icon_path).convert('RGBA').resize((170, 170), Image.LANCZOS)
og.paste(ic, (1200 - 170 - 40, 630 - 170 - 30), ic)
og.convert('RGB').save(f'{out}/og.jpg', 'JPEG', quality=88)

# Ikony
icon = Image.open(icon_path).convert('RGBA')
for sz in (128, 256, 512, 1024):
    i = icon.resize((sz, sz), Image.LANCZOS)
    i.save(f'{out}/icon-{sz}.png')
    if sz < 1024: i.save(f'{out}/icon-{sz}.webp', 'WEBP', quality=90)
print('ok')
