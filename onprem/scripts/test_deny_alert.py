import importlib.util, unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("deny_alert", Path(__file__).with_name("deny-alert.py"))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)


def event(action, name, when):
    return {"reason": "PolicyViolation", "action": action, "eventTime": when,
            "involvedObject": {"name": "p"}, "related": {"kind": "Pod", "namespace": "ns", "name": name}}


class Blocked(unittest.TestCase):
    def test_only_blocked_one_per_resource_newest_wins(self):
        got = m.blocked([event("Resource Blocked", "a", "2"), event("Resource Blocked", "a", "1"),
                         event("Resource Passed", "b", "3")])
        self.assertEqual(list(got), ["[ADMISSION DENY] p: Pod ns/a"])
        self.assertEqual(got["[ADMISSION DENY] p: Pod ns/a"]["eventTime"], "2")

    def test_closed_issue_covers_only_older_denials(self):
        found = m.blocked([event("Resource Blocked", "a", "2026-12-05T10:00:00.5Z")])
        title = next(iter(found))
        closed = {"title": title, "state": "closed", "created_at": "2026-12-05T11:00:00.000Z"}
        self.assertEqual(m.unreported(found, [closed]), [])
        closed["created_at"] = "2026-12-05T09:00:00.000Z"
        self.assertEqual(m.unreported(found, [closed]), [title])
        self.assertEqual(m.unreported(found, [dict(closed, state="opened")]), [])


if __name__ == "__main__":
    unittest.main()
