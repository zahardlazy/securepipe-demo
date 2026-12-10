#!/usr/bin/env python3
"""Fill the version gaps in every Revision History: add 1.4 (and 1.1-1.2 in the Reflection). Usage: add_rev14.py LIB V17_DIR"""
import copy, glob, sys
sys.path.insert(0, sys.argv[1])
import docx
from docx.oxml.ns import qn

tx = lambda e: "".join(t.text or "" for t in e.iter(qn("w:t")))


def settext(tc, text):
    paras = [p for p in tc.iter(qn("w:p"))]
    first = next(p for p in paras if tx(p))
    ts = list(first.iter(qn("w:t")))
    ts[0].text = text
    ts[0].set("{http://www.w3.org/XML/1998/namespace}space", "preserve")
    for t in ts[1:]:
        t.text = ""
    for p in paras:
        if p is not first:
            for t in p.iter(qn("w:t")):
                t.text = ""


def clone_after(anchor, cells):
    new = copy.deepcopy(anchor)
    anchor.addnext(new)
    for tc, text in zip(new.findall(qn("w:tc")), cells):
        settext(tc, text)
    return new


for f in sorted(glob.glob(sys.argv[2] + "/0*.docx")):
    d = docx.Document(f)
    table = next(t for t in d.element.body.iter(qn("w:tbl")) if tx(t.findall(qn("w:tr"))[0]).startswith("VersionDate"))
    rows = {tx(r.findall(qn("w:tc"))[0]): r for r in table.findall(qn("w:tr"))[1:]}
    if "1.4" in rows:
        continue
    if "1.1" not in rows:
        clone_after(rows["1.0"], ["1.1 - 1.2", "-", "Reserved; this document was not issued in these versions", "C1NE.10", "-"])
    clone_after(rows["1.3"], ["1.4", "Nov 18, 2026", "Reserved; superseded by 1.5 on the same day", "C1NE.10", "-"])
    d.save(f)
    print(f.split("/")[-1][:2], "revision history now:", [tx(r.findall(qn("w:tc"))[0]) for r in table.findall(qn("w:tr"))[1:]])
