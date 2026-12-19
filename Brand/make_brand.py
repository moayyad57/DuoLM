#!/usr/bin/env python3
"""Draws every DuoLM logo file from one geometry. The same numbers are in DuoLM/UI/Theme.swift. Needs rsvg-convert for the PNGs."""
import math, os, subprocess
HERE = os.path.dirname(os.path.abspath(__file__)); ICONS = os.path.join(HERE, "../DuoLM/Resources/Assets.xcassets/AppIcon.appiconset")
W, H, RED, RED_ON_LIGHT = 412, 100, "#F0353F", "#D3141F"

def half(cx, cy, outer, inner, gap, right):
    """Half a ring, cut by a straight vertical line: the fold."""
    s, sweep = (1, 1) if right else (-1, 0)
    x, o, i = cx + s * gap, math.sqrt(outer**2 - gap**2), math.sqrt(inner**2 - gap**2)
    return f"M{x:g} {cy - o:.2f}A{outer} {outer} 0 0 {sweep} {x:g} {cy + o:.2f}V{cy + i:.2f}A{inner} {inner} 0 0 {1 - sweep} {x:g} {cy - i:.2f}Z"

def wordmark(ink, red):
    line = 'fill="none" stroke-width="12"'
    return (f'<g {line} stroke="{ink}"><path d="M38 6H6V94H38A44 44 0 0 0 38 6Z"/><path d="M108 30V68A26 26 0 0 0 160 68V30M160 66V100"/>'
            f'<path d="M266 0V94H304"/></g><path fill="{ink}" d="{half(212, 65, 35, 23, 4, False)}"/><path fill="{red}" d="{half(212, 65, 35, 23, 4, True)}"/>'
            f'<path fill="{ink}" d="M316 0H329L364 55 399 0H412V100H400V21L368.5 70H359.5L328 21V100H316Z"/>')

def symbol(ink, red):
    return f'<path fill="{ink}" d="{half(50, 50, 49, 32, 5.6, False)}"/><path fill="{red}" d="{half(50, 50, 49, 32, 5.6, True)}"/>'

def save(name, w, h, body): open(os.path.join(HERE, name), "w").write(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" role="img" aria-label="DuoLM">{body}</svg>\n')

save("duolm-on-light.svg", W, H, wordmark("#0B0B0C", RED_ON_LIGHT)); save("duolm-on-dark.svg", W, H, wordmark("#F5F5F6", RED))
save("duolm-one-color.svg", W, H, wordmark("#0B0B0C", "#0B0B0C"))
save("symbol-on-light.svg", 100, 100, symbol("#0B0B0C", RED_ON_LIGHT)); save("symbol-on-dark.svg", 100, 100, symbol("#F5F5F6", RED))
scale = 1.96; place = f'<g transform="translate({(1024 - W * scale) / 2:.1f} {(1024 - H * scale) / 2:.1f}) scale({scale})">'
icons = {"icon": ("#0B0B0C", "#F5F5F6", RED), "icon-dark": ("none", "#F5F5F6", RED), "icon-tinted": ("#000000", "#8E8E93", "#FFFFFF")}
for name, (ground, ink, red) in icons.items():
    save(f"{name}.svg", 1024, 1024, f'<rect width="1024" height="1024" fill="{ground}"/>{place}{wordmark(ink, red)}</g>')
    subprocess.run(["rsvg-convert", "-w", "1024", os.path.join(HERE, f"{name}.svg"), "-o", os.path.join(ICONS, f"{name}.png")], check=True)
for name in ("duolm-on-light", "duolm-on-dark"): subprocess.run(["rsvg-convert", "-w", "2060", os.path.join(HERE, name + ".svg"), "-o", os.path.join(HERE, name + ".png")], check=True)
