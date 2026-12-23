"""Checks of the report half without Claude or GitHub: /usr/bin/python3 tests/test_report.py"""
import importlib
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import zipfile
from pathlib import Path

REPORT = Path(__file__).resolve().parent.parent / "report"
sys.path.insert(0, str(REPORT))
A, B, C = "2026-12-22_202144_bug", "2026-12-22_202328_bug", "2026-12-22_210000_request"
FAKE = r'''#!/usr/bin/python3
import json, os, re, subprocess, sys, time
mid = re.search(r"moment (\S+)\.", sys.argv[2]).group(1)
plan = json.load(open(os.environ["PLAN"]))[mid]
if plan == "limit":
    print(json.dumps({"is_error": True, "result": "You've hit your weekly limit · resets 3am"})); sys.exit(1)
if plan == "sleep": time.sleep(60)
if plan == "nothing": print(json.dumps({"result": "I could not", "total_cost_usd": 0.5})); sys.exit()
os.chdir(os.environ["SBC_NIGHT"] + "/night"); open("left-behind.txt", "w").write("x"); open(os.environ["TMPDIR"] + "/secret.txt", "w").write("x"); open("README.md", "a").write("mess")
f = os.environ["PLAN"] + ".r"; json.dump(plan, open(f, "w"))
subprocess.run(["/usr/bin/python3", os.environ["HELPER"], "result", mid, f], check=True)
print(json.dumps({"result": "ok", "total_cost_usd": 1.5}))
'''


def sh(*a, cwd=None):
    return subprocess.run(a, cwd=cwd, check=True, capture_output=True, text=True).stdout


