#!/usr/bin/env python3
"""Add the goal-label mapping footnote to slides 6 and 19 of v6. Usage: add-goal-map.py LIB IN.pptx OUT.pptx"""
import copy, sys
sys.path.insert(0, sys.argv[1])
from pptx import Presentation
from pptx.util import Emu

prs = Presentation(sys.argv[2])
NOTE = "G1–G6 map to P0–P2 in the Project Plan (G1, G2, G4: P0; G3: P1; G5, G6: P2)."
src = next(sh for sh in prs.slides[4].shapes if sh.has_text_frame and sh.text_frame.text.startswith("* In our lab test"))


def add(n, left, top, width):
    slide = prs.slides[n - 1]
    el = copy.deepcopy(src._element)
    slide.shapes._spTree.append(el)
    box = slide.shapes[-1]
    box.left, box.top, box.width, box.height = Emu(left), Emu(top), Emu(width), Emu(280000)
    box.name = "Goal map note"
    runs = [r for p in box.text_frame.paragraphs for r in p.runs]
    runs[0].text = NOTE
    for r in runs[1:]:
        r.text = ""
    nf = slide.notes_slide.notes_text_frame
    nf.text = nf.text.rstrip() + " The goal labels G1 to G6 exist only on these slides; in the documents they are the phases P0 to P2 of the Project Plan: G1, G2 and G4 are P0, G3 is P1, G5 and G6 are P2."


add(6, 4663440, 6040000, 7132320)
add(19, 640080, 6040000, 10881360)
prs.save(sys.argv[3])
