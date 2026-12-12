#!/usr/bin/env python3
"""python3 onprem/demo/review.py approve <merge request> : reviewer1 approves and merges it."""
import importlib.util
import sys
from pathlib import Path

spec = importlib.util.spec_from_file_location("rehearse", Path(__file__).resolve().parent / "rehearse-case2.py")
rehearse = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rehearse)
if len(sys.argv) != 3 or sys.argv[1] != "approve" or not sys.argv[2].isdigit():
    sys.exit(__doc__)
mr = rehearse.merge(int(sys.argv[2]))
print(f"Approved  !{mr['iid']} {mr['title']}\nMerged    into {mr['target_branch']} by {mr['merge_user']['username']}")
