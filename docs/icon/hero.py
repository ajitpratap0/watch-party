#!/usr/bin/env python3
"""The home artwork: the two logo friends on a sofa in the light of a screen.

Usage: hero.py > hero.svg. render.js turns it into app/assets/images/friends-night.webp.
The friends come from yapcorn_icon.py, so a logo change carries over.
"""
import random
import yapcorn_icon as icon

W, H = 1296, 800
random.seed(11)
inner = lambda svg: svg.split('>', 1)[1].rsplit('</svg>', 1)[0]

def loose(i, x, y, size, turn, kind, blur, alpha):
    """A popped kernel without a face. Far ones are blurred."""
    fill = {'ivory': 'kI', 'pink': 'kP', 'lilac': 'kL'}[kind]
    f = f' filter="url(#b{blur})"' if blur else ''
    return (f'<g transform="translate({x},{y}) rotate({turn}) scale({size})" opacity="{alpha}"{f}>'
            f'<path d="{icon.shape(icon.KERNEL)}" transform="translate(-42.5,-55)" fill="url(#{fill})"/></g>')

kernels = [
    (118, 214, 2.7, 20, 'ivory', 0, .95), (258, 96, 1.5, -30, 'pink', 2, .8),
    (1172, 196, 3.0, -16, 'pink', 0, .95), (1040, 84, 1.6, 40, 'ivory', 2, .85),
    (62, 430, 1.5, 70, 'lilac', 2, .6), (1246, 420, 1.7, 12, 'ivory', 2, .75),
    (420, 60, 1.0, 10, 'lilac', 4, .6), (860, 48, 1.1, 60, 'pink', 4, .6),
]
stars = ''.join(
    f'<circle cx="{random.randint(0, W)}" cy="{random.randint(10, 430)}" r="{random.choice([1.2, 1.6, 2.2])}" '
    f'fill="#FFF6E2" opacity="{random.uniform(.25, .75):.2f}"/>' for _ in range(46))
friends = inner(icon.svg(icon.friends(icon.DAY)))
print(f'''<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}"><defs>
<linearGradient id="sky" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#1C1066"/><stop offset=".6" stop-color="#4A22CC"/><stop offset="1" stop-color="#2E159C"/></linearGradient>
<radialGradient id="glow" cx=".5" cy=".5" r=".5"><stop offset="0" stop-color="#FFB7CF" stop-opacity=".75"/><stop offset=".45" stop-color="#B06BFF" stop-opacity=".45"/><stop offset="1" stop-color="#7F38F7" stop-opacity="0"/></radialGradient>
<radialGradient id="kI" gradientUnits="userSpaceOnUse" cx="38" cy="46" r="26"><stop offset="0" stop-color="#FFFFFF"/><stop offset=".5" stop-color="#FFF6E2"/><stop offset="1" stop-color="#FFD8A0"/></radialGradient>
<radialGradient id="kP" gradientUnits="userSpaceOnUse" cx="50" cy="62" r="28"><stop offset="0" stop-color="#FF7480"/><stop offset=".5" stop-color="#FF8DB6"/><stop offset="1" stop-color="#D9B0FF"/></radialGradient>
<radialGradient id="kL" gradientUnits="userSpaceOnUse" cx="38" cy="46" r="26"><stop offset="0" stop-color="#EBD8FF"/><stop offset="1" stop-color="#A06BFF"/></radialGradient>
<linearGradient id="back" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#6A35EE"/><stop offset="1" stop-color="#2B1390"/></linearGradient>
<linearGradient id="arm" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#8248FB"/><stop offset="1" stop-color="#34179F"/></linearGradient>
<linearGradient id="seat" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#7A40F8"/><stop offset="1" stop-color="#2A128A"/></linearGradient>
<filter id="b2" x="-50%" y="-50%" width="200%" height="200%"><feGaussianBlur stdDeviation="1.1"/></filter>
<filter id="b4" x="-50%" y="-50%" width="200%" height="200%"><feGaussianBlur stdDeviation="2.4"/></filter>
<filter id="soft" x="-30%" y="-30%" width="160%" height="160%"><feGaussianBlur stdDeviation="16"/></filter>
</defs>
<rect width="{W}" height="{H}" fill="url(#sky)"/>{stars}
<ellipse cx="648" cy="370" rx="560" ry="400" fill="url(#glow)"/>
{''.join(loose(i, *k) for i, k in enumerate(kernels))}
<rect x="248" y="318" width="410" height="400" rx="96" fill="url(#back)"/>
<rect x="638" y="318" width="410" height="400" rx="96" fill="url(#back)"/>
<ellipse cx="648" cy="600" rx="300" ry="40" fill="#160A55" opacity=".55" filter="url(#soft)"/>
<svg x="348" y="118" width="600" height="600" viewBox="18 18 72 72" overflow="visible">{friends}</svg>
<rect x="286" y="574" width="724" height="190" rx="74" fill="url(#seat)"/>
<rect x="172" y="452" width="164" height="330" rx="80" fill="url(#arm)"/>
<rect x="960" y="452" width="164" height="330" rx="80" fill="url(#arm)"/>
</svg>''')