class Report(unittest.TestCase):
    def setUp(self):
        self.t = tempfile.TemporaryDirectory()
        t = self.root = Path(self.t.name)
        self.home, self.power = t / "home", t / "power"
        self.power.write_text("ac")
        os.environ.update(SBC_HOME=str(self.home), SBC_NIGHT=str(t / "work"), SBC_POWER=str(self.power), SBC_CLAUDE=str(t / "claude"), SBC_APP="/usr/bin/true", PLAN=str(t / "plan"), HELPER=str(REPORT / "moments.py"))
        import moments, night
        self.M, self.N = importlib.reload(moments), importlib.reload(night)
        self.M.RUN.mkdir(parents=True)
        self.M.MOMENTS.mkdir()
        (t / "claude").write_text(FAKE)
        (t / "claude").chmod(0o700)

    def tearDown(self):
        self.t.cleanup()

    def moment(self, mid, picture=True):
        d = self.M.MOMENTS / mid
        (d / "pictures").mkdir(parents=True)
        (d / "clip.json").write_text(json.dumps({"moment": {"kind": mid[18:], "start": 0, "markedAt": 30, "end": 40, "how": "voice"}, "parts": []}))
        (d / "words.txt").write_text("Pineapple bug the list <script>alert(1)</script>")
        (d / "notes.jsonl").write_text('{"kind":"error","t":31,"tab":1,"text":"x"}\n{"kind":"error","t":32,"tab":1,"text":"x"}\n')
        if picture:
            (d / "pictures/after-000.0.jpg").write_text("x")
        return d

    def good(self, kind="small_bug", **more):
        r = {"result": kind, "title": "The list is empty", "line": "Nothing shows.", "tested": "dev server", "picture": "after-000.0.jpg"}
        if kind in ("your_call", "request", "serious_bug", "idea") or kind == "small_bug" and "known" not in more:
            r["deliver"] = "Show the list.\nMore."
        if kind == "your_call":
            r["question"] = "Keep or change?"
        return {**r, **more}

    def repo(self):
        up, w = self.root / "up.git", self.root / "work/night"
        sh("git", "init", "-q", "--bare", "-b", "dev", str(up))
        sh("git", "clone", "-q", str(up), str(w))
        for k, v in (("user.name", "T"), ("user.email", "t@example.com")):
            sh("git", "config", k, v, cwd=w)
        (w / "README.md").write_text("# The app\n")
        sh("git", "checkout", "-q", "-B", "dev", cwd=w)
        sh("git", "add", "-A", cwd=w)
        sh("git", "commit", "-qm", "start", cwd=w)
        sh("git", "push", "-q", "origin", "dev", "dev:main", cwd=w)
        self.home.mkdir(exist_ok=True)
        (self.home / "project.json").write_text(json.dumps({"id": "", "name": "Demo", "addresses": ["https://demo.example"], "repo": str(up), "branches": ["dev"]}))
        import moments, night
        self.M, self.N = importlib.reload(moments), importlib.reload(night)
        return up, w

    def night(self, plan, everything=True):
        (self.root / "plan").write_text(json.dumps(plan))
        if everything:
            self.N.ALL.write_text("")
        self.N.main()
        return self.M.read(self.N.STATUS)

    # ---- results
    def test_results_are_checked(self):
        self.moment(A)
        self.moment(B)
        M = self.M
        for bad in [self.good("nonsense"), self.good(title=""), self.good(title="x" * 91), self.good(picture="../clip.json"), self.good(picture=""), self.good(known="X-1"), self.good(deliver=""), self.good("request", known=B), self.good("request", deliver=""), self.good("your_call", question=""),
                    self.good(known="2026-01-01_000000_bug"), self.good(extra="x"), [], [self.good(), "x"], [self.good()] * 13]:
            with self.assertRaises(M.Refused, msg=str(bad)[:80]):
                M.store(A, bad)
        for bad in ["../x", "2026-12-22_202144_bug/../..", "nope"]:
            with self.assertRaises(M.Refused):
                M.store(bad, self.good())
        for ok in [self.good(), self.good(known=B), *[self.good(k) for k in M.RESULTS if k != "small_bug"]]:
            M.store(A, ok)

    def test_page_is_safe_and_complete(self):
        self.moment(A)
        self.moment(B)
        self.moment(C)
        self.M.store(A, self.good("your_call", title="<b>x</b>"))
        self.M.store(C, self.good("request"))
        self.M.page()
        p = (self.M.MOMENTS / "report.html").read_text()
        self.assertNotIn("<script>alert", p)
        self.assertNotIn("<b>x", p)
        for s in ("Keep", "Change", "Not studied yet", "Please work on this.", "Unresolved", "Archive", "Removed"):
            self.assertIn(s, p)
        self.assertEqual(p.count('data-id='), 3)
        self.assertEqual(self.M.counts(), {"study": 1, "waiting": 2, "unresolved": 0, "new": 2})

    # ---- answers
    def place(self, m):
        return self.M.read(self.M.MOMENTS / m / "place.json", {"place": "new"})["place"]

    def test_answers(self):
        M = self.M
        d = self.moment(A)
        M.store(A, self.good("your_call"))
        M.act(A, "change")
        self.assertEqual((M.read(d / "result.json")["result"], self.place(A)), ("request", "unresolved"))
        with self.assertRaises(M.Refused):
            M.act(A, "ok")   # a request does not go away without being resolved
        M.act(A, "resolve")
        self.assertEqual(self.place(A), "archive")
        with self.assertRaises(M.Refused):
            M.act(A, "again", "x")
        M.act(A, "restore")
        M.act(A, "again", "look at the legend")
        o = M.read(d / "owner.json")[0]
        self.assertEqual((M.to_review(), o["said"], o["then"]["title"]), ([A], "look at the legend", "The list is empty"))
        M.page()
        p = (M.MOMENTS / "report.html").read_text()
        self.assertIn("Sent to Claude.", p)
        self.assertIn("look at the legend", p)
        M.store(A, self.good("your_call"))
        M.act(A, "ok")
        self.assertTrue((d / "pictures/after-000.0.jpg").exists())
        M.act(A, "restore")
        M.act(A, "remove")
        self.assertEqual((self.place(A), M.to_study()), ("removed", []))

    def test_not_a_bug(self):
        M = self.M
        self.moment(B)
        M.store(B, self.good())
        with self.assertRaises(M.Refused):
            M.act(B, "ok")
        M.act(B, "withdraw")
        self.assertEqual(self.place(B), "archive")
        M.page()
        self.assertIn("You said it is not a bug.", (M.MOMENTS / "report.html").read_text())
        M.act(B, "restore")
        self.assertEqual((self.place(B), "withdrawn" in M.read(M.MOMENTS / B / "result.json")), ("new", False))

    def test_one_prompt_for_several(self):
        M = self.M
        for m, k in ((A, "small_bug"), (B, "serious_bug"), (C, "request")):
            self.moment(m)
            M.store(m, self.good(k))
        t = M.copy([A, B, C])
        self.assertEqual(t.count("Please work on this."), 1)
        for s in ("These 3 items", "1. Small bug", "2. Serious bug", "3. Request", "Show the list.\nMore."):
            self.assertIn(s, t)
        self.assertEqual({self.place(m) for m in (A, B, C)}, {"unresolved"})
        self.assertTrue(M.copy([C]).startswith("Please work on this."))
        M.act(C, "resolve")
        with self.assertRaises(M.Refused):
            M.copy([B, C])

    def test_ideas_are_planned_not_built(self):
        M = self.M
        I, J = "2026-12-22_220000_idea", "2026-12-22_220100_idea"
        for m, k in ((I, "idea"), (J, "idea"), (B, "serious_bug")):
            self.moment(m)
            M.store(m, self.good(k))
        M.store(I, self.good("idea", deliver="I want this. " * 500))
        with self.assertRaises(M.Refused):
            M.store(B, self.good("request", deliver="x" * 12001))
        with self.assertRaises(M.Refused):
            M.copy([I, B])
        self.assertEqual(self.place(I), "new")
        self.assertTrue(M.copy([I]).startswith("Help me think this through."))
        self.assertIn("These 2 ideas", M.copy([I, J]))
        with self.assertRaises(M.Refused):
            M.act(I, "ok")
        M.act(I, "resolve")
        self.assertEqual((self.place(I), self.place(J)), ("archive", "unresolved"))
        M.page()

    def test_one_moment_becomes_several_items(self):
        M, N = self.M, "2026-12-22_220000_note"
        d = self.moment(N)
        (d / "part-1.mov").write_text("film")
        with self.assertRaises(M.Refused):   # all or nothing
            M.store(N, [self.good("request"), self.good("nonsense")])
        self.assertEqual(len(M.all_moments()), 1)
        M.store(N, [self.good("serious_bug"), self.good("request", title="Sort it"), self.good("idea")])
        self.assertEqual([(m["id"], m["result"]["result"]) for m in M.all_moments()], [(N, "serious_bug"), (N + "-2", "request"), (N + "-3", "idea")])
        self.assertEqual((M.MOMENTS / (N + "-3") / "part-1.mov").read_text(), "film")
        self.assertEqual([m["id"] for m in M.siblings(N + "-2")], [N, N + "-3"])
        M.page()
        p = (M.MOMENTS / "report.html").read_text()
        for i in (1, 2, 3):
            self.assertIn(f"Item {i} of 3 from one note.", p)
        # each lives on its own: one is deleted for good, the others keep the clip
        M.act(N, "remove")
        M.write(d / "place.json", {**M.read(d / "place.json"), "at": time.time() - 31 * 86400})
        M.tidy()
        self.assertFalse(d.exists())
        self.assertTrue((M.MOMENTS / (N + "-2") / "part-1.mov").exists())
        M.act(N + "-2", "again", "there was one more")
        M.store(N + "-2", [self.good("request"), self.good("small_bug")])
        self.assertEqual([m["id"] for m in M.all_moments()], [N + "-2", N + "-3", N + "-4"])
        f = self.root / "s.pineapplebugs"
        M.export(f, [N + "-2", N + "-3"])
        M = self.other_mac("mine")
        self.assertTrue(M.take_in(f).startswith("2 items"))
        self.assertEqual(M.to_study(), [])

    def test_move_to_another_group(self):
        M = self.M
        d = self.moment(A)
        M.store(A, self.good())
        M.act(A, "group", "request")
        r = M.read(d / "result.json")
        self.assertEqual((r["result"], self.place(A)), ("request", "new"))
        self.assertIn("Show the list.", M.copy([A]))
        M.act(A, "group", "idea")
        self.assertTrue(M.copy([A]).startswith("Help me think"))
        M.act(A, "group", "bug")
        self.assertEqual(M.read(d / "result.json")["result"], "serious_bug")
        self.moment(B)
        M.store(B, self.good())
        M.act(B, "group", "request")
        for bad in ("request", "", "expected"):
            with self.assertRaises(M.Refused):
                M.act(B, "group", bad)
        M.act(B, "later")
        M.page()

    def project(self, **more):
        """A second project below the first one's folder."""
        h = self.home / "projects/shop"
        (h / "run").mkdir(parents=True)
        (h / "moments").mkdir()
        (h / "project.md").write_text("notes")
        (h / "project.json").write_text(json.dumps({"id": "shop", "name": "Shop", "addresses": ["https://shop.example"], "build": "/shop-deliver", "plan": "", "branches": ["dev"], **more}))
        return h

    def test_another_project_has_its_own_rules(self):
        self.project()
        f = self.root / "b.pineapplebugs"
        self.moment(C)
        self.M.export(f, [C])
        M = self.other_mac("home/projects/shop")
        self.assertEqual((M.all_moments(), "pineapple" in M.trigger()), ([], True))
        with self.assertRaises(M.Refused):
            M.take_in(f)   # the first project's file
        self.moment(A)
        self.moment(B)
        for bad in (self.good(deliver=""), self.good(known="X-1")):
            with self.assertRaises(M.Refused):
                M.store(A, bad)
        M.store(A, self.good(deliver="Make the list show."))
        M.store(B, self.good(known=A))
        self.assertTrue(M.copy([A]).startswith("/shop-deliver Make the list show."))
        M.act(B, "later")
        self.assertEqual((self.place(A), self.place(B)), ("unresolved", "unresolved"))
        M.act(A, "group", "idea")
        self.assertTrue(M.copy([A]).startswith("Help me think this through."))
        M.page()
        p = (M.MOMENTS / "report.html").read_text()
        self.assertIn("Shop: spoken bugs", p)

    def other_mac(self, name):
        """Everything after this happens on another Mac."""
        import moments
        os.environ["SBC_HOME"] = str(self.root / name)
        self.M = importlib.reload(moments)
        self.M.RUN.mkdir(parents=True, exist_ok=True)
        self.M.MOMENTS.mkdir(exist_ok=True)
        return self.M

    def test_a_colleague_sends_items(self):
        M, f = self.M, self.root / "x.pineapplebugs"
        M.person = lambda: "Sam <b>Lee</b>"
        for m in (A, B, C):
            self.moment(m)
            (M.MOMENTS / m / "part-1.mov").write_text("film")
        M.store(A, self.good())
        (M.MOMENTS / C / "private.txt").write_text("not for others")
        M.export(f, [A, B, C])
        self.assertEqual({self.place(m) for m in (A, B, C)}, {"archive"})
        self.assertNotIn("private", " ".join(zipfile.ZipFile(f).namelist()))
        with self.assertRaises(M.Refused):
            M.export(f, [A])
        M = self.other_mac("mine")
        self.moment(B)   # recorded here in the same second
        c = M.read(M.MOMENTS / B / "clip.json")
        c["moment"]["markedAt"] = 31
        M.write(M.MOMENTS / B / "clip.json", c)
        self.assertEqual(M.take_in(f), "3 items from Sam <b>Lee</b>")
        self.assertEqual([m["id"] for m in M.all_moments()], [A, B, B + "-2", C])
        self.assertEqual((M.read(M.MOMENTS / A / "result.json")["title"], M.to_study()), ("The list is empty", [B, B + "-2", C]))
        self.assertTrue((M.MOMENTS / A / "pictures/after-000.0.jpg").exists() and (M.MOMENTS / C / "part-1.mov").exists())
        self.assertEqual(M.take_in(f), "0 items from Sam <b>Lee</b>, 3 already here")
        M.page()
        p = (M.MOMENTS / "report.html").read_text()
        self.assertIn("From Sam &lt;b&gt;Lee&lt;/b&gt;", p)
        g = self.root / "y.pineapplebugs"
        M.export(g, [C])   # passed on: it still says who said it
        M = self.other_mac("third")
        M.take_in(g)
        self.assertEqual(M.all_moments()[0]["from"]["name"], "Sam <b>Lee</b>")

    def test_the_same_app_has_another_id_elsewhere(self):
        """A colleague without Claude has a simple project; its items fit the one with the same address."""
        self.M.write(self.home / "settings.json", {"projectName": "Shop", "addresses": ["https://shop.example"]})
        self.project()
        M, f = self.other_mac("home"), self.root / "z.pineapplebugs"
        self.moment(A)
        M.export(f, [A])
        self.assertTrue(self.other_mac("home/projects/shop").take_in(f).startswith("1 item"))
        self.M.write(self.root / "other/settings.json", {"addresses": ["https://else.example"]}) if (self.root / "other").mkdir() is None else None
        with self.assertRaises(self.other_mac("other").Refused):
            self.M.take_in(f)

    def test_a_bad_file_is_refused(self):
        M = self.M
        def make(items, files, **about):
            f = self.root / "bad.pineapplebugs"
            with zipfile.ZipFile(f, "w") as z:
                z.writestr("manifest.json", json.dumps({"format": 1, "from": "X", "items": items, **about}))
                for k, v in files.items():
                    z.writestr(k, v)
            return f
        clip = json.dumps({"moment": {"kind": "bug", "start": 0, "markedAt": 30, "end": 40, "how": "voice"}, "parts": [{"file": "../../x.mov", "start": 0, "end": 1, "picture": True}]})
        (self.root / "text").write_text("hello")
        for f in (self.root / "text", self.root / "none", make([], {}), make([{"id": "../../evil"}], {}), make([{"id": A}], {}), make([{"id": A}], {A + "/clip.json": "[]"}), make([{"id": A}], {A + "/clip.json": clip}, format=2)):
            with self.assertRaises(M.Refused):
                M.take_in(f)
        self.assertEqual(M.all_moments(), [])
        M.take_in(make([{"id": A}], {A + "/clip.json": clip, A + "/../../../evil.txt": "x", A + "/run.sh": "x", A + "/place.json": "{}", A + "/pictures/../../e.jpg": "x",
                                     A + "/result.json": json.dumps({**self.good("request"), "result": "nonsense"}), A + "/owner.json": '[{"said": "x"}]'}))
        self.assertEqual(sorted(f.name for f in (M.MOMENTS / A).iterdir()), ["clip.json", "from.json", "pictures"])
        self.assertEqual((M.read(M.MOMENTS / A / "clip.json")["parts"], M.to_study()), ([], [A]))
        self.assertEqual([p.name for p in self.root.rglob("*evil*")] + [p.name for p in self.root.rglob("e.jpg")], [])

    def test_time_tidies_up(self):
        M = self.M
        D = "2026-12-22_220000_bug"
        for m, k in ((A, "expected"), (B, "your_call"), (C, "already_fixed"), (D, "expected")):
            self.moment(m)
            M.store(m, self.good(k))
            r = M.read(M.MOMENTS / m / "result.json")
            r["at"] = 0
            M.write(M.MOMENTS / m / "result.json", r)
        old = time.time() - 8 * 86400
        M.write(M.RUN / "seen.json", {A: old, B: old})
        M.act(D, "remove")
        M.tidy()
        self.assertEqual([self.place(m) for m in (A, B, C, D)], ["archive", "new", "new", "removed"])   # B waits for the owner, C was never seen
        for m in (A, D):
            M.write(M.MOMENTS / m / "place.json", {**M.read(M.MOMENTS / m / "place.json"), "at": time.time() - 31 * 86400})
        M.tidy()
        self.assertFalse((M.MOMENTS / D).exists())
        self.assertEqual(sorted(f.name for f in (M.MOMENTS / A).iterdir()), ["clip.json", "place.json", "result.json"])
        M.page()
        M.act(A, "restore")
        M.page()

    # ---- the night
    def test_a_whole_night(self):
        up, w = self.repo()
        for m in (A, B, C):
            self.moment(m)
        s = self.night({A: self.good(), B: self.good(known=A), C: self.good("request")})
        self.assertEqual((s["state"], s["sentence"].split(": ", 1)[1], s["cost"]), ("done", "3 moments studied.", 4.5))
        self.assertEqual(sh("git", "rev-list", "--count", "dev", cwd=up).strip(), "1", "nothing is ever pushed")
        self.assertEqual((w / "README.md").read_text(), "# The app\n")
        self.assertFalse((self.home / "run/night-work").exists(), "a study's own files are deleted")

    def test_usage_limit_keeps_the_rest(self):
        self.repo()
        for m in (A, B, C):
            self.moment(m)
        s = self.night({A: self.good("expected"), B: "limit", C: self.good("request")})
        self.assertEqual(s["state"], "stopped")
        self.assertIn("1 moment studied. It stopped because Claude's usage limit was reached. 2 not studied yet", s["sentence"])
        self.assertEqual(self.M.to_study(), [B, C])

    def test_battery_and_stop(self):
        self.repo()
        self.moment(A)
        self.power.write_text("battery")
        self.assertIn("0 moments studied. It stopped because the Mac went on battery", self.night({})["sentence"])
        self.power.write_text("ac")
        for act, why in ((lambda: self.power.write_text("battery"), "battery"), (lambda: (self.power.write_text("ac"), self.N.STOP.write_text("")), "you stopped it")):
            self.power.write_text("ac")
            threading.Timer(4, act).start()
            t = time.time()
            self.assertIn(why, self.night({A: "sleep"})["sentence"])
            self.assertLess(time.time() - t, 12)
        self.assertEqual(self.M.to_study(), [A])

    def test_gives_up_after_three_tries(self):
        self.repo()
        self.moment(A)
        for n in range(3):
            self.assertEqual(len(self.M.to_study()), 1)
            self.night({A: "nothing"})
        self.assertEqual(self.M.all_moments()[0]["result"]["result"], "not_reproduced")

    def test_sent_back_is_studied_alone_and_on_battery(self):
        self.repo()
        for m in (A, B):
            self.moment(m)
        self.M.store(A, self.good("expected"))
        self.M.act(A, "again", "it is wrong")
        self.power.write_text("battery")
        s = self.night({A: self.good("request")}, everything=False)
        self.assertIn("1 moment studied.", s["sentence"])
        self.assertEqual((self.M.to_review(), self.M.to_study()), ([], [B]))

    def test_stop_during_a_review_takes_the_rest(self):
        up, w = self.repo()
        for m in (A, B):
            self.moment(m)
        self.M.store(A, self.good("expected"))
        self.M.act(A, "again", "it is wrong")
        real = self.N.study
        def study(*a):
            if a[0] == A:
                self.N.ALL.write_text("")
            else:
                self.assertEqual(sh("git", "config", "remote.origin.pushurl", cwd=w).strip(), "no-pushing-while-studying")
            return real(*a)
        self.N.study = study
        self.assertIn("2 moments studied.", self.night({A: self.good("request"), B: self.good()}, everything=False)["sentence"])

    def test_phrases_alone_are_not_studied(self):
        self.repo()
        for m, w in ((A, "Pine apple note. Pineapple done. Pineapplebug, pineapple stop."), (B, "Pineapple note the total is wrong. Pineapple done")):
            (self.moment(m) / "words.txt").write_text(w)
        s = self.night({B: self.good("expected")})
        self.assertEqual((s["cost"], self.place(A), self.place(B)), (1.5, "removed", "new"))

    def test_nothing_to_do_starts_nothing(self):
        self.assertIsNone(self.night({}))

    def test_projects_are_studied_one_after_the_other(self):
        up, w = self.repo()
        h = self.project(repo=str(up), prepare="echo x >> ../prepared")
        (h / "files/data").mkdir(parents=True)
        (h / "files/data/users.json").write_text("made up")
        self.moment(A)
        shop = h / "moments"
        os.rename(self.moment(C), shop / C)
        (self.root / "plan").write_text(json.dumps({A: self.good("expected"), C: self.good("request")}))
        for x in (self.home, h):
            (x / "run/night.all").write_text("")
        env = {k: v for k, v in os.environ.items() if k != "SBC_HOME"}
        env["HOME"] = str(self.root / "user")   # there the first project's folder is where it always is
        (self.root / "user").mkdir()
        os.symlink(self.home, self.root / "user/.pineapple-bug-capture")
        subprocess.run(["/usr/bin/python3", str(REPORT / "night.py")], env=env, check=True, timeout=60)
        self.assertEqual((self.M.read(self.M.MOMENTS / A / "result.json")["result"], self.M.read(shop / C / "result.json")["result"]), ("expected", "request"))
        for x in (self.home, h):
            self.assertIn("1 moment studied.", json.loads((x / "run/night.json").read_text())["sentence"])
        self.assertEqual((w / "data/users.json").read_text(), "made up")
        self.assertEqual((self.root / "work/prepared").read_text(), "x\n")

    # ---- projects and their set-up
    def tool(self, script, *a, input=None, ok=True):
        env = {**os.environ, "SBC_ROOT": str(self.home), "PYTHONDONTWRITEBYTECODE": "1"}
        r = subprocess.run(["/usr/bin/python3", str(REPORT / script), *a], input=input, env=env, capture_output=True, text=True, timeout=60)
        self.assertEqual(r.returncode == 0, ok, r.stdout + r.stderr)
        return r.stdout if ok else r.stderr

    def draft(self, name="draft", **more):
        d = self.root / name
        (d / "actions").mkdir(parents=True, exist_ok=True)
        (d / "project.json").write_text(json.dumps({"id": "shop", "name": "Shop", "addresses": ["https://shop.example", "http://localhost:8090"], **more}))
        for f in ("project.md", "README.md"):
            (d / f).write_text("# Shop\n" + "How it works. " * 20)
        return d

    def test_a_project_comes_and_goes(self):
        import shutil
        shutil.copytree(REPORT.parent / "extension", self.home / "extension")
        self.M.write(self.home / "settings.json", {"projectName": "Demo", "addresses": ["https://demo.example"]})
        d = self.draft()
        for _ in range(2):   # adding again updates
            self.assertEqual(self.tool("projects.py", "add", str(d)), "Shop is ready.\n")
        man = lambda: json.loads((self.home / "extension/manifest.json").read_text())["content_scripts"][0]["matches"]
        self.assertEqual(man(), ["http://localhost/*", "https://demo.example/*", "https://shop.example/*"])
        self.assertIn('"http://localhost:8090"', (self.home / "extension/config.js").read_text())
        self.tool("projects.py", "remove", "first")
        self.assertIn("last project", self.tool("projects.py", "remove", "shop", ok=False))
        self.assertNotIn("https://demo.example/*", man())
        (self.home / "moments/x").mkdir()
        self.tool("projects.py", "tidy")
        self.assertTrue((self.home / "moments/x").exists(), "kept for 30 days")
        self.tool("projects.py", "restore", "first")
        self.tool("projects.py", "remove", "shop")
        p = self.home / "projects/shop/project.json"
        p.write_text(json.dumps({**json.loads(p.read_text()), "removed": time.time() - 31 * 86400}))
        self.tool("projects.py", "tidy")
        self.assertFalse(p.parent.exists())
        self.assertTrue((self.home / "moments/x").exists())

    def test_without_a_project(self):
        """After installing there is only a placeholder. The first real project takes its place, and cannot be the last to go."""
        import shutil
        shutil.copytree(REPORT.parent / "extension", self.home / "extension")
        names = lambda: [p["id"] for p in json.loads(self.tool("projects.py", "list")) if not p["removed"]]
        self.tool("projects.py", "addon")
        self.assertEqual((names(), json.loads((self.home / "extension/manifest.json").read_text())["host_permissions"]), (["first"], ["https://no-project.invalid/*"]))
        self.tool("projects.py", "add", str(self.draft()))
        self.assertEqual(names(), ["shop"])
        self.assertIn("last project", self.tool("projects.py", "remove", "shop", ok=False))

    def test_a_bad_set_up_is_refused(self):
        act = {"id": "todo", "label": "Add to list", "for": ["request"], "script": "todo.sh"}
        for bad in ({"id": "../x"}, {"id": "first"}, {"addresses": ["https://*"]}, {"addresses": []}, {"name": ""}, {"repo": "--upload-pack=x", "branches": ["main"]}, {"repo": "https://x/y"}, {"repo": "https://x/y", "branches": ["-x"]},
                    {"colour": "red"}, {"actions": [act]}, {"actions": [{**act, "script": "../x.sh"}]}, {"actions": [{**act, "prompt": "{item}"}]}, {"actions": [{"id": "a", "label": "x", "for": ["request"], "prompt": "no place"}]}, {"actions": [{**act, "for": ["everything"]}]}):
            self.assertIn("Not ready", self.tool("projects.py", "add", str(self.draft(**bad)), ok=False), bad)
        d = self.draft()
        os.symlink("/etc/hosts", d / "actions/hosts")
        self.assertIn("links", self.tool("projects.py", "add", str(d), ok=False))
        self.assertFalse((self.home / "projects").exists())

    def test_own_buttons(self):
        d = self.draft(actions=[{"id": "todo", "label": "Add to list", "for": ["request"], "script": "todo.sh", "then": "archive"}, {"id": "ask", "label": "Ask <b>", "for": ["request", "expected"], "prompt": "Look at this:\n{item}", "then": "unresolved"}])
        (d / "actions/todo.sh").write_text('grep -o \'"title": "[^"]*"\' >> list.txt; [ -f refuse ] && { echo "the list is locked" >&2; exit 1; }; echo "Added to the list"')
        self.tool("projects.py", "add", str(d))
        M = self.other_mac("home/projects/shop")
        self.moment(A)
        self.moment(B)
        M.store(A, self.good("request", title="Sort; rm -rf \\$HOME"))
        M.store(B, self.good("expected"))
        M.page()
        p = (M.MOMENTS / "report.html").read_text()
        self.assertEqual((p.count('data-act=own data-own="todo"'), p.count('data-act=own data-own="ask"')), (1, 2))
        self.assertIn("Ask &lt;b&gt;", p)
        with self.assertRaises(M.Refused):
            M.run("todo", [B])
        (M.HOME / "refuse").write_text("")
        with self.assertRaisesRegex(M.Refused, "the list is locked"):
            M.run("todo", [A])
        self.assertEqual(self.place(A), "new")
        (M.HOME / "refuse").unlink()
        self.assertEqual((M.run("todo", [A]), self.place(A)), ({"say": "Added to the list"}, "archive"))
        self.assertIn("rm -rf", (M.HOME / "list.txt").read_text())
        out = M.run("ask", [B])["copy"]
        self.assertTrue(out.startswith("Look at this:\nThe list is empty") and self.place(B) == "unresolved", out)

    def test_a_command_stands_once_in_a_prompt(self):
        d = self.draft(build="/ship", plan="/think", actions=[{"id": "list", "label": "Add to the list", "for": ["small_bug"], "prompt": "/add-bug {item}", "then": "archive"}, {"id": "todo", "label": "Todo", "for": ["small_bug"], "script": "todo.sh"}])
        (d / "actions/todo.sh").write_text("echo Done")
        self.tool("projects.py", "add", str(d))
        M = self.other_mac("home/projects/shop")
        D = "2026-12-22_210100_note"
        for m in (A, B, C, D):
            self.moment(m)
        M.store(A, self.good(deliver="/ship Show the list.\n/add-bug then run /ship on /shipping/x"))
        M.store(B, self.good(title="Second", deliver="/add-bug Fix it."))
        M.store(C, self.good("request"))
        r = self.good(title="Third", listed="BUG-12")
        r.pop("deliver")
        M.store(D, r)
        one = M.prompt([m for m in M.all_moments() if m["id"] != D])
        self.assertEqual((one.startswith("/ship These 3 items"), len(__import__("re").findall(r"/(?:ship|add-bug|think)(?![\w/])", one))), (True, 1), one)
        self.assertIn("then run ship on /shipping/x", one)
        M.page()
        p = (M.MOMENTS / "report.html").read_text()
        self.assertEqual((p.count("Select all 2 for “Add to the list”"), "Already on the project&#x27;s list: BUG-12" in p or "Already on the project's list: BUG-12" in p, "for “Todo”" in p), (1, True, False))
        for ids, a in (([A, C], "list"), ([A, D], "list"), ([A, B], "todo"), ([], "list")):
            with self.assertRaises(M.Refused):
                M.run(a, ids)
        out = M.run("list", [A, B])
        self.assertEqual((out["copy"].startswith("/add-bug These 2 items"), out["copy"].count("/add-bug"), out["copy"].count("/ship "), out["say"][:7]), (True, 1, 0, "2 items"), out["copy"])
        self.assertEqual([self.place(m) for m in (A, B, C, D)], ["archive", "archive", "new", "new"])
        M.act(D, "ok")   # already on the list: only for information
        self.assertEqual(self.place(D), "archive")
        with self.assertRaises(M.Refused):
            M.check(C, self.good("request", listed="BUG-1"))

    def test_the_set_up_goes_with_the_code(self):
        code = self.root / "code"
        code.mkdir()
        sh("git", "init", "-q", str(code))
        (code / ".gitignore").write_text("local/secret.txt\n")
        d = self.draft(source=str(code), actions=[{"id": "todo", "label": "Todo", "for": ["idea"], "script": "todo.sh"}])
        (d / "actions/todo.sh").write_text("echo Done")
        for f in ("local/secret.txt", "local/.env", "data/people.json"):
            (d / "files" / f).parent.mkdir(parents=True, exist_ok=True)
            (d / "files" / f).write_text("made up")
        self.tool("projects.py", "add", str(d))
        said = self.tool("projects.py", "share", "shop")
        there = code / ".pineapple-bug-capture"
        have = lambda: sorted(f.relative_to(there).as_posix() for f in there.rglob("*") if f.is_file())
        self.assertEqual(have(), ["README.md", "actions/todo.sh", "files/data/people.json", "project.json", "project.md"])
        self.assertTrue("local/.env" in said and "local/secret.txt" in said and "Nothing was committed" in said, said)
        self.assertNotIn(str(self.root), (there / "project.json").read_text())
        # taken over again from the code: what git did not carry stays
        (there / "files/data/people.json").write_text("newer")
        self.tool("projects.py", "add", str(there))
        h = self.home / "projects/shop"
        self.assertEqual(((h / "files/data/people.json").read_text(), (h / "files/local/.env").read_text()), ("newer", "made up"))
        self.assertEqual(Path(json.loads((h / "project.json").read_text())["source"]), code.resolve())
        # a new project whose code brings a set-up starts from it
        req = self.root / "request.json"
        req.write_text(json.dumps({"name": "Other", "address": "https://other.example", "source": str(code), "about": ""}))
        pid = self.tool("setup.py", "new", str(req)).strip()
        r = json.loads((self.home / "setup" / pid / "draft/project.json").read_text())
        self.assertEqual((pid, r["name"], r["addresses"][0], r["actions"][0]["id"]), ("shop-2", "Other", "https://other.example", "todo"))
        self.assertTrue((self.home / "setup" / pid / "draft/actions/todo.sh").is_file())
        self.assertIn("came with a set-up", (self.home / "setup" / pid / "first.txt").read_text())
        self.tool("setup.py", "trial", "shop")   # also for a project that was added without the chat
        self.assertIn("try-out", json.loads((self.home / "setup/shop/chat.json").read_text())[-1]["text"])
        # a link in its place is never written through
        import shutil
        shutil.rmtree(there)
        (self.root / "elsewhere").mkdir()
        there.symlink_to(self.root / "elsewhere")
        self.assertIn("could not be saved", self.tool("projects.py", "share", "shop"))
        self.assertEqual(list((self.root / "elsewhere").iterdir()), [])

    CHAT = r'''#!/usr/bin/python3
import json, os, sys
a = sys.argv; text = a[a.index("-p") + 1]; plan = os.environ["PLAN"]
open(plan + ".log", "a").write(json.dumps(a) + "\n")
if os.path.exists(plan + ".gone") and "--resume" in a: os.unlink(plan + ".gone"); print("No conversation found with session ID"); sys.exit(1)
if os.path.exists(plan + ".fail"): os.unlink(plan + ".fail"); print(json.dumps({"is_error": True, "result": "limit"})); sys.exit(1)
if "write" in text or "ticked" in text:
    p = json.load(open("project.json")); p.update(json.load(open(plan))); json.dump(p, open("project.json", "w"))
    for f in ("project.md", "README.md"): open(f, "w").write("# Page\n" + text + "How it works. " * 20)
print(json.dumps({"result": "Done.", "session_id": "x"}))
'''

    def test_set_up_in_a_conversation(self):
        up, w = self.repo()
        (self.root / "claude").write_text(self.CHAT)
        plan, req = self.root / "plan", self.root / "request.json"
        plan.write_text(json.dumps({"build": "/ship"}))
        req.write_text(json.dumps({"name": "My Shop", "address": "shop.example/some/page", "source": "", "about": "", "hints": ["a list"]}))
        look = lambda pid: json.loads(self.tool("setup.py", "look", pid))
        pid = self.tool("setup.py", "new", str(req)).strip()
        self.assertEqual((pid, look(pid)["live"], look(pid)["unanswered"]), ("my-shop", False, True))
        self.tool("setup.py", "say", pid, input="")
        s = look(pid)
        self.assertEqual(([c["who"] for c in s["chat"]], s["problems"], s["unanswered"]), (["you", "claude"], [], False))
        self.assertIn("Prompt for bugs and requests starts with: /ship", s["changes"])
        self.assertFalse((self.home / "projects").exists(), "nothing is used before the person says so")
        self.assertEqual(json.loads(self.tool("setup.py", "use", pid)), {"name": "My Shop", "trial": False})
        self.assertEqual((look(pid)["live"], look(pid)["changes"], look(pid)["trial"]), (True, [], True))
        args = [json.loads(x) for x in Path(str(plan) + ".log").read_text().splitlines()]
        self.assertIn("--session-id", args[0])
        self.assertEqual(args[0][args[0].index("--tools") + 1], "Read,Glob,Grep,Write,Edit")
        self.assertTrue(any(x.startswith("Write(//") and x.endswith("/setup/my-shop/draft/**)") for x in args[0]))
        # a change, first with an error, then with a session that is gone
        Path(str(plan) + ".fail").write_text("")
        self.tool("setup.py", "say", pid, input="write it again")
        self.assertIn("could not answer. limit", look(pid)["chat"][-1]["text"])
        Path(str(plan) + ".gone").write_text("")
        plan.write_text(json.dumps({"repo": "https://git.example/x", "branches": ["dev"]}))
        self.tool("setup.py", "say", pid, input="write it again")
        s = look(pid)
        self.assertEqual((s["chat"][-1]["who"], "Rules for the study: changed" in s["changes"], "Git server: https://git.example/x" in s["changes"]), ("claude", True, True))
        self.tool("setup.py", "undo", pid)
        self.assertEqual(look(pid)["changes"], [])
        self.tool("setup.py", "say", pid, input="write it again")
        self.assertTrue(json.loads(self.tool("setup.py", "use", pid))["trial"])
        self.assertIsNone(look(pid)["trial"])

    def test_nothing_is_studied_before_the_try_out(self):
        up, w = self.repo()
        self.moment(A)
        (self.root / "claude").write_text(r'''#!/usr/bin/python3
import json, os
json.dump(json.load(open(os.environ["PLAN"])), open(os.environ["TMPDIR"] + "/trial.json", "w")); print(json.dumps({"result": "x"}))''')
        self.M.write(self.N.TRIAL, {"ok": None, "text": "Not tried out yet."})
        self.assertIn("has not been tried out", self.night({})["sentence"])
        self.assertEqual(self.M.to_study(), [A])
        for ok in (False, True):
            (self.root / "plan").write_text(json.dumps({"ok": ok, "text": "It runs on port 5201."}))
            self.N.trial()
            self.assertEqual(self.M.read(self.N.TRIAL), {"ok": ok, "text": "It runs on port 5201."})
        (self.root / "claude").write_text(FAKE)
        self.assertIn("1 moment studied", self.night({A: self.good("expected")})["sentence"])

    def test_the_code_is_copied_when_it_is_needed(self):
        import shutil
        up, w = self.repo()
        shutil.rmtree(w)
        self.N.P["repo"], self.N.P["branches"] = str(up), ["dev"]
        self.N.fresh()
        self.assertTrue((w / "README.md").is_file())
        # prepared once for each state of the code, and again when the copy is a new one
        self.N.P["prepare"], self.N.P["cleanup"] = "echo x >> .git/prepared-times", "touch .git/cleaned"
        times = lambda: (w / ".git/prepared-times").read_text().count("x")
        self.N.fresh()
        self.N.fresh()
        self.assertEqual(times(), 1)
        shutil.rmtree(w)
        self.N.fresh()
        self.assertEqual(times(), 1)
        self.N.leave_nothing_running()
        self.assertTrue((w / ".git/cleaned").is_file())
        self.N.P["repo"] = str(self.root / "nowhere.git")
        with self.assertRaisesRegex(self.N.Halt, "could not be copied"):
            self.N.fresh()


if __name__ == "__main__":
    unittest.main()
