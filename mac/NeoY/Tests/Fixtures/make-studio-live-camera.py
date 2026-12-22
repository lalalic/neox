"""Animate a public official MediaPipe portrait into a private synthetic test stream.

No real camera or owner media. The original is Google MediaPipe's public
portrait.jpg (test fixture). Keep all derived media outside the repository.
"""
from math import sin, pi
from pathlib import Path
import math
import sys

import numpy as np
from PIL import Image

original = Image.open(sys.argv[1]).convert("RGB")
frames = Path(sys.argv[2])
frames.mkdir(mode=0o700, exist_ok=True)
sample = np.asarray(original)
h, w = sample.shape[:2]
yy, xx = np.mgrid[0:h, 0:w]
for i in range(210):
    t = i / 30
    # Blank frames test face-loss rather than silently showing the raw camera.
    fill = Image.new("RGB", (480, 360), "#b6a4ad")
    if 0.2 < t < 6.65:
        angle = 0 if t < 1.5 else -15.5*sin((t-1.5)*pi/2.0)
        slide = 0 if t < 1.5 else 66*sin((t-1.5)*pi/2.0)
        a = 0 if t < 3.0 else .40 + .32*sin(t*6)
        ynew = yy - a*(yy-232)*np.exp(-((xx-411)/59)**4-((yy-232)/35)**4)
        faces = sample[np.round(ynew).astype("int").clip(0,h-1), xx].copy()
        if 4.5 < t < 4.85 or 5.6 < t < 5.9:
            # A deterministic blink: flatten each official portrait eye around its lid.
            for cx, cz in [(354,176),(459,179)]:
                mask=((xx-cx)/31)**2+((yy-cz)/13)**2<1
                row=np.where(yy>cz,yy+9,yy-9)
                faces[mask]=sample[row[mask],xx[mask]]
                line=((xx-cx)/20)**2+((yy-cz+1)/1.55)**2<1
                faces[line]=[67,38,30]
        pic = Image.fromarray(faces).crop((70,0,750,765)).resize((340,382))
        pic = pic.rotate(angle, resample=Image.Resampling.BICUBIC, expand=False, fillcolor="#b6a4ad")
        fill.paste(pic, (70+int(slide),21))
    fill.save(frames / f"{i:04}.jpg", quality=91)
