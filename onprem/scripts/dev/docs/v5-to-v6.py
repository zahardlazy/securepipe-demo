#!/usr/bin/env python3
"""v5 -> v6: bring statements in line with the system and documents v1.7 (06/12)."""
import sys
sys.path.insert(0, sys.argv[1])
from pptx import Presentation

prs = Presentation(sys.argv[2])


def frames(slide, notes):
    if notes:
        yield slide.notes_slide.notes_text_frame
        return
    for sh in slide.shapes:
        if sh.has_text_frame:
            yield sh.text_frame
        if sh.has_table:
            for row in sh.table.rows:
                for cell in row.cells:
                    yield cell.text_frame


def rep(n, old, new, notes=False):
    for tf in frames(prs.slides[n - 1], notes):
        for p in tf.paragraphs:
            text = "".join(r.text for r in p.runs)
            if old not in text:
                continue
            for r in p.runs:  # keep run formatting when one run holds the whole phrase
                if old in r.text:
                    r.text = r.text.replace(old, new)
                    return
            p.runs[0].text = text.replace(old, new)
            for r in p.runs[1:]:
                r.text = ""
            return
    sys.exit(f"slide {n}: not found: {old}")


rep(3, "Proposal, version 1.6", "Proposal, version 1.7", True)
rep(9, "If asked: documents version 1.6, dated 23 November, still list VLANs, pfSense and SonarQube as out of scope. We added them from 2 to 5 December.",
    "If asked: we added VLANs, pfSense and SonarQube from 2 to 5 December. Documents version 1.7 include them.", True)
rep(12, "Our documents show lower numbers, such as 53 and 123, because they were written by 23 November.",
    "Older evidence in our documents shows lower numbers, such as 53 and 123, from November.", True)
rep(12, "Documents version 1.6 say 4 of 4 admission cases. We added two cases later.",
    "Meeting records from November say 4 of 4 admission cases. We added two cases later.", True)
rep(14, "End with one sentence:",
    "After the denial, open GitLab Issues, label admission-deny: an issue appears after about one minute. End with one sentence:", True)
rep(16, "5 planted flaws await re-review", "5 planted flaws re-reviewed on 6 December")
rep(16, "Numbers are from the runs up to 5 December 2026.",
    "Numbers are from the runs up to 6 December 2026. We also rehearsed the demo end to end: GitLab pipelines 196 to 200.", True)
rep(16, "Still open: 5 accepted code findings are past their review date. They are the flaws we planted in the demo app.",
    "The 5 accepted code findings are the flaws we planted in the demo app. Next review: 15 January 2027.", True)
rep(18, "After a simulated cold boot the lab came up and pipeline 190 passed, but the log does not show that the new step ran. So the fix is not proven yet.",
    "On the next real boot the log shows the new step ran and all three workers became stable. We have seen this once.", True)
rep(20, "Unsigned commits can be pushed", "Only main rejects unsigned pushes")
rep(20, "Reject them on the Git server", "Extend the hook to all branches")
rep(20, "Other limits if asked:",
    "Other limits if asked: no developer single sign-on; a blocked deployment only opens a GitLab issue, no chat or e-mail;", True)
prs.core_properties.title = "SecurePipe — Catching Vulnerabilities Before They Ship"
prs.save(sys.argv[3])
