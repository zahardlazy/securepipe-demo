import sys,glob,os,re,subprocess,copy; sys.path.insert(0,sys.argv[1])
from docx import Document
from docx.oxml.ns import qn
norm=lambda s: re.sub(r"[^a-z0-9]","",s.lower())
wts=lambda p:list(p.iter(qn("w:t")))
for f in sorted(glob.glob("v17/0[1-9]*.docx")):
    pdf="v17/pdf/"+os.path.basename(f)[:-5]+".pdf"
    pages=subprocess.run(["pdftotext","-layout",pdf,"-"],capture_output=True,text=True).stdout.split("\f")
    toc=[i for i,t in enumerate(pages) if re.search(r"TABLE OF CONTENTS|LIST OF (TABLES|FIGURES)",t) or t.count(".....")>5]
    start=max(toc)+1 if toc else 0
    d=Document(f); changed=miss=0
    entries=lambda:[p for p in d.element.body.iter(qn("w:p")) if list(p.iter(qn("w:tab")))]
    def sub(p,old,new):
        full="".join(t.text or "" for t in wts(p)); i=full.find(old)
        if i<0: return
        j,pos,done=i+len(old),0,False
        for t in wts(p):
            x=t.text or ""; a,b=pos,pos+len(x); pos=b
            if b<=i or a>=j: continue
            t.text=x[:max(i-a,0)]+("" if done else new)+(x[j-a:] if b>j else ""); done=True
    if os.path.basename(f).startswith("05"):
        for p in entries(): sub(p,"Rootless Build","Image Build")
        base=[p for p in entries() if "GitLab Runner (Docker" in "".join(t.text or "" for t in wts(p))]
        if base and not any("Network Segmentation" in "".join(t.text or "" for t in wts(p)) for p in entries()):
            last=base[0]
            for num,title in (("15","pfSense CE 2.9.2 and VLANs - Network Segmentation"),("16","SonarQube Community 26.10 - Code Quality Gate")):
                q=copy.deepcopy(base[0]); last.addnext(q); last=q
                for h in q.iter(qn("w:hyperlink")): h.attrib.pop(qn("w:anchor"),None)
                sub(q,"GitLab Runner (Docker executor)",title); sub(q,"14.",num+".")
    at={"h":start,"c":start}
    for p in entries():
        ts=wts(p); full="".join(t.text or "" for t in ts)
        num=ts[-1].text or "" if ts else ""
        if len(ts)<2 or not (num.isdigit() and len(num)<=2): continue
        title=full[:-len(num)]  # the title itself may end in a digit (version numbers)
        if not title.strip(): continue
        cap=re.match(r"^(Table|Figure) \d+",title)
        bare=re.sub(r"^([IVX]+\.|\d+\.)\s*","",title)
        kind="c" if cap else "h"
        keys={norm(title),norm(bare)}
        def ok(l):
            if "....." in l: return False
            n=norm(l)
            if cap: return n.startswith(norm(title)[:28])
            core=norm(re.sub(r"^\s*([IVX]+\.|\d+\.)\s*","",l))
            return core==norm(bare) or (len(core)>25 and norm(bare).startswith(core))
        lo=start if cap else at["h"]
        hit=next((i for i in range(lo,len(pages)) if any(ok(l) for l in pages[i].splitlines())),None)
        if hit is None: miss+=1; print("  unmatched:",title); continue
        if not cap: at["h"]=hit
        if ts[-1].text!=str(hit+1): ts[-1].text=str(hit+1); changed+=1
    d.save(f); print(os.path.basename(f)[:2],"updated",changed,"unmatched",miss)
