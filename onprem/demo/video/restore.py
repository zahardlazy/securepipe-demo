#!/usr/bin/env python3
"""Release version 1.0 again after a recording, through the same merge request flow (about 10 minutes)."""
import importlib.util
import subprocess
import tempfile
from pathlib import Path

spec = importlib.util.spec_from_file_location("rehearse", Path(__file__).resolve().parent.parent / "rehearse-case2.py")
r = importlib.util.module_from_spec(spec)
spec.loader.exec_module(r)
wt = r.open_branch(Path(tempfile.mkdtemp(prefix="restore-")), "release-1.0")
try:
    r.set_version(wt, "1.1", "1.0")
    sha = r.commit(wt, "Back to release 1.0")
    r.git(wt, "push", "-q", "-f", r.URL, "HEAD:refs/heads/release-1.0")
    r.deliver(wt, "release-1.0", r.new_mr("release-1.0", "Back to release 1.0"), sha, '"1.0"')
finally:
    subprocess.run(["git", "-C", str(r.REPO), "worktree", "remove", "--force", str(wt)], capture_output=True)
