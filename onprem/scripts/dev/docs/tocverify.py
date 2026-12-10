import glob,re,subprocess,os
norm=lambda s: re.sub(r"[^a-z0-9]","",s.lower())
for pdf in sorted(glob.glob("v17/pdf/*.pdf")):
    pages=subprocess.run(["pdftotext","-layout",pdf,"-"],capture_output=True,text=True).stdout.split("\f")
    entries=[]; last=0
    for i,t in enumerate(pages):
        for l in t.splitlines():
            m=re.match(r"^\s*(.+?)\s*\.{5,}\s*(\d+)\s*$",l)
            if m: entries.append((m.group(1),int(m.group(2)))); last=i
    bad=0
    for title,n in entries:
        key=norm(re.sub(r"^\s*([IVX]+\.|\d+\.|(Table|Figure) \d+\.)\s*","",title))[:25]
        hits=[i+1 for i in range(last+1,len(pages)) if key in norm(pages[i])]
        if n not in hits: bad+=1; print("  ",os.path.basename(pdf)[:2],title,"listed",n,"found",hits[:4])
    print(os.path.basename(pdf)[:2],"entries",len(entries),"mismatch",bad)
