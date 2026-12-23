#!/usr/bin/python3
"""The moments, their results and the report page. No AI, no network; needs only the Mac's own Python 3.9.

  moments.py list                       every moment and where it stands (JSON)
  moments.py show <id>                  words, notes, pictures, what the owner added (JSON)
  moments.py result <id> <file.json>    check and store the result of one moment, or a list: one item for each thing said
  moments.py act <id> ok|later|resolve|change|withdraw|remove|restore
  moments.py act <id> group bug|request|idea   move an item to another group
  moments.py act <id> again <text>      send it back to Claude with the owner's note
  moments.py copy <id> [<id> ...]       print one prompt for these items and move them to Unresolved
  moments.py run <action> <id> [<id> ...]   run a button of the project's own; prints what happened, or the one prompt to copy
  moments.py export <file> <id> [...]   put items into one file for a colleague, and archive them
  moments.py import <file>              take in a file from a colleague
  moments.py page                       write moments/report.html
  moments.py seen                       the owner opened the report

SBC_HOME names the project's folder. Without it, the project in the tool's own folder is meant.
"""
import datetime as dt
import html
import json
import os
import re
import shutil
import subprocess
import sys
import time
import zipfile
from pathlib import Path

HOME = Path(os.environ.get("SBC_HOME", Path.home() / ".pineapple-bug-capture"))
MOMENTS, RUN = HOME / "moments", HOME / "run"
HERE = Path(__file__).resolve().parent
MOST_ITEMS = 12   # from one moment
KEEP_DAYS = 7     # an item that needs nothing goes to the archive by itself this long after the owner saw it
MEDIA_DAYS = 30   # an archived item keeps its clip and pictures this long; a removed one is deleted then
TABS = {"new": "New", "unresolved": "Unresolved", "archive": "Archive", "removed": "Removed"}

# result -> (heading on the page, waits for the owner)
RESULTS = {
    "serious_bug": ("Serious bug", True),
    "your_call": ("Your call", True),
    "request": ("Request", True),
    "idea": ("Idea", True),
    "not_reproduced": ("Could not reproduce", True),
    "small_bug": ("Small bug", False),
    "already_fixed": ("Already fixed", False),
    "expected": ("Expected behaviour", False),
}
FIELDS = {"result", "title", "line", "detail", "tested", "picture", "question", "deliver", "known", "listed"}


GROUPS = {"bug": "serious_bug", "request": "request", "idea": "idea"}


class Refused(Exception):
    pass


def read(p, default=None):
    try:
        return json.loads(Path(p).read_text())
    except (OSError, ValueError):
        return default


def write(p, data):
    p = Path(p)
    t = p.with_name(f".{p.name}.{os.getpid()}.new")   # the night and the window may write at the same time
    t.write_text(data if isinstance(data, str) else json.dumps(data, indent=2, ensure_ascii=False))
    os.chmod(t, 0o600)
    os.replace(t, p)


# What differs between projects. Another project has its own in <its folder>/project.json (see projects.py).
#   build, plan   the commands a prompt starts with; empty = a prompt in plain words
#   actions       buttons of its own: a prompt to copy, or a script in <its folder>/actions
OWN = read(HOME / "project.json") or {}


def settings():
    base = HOME.parent.parent if OWN.get("id") else HOME
    return {**(read(HERE / "settings.default.json") or read(HERE.parent / "settings.default.json") or {}), **(read(base / "settings.json") or {})}


PROJECT = {"id": "", "name": settings().get("projectName", ""), "addresses": settings().get("addresses", []), "build": "", "plan": "", "branches": [], "actions": [], **OWN}
TODO = ("serious_bug", "request", "idea", "small_bug")   # work for a session of its own


def trigger():
    """Every way the recogniser may write the spoken trigger word, also those of a word used earlier."""
    s = settings()
    out = [s.get("triggerWord", "")] + [x for v in s.get("triggerSpellings", {}).values() for x in v]
    return sorted({re.sub(r"[^a-z0-9]", "", n.lower()) for n in out} - {""}, key=len, reverse=True)


def folder(mid):
    if not re.fullmatch(r"\d{4}-\d\d-\d\d_\d{6}_(note|bug|request|idea)(-\d+)?", mid) or not (MOMENTS / mid / "clip.json").is_file():
        raise Refused(f"there is no moment {mid}")
    return MOMENTS / mid


def all_moments():
    out = []
    for d in sorted(MOMENTS.glob("*/clip.json")):
        d = d.parent
        if d.name.startswith("."):
            continue
        out.append({"id": d.name, "result": read(d / "result.json"), "owner": read(d / "owner.json", []), "place": read(d / "place.json", {"place": "new"}), "from": read(d / "from.json"), "tries": read(d / "tries.json", [])})
    return out


def to_study():
    return [m["id"] for m in all_moments() if not m["result"] and m["place"]["place"] == "new"]


def to_review():
    """The ones the owner sent back with a note: they do not wait for the night."""
    return [m["id"] for m in all_moments() if not m["result"] and m["owner"] and m["place"]["place"] == "new"]


# ---- results ------------------------------------------------------------------------------------

def check(mid, r):
    """One result, cleaned. Raises Refused with the reason."""
    d = folder(mid)
    if not isinstance(r, dict) or set(r) - FIELDS:
        raise Refused(f"unknown fields: {sorted(set(r) - FIELDS) if isinstance(r, dict) else 'not an object'}")
    r = {k: v.strip() for k, v in r.items() if isinstance(v, str) and v.strip()}
    kind = r.get("result")
    if kind not in RESULTS:
        raise Refused(f"result must be one of {', '.join(RESULTS)}")
    need = ["title", "line", "tested"] + (["question", "deliver"] if kind == "your_call" else ["deliver"] if kind in TODO and not (kind == "small_bug" and (r.get("known") or r.get("listed"))) else [])
    for k in need:
        if not r.get(k):
            raise Refused(f"'{k}' is missing")
    for k, most in [("title", 90), ("line", 220), ("detail", 1200), ("question", 200), ("deliver", 12000), ("tested", 600), ("listed", 60)]:
        if len(r.get(k, "")) > most:
            raise Refused(f"'{k}' is longer than {most} characters")
    if r.get("picture") and (Path(r["picture"]).name != r["picture"] or not (d / "pictures" / r["picture"]).is_file()):
        raise Refused("'picture' must be the name of a file in the moment's pictures folder")
    if not r.get("picture") and any((d / "pictures").glob("*.jpg")):
        raise Refused("'picture' is missing: choose the one that shows it best")
    if r.get("known"):   # the id of another moment with the same bug
        if kind != "small_bug":
            raise Refused("only a small bug has 'known'")
        folder(r["known"])
    if r.get("listed") and (kind != "small_bug" or r.get("known")):   # its number or name on a list the project keeps
        raise Refused("only a small bug has 'listed', and not together with 'known'")
    return r


def siblings(mid):
    """The other items that came from the same moment."""
    at = read(MOMENTS / mid / "clip.json")["moment"]["markedAt"]
    return [m for m in all_moments() if m["id"] != mid and m["id"][:17] == mid[:17] and read(MOMENTS / m["id"] / "clip.json")["moment"]["markedAt"] == at]


def split_off(mid):
    """A new item with the same clip, words and pictures. The files are linked, not copied: they take no more space, and each item can be archived or removed alone."""
    d, base = MOMENTS / mid, re.sub(r"-\d+$", "", mid)
    n = 2
    while (MOMENTS / f"{base}-{n}").exists():
        n += 1
    new = MOMENTS / f".split-{base}-{n}"
    shutil.rmtree(new, ignore_errors=True)
    for f in d.rglob("*"):
        name = f.relative_to(d).as_posix()
        if f.is_file() and (name == "from.json" or CARRY.fullmatch(name) and name not in ("result.json", "owner.json")):
            (new / name).parent.mkdir(parents=True, exist_ok=True)
            os.link(f, new / name)
    os.replace(new, MOMENTS / f"{base}-{n}")
    return f"{base}-{n}"


def store(mid, r):
    """One result, or a list of them when several things were said. The first stays with this moment; each other one becomes an item of its own."""
    d, all_ = folder(mid), r if isinstance(r, list) else [r]
    if not 1 <= len(all_) <= MOST_ITEMS:
        raise Refused(f"a list holds 1 to {MOST_ITEMS} results")
    r, *more = [check(mid, x) for x in all_]
    for x in more:
        write(MOMENTS / split_off(mid) / "result.json", {**x, "at": time.time()})
    write(d / "result.json", {**r, "at": time.time()})


def nothing_said(mid):
    """Marked by voice, with nothing said but the phrases themselves: a try-out, not worth a study."""
    d = folder(mid)
    if (read(d / "clip.json")["moment"].get("how") == "shortcut") or read(d / "owner.json", []):
        return False
    said = (d / "words.txt").read_text().lower().replace("'", "") if (d / "words.txt").is_file() else ""
    said = re.sub(rf"\b(?:{'|'.join(' ?'.join(n) for n in trigger())})", " ", said)   # also "snap shot"
    phrase = re.compile(r"notes?|noted|node|bugs?|bog|bud|bag|requests?|ideas?|done|dawn|don|dunn?|gunn|stop|stopped|stock")
    return len([w for w in re.findall(r"[a-z]+", said) if not phrase.fullmatch(w)]) <= 1


# ---- what the owner does ------------------------------------------------------------------------

def put(d, place, how, **more):
    write(d / "place.json", {"place": place, "how": how, "at": time.time(), **more})


def act(mid, what, text=""):
    d = folder(mid)
    r, place = read(d / "result.json"), read(d / "place.json", {"place": "new"})["place"]
    kind = (r or {}).get("result")
    if what == "restore" and place != "new":
        if r:
            r.pop("withdrawn", None)
            r["at"] = time.time()
            write(d / "result.json", r)
        (d / "place.json").unlink()
        return
    if what == "remove" and place in ("new", "unresolved"):
        return put(d, "removed", "removed by you")
    if place in ("archive", "removed") or not r:
        raise Refused(f"'{what}' does not fit this item")
    if what == "again":
        if not text.strip():
            raise Refused("write what the tool should know")
        write(d / "owner.json", read(d / "owner.json", []) + [{"said": text.strip()[:2000], "at": time.time(), "then": {k: v for k, v in r.items() if k != "at"}}])
        for n in ("result.json", "tries.json", "place.json"):
            (d / n).unlink(missing_ok=True)
        return
    if what == "group":
        if GROUPS.get(text, kind) == kind:
            raise Refused("it is in that group already" if text in GROUPS else "choose bug, request or idea")
        r.setdefault("deliver", "\n".join(x for x in (r["title"], r["line"], r.get("detail", "")) if x))
        for k in ("known", "listed", "question"):
            r.pop(k, None)
        r["result"] = GROUPS[text]
        return write(d / "result.json", r)
    if what == "ok" and not to_do(r):
        return put(d, "archive", "kept as it is" if kind == "your_call" else "OK")
    if what == "later" and to_do(r) and place == "new":
        return put(d, "unresolved", "")
    if what == "resolve" and place == "unresolved":
        return put(d, "archive", "resolved")
    if what == "change" and kind == "your_call":
        r.update(result="request", line=r["deliver"].split("\n")[0][:220])
        r.pop("question", None)
        write(d / "result.json", r)
        return put(d, "unresolved", "")
    if what == "withdraw" and kind == "small_bug":
        r["withdrawn"] = True
        write(d / "result.json", r)
        return put(d, "archive", "not a bug")
    raise Refused(f"'{what}' does not fit this item")


def to_do(r):
    """Still needs somebody. A bug that is on the project's own list already is only for information."""
    return r["result"] in TODO and not r.get("listed")


def copyable(m):
    return bool(m["result"]) and m["result"]["result"] in TODO and m["place"]["place"] in ("new", "unresolved")


def plain(text):
    """Without the commands of this project's prompts: a prompt starts with its command once, however many items it holds."""
    known = {t.split()[0] for t in [PROJECT["build"], PROJECT["plan"], *(a.get("prompt", "") for a in PROJECT["actions"])] if t.startswith("/")}
    if known:
        any_ = "|".join(map(re.escape, sorted(known, key=len, reverse=True)))
        text = re.sub(rf"(?m)^[ \t]*(?:{any_})(?![\w/-])[ \t]*", "", text)
        text = re.sub(rf"(?<![\w/])/(?=(?:{'|'.join(re.escape(k[1:]) for k in known)})(?![\w/-]))", "", text)
    return text


def one(m):
    r = m["result"]
    text = r.get("deliver") or ("Fix this bug: " if r["result"] == "small_bug" else "") + f"{r['title']}\n{r['line']}\n{r.get('detail', '')}".strip()
    who = f"{m['from']['name']}'s" if m["from"] else "My"
    text += "".join(f"\n{'Note' if m['from'] else 'My note'}: {o['said']}" for o in m["owner"])
    return plain(text) + f"\n{who} clip, pictures and {'full words (words.txt)' if r['result'] == 'idea' else 'words'}: {MOMENTS / m['id']}"


def numbered(ms):
    return "\n\n".join(f"{i}. {RESULTS[m['result']['result']][0]}: {m['result']['title']}\n{one(m)}" for i, m in enumerate(ms, 1))


def prompt(ms):
    """What the owner pastes into a new session: one item, or several as one piece of work."""
    def start(command, plain):
        return PROJECT[command] + " " if PROJECT[command] else plain + "\n\n"

    ideas = [m["result"]["result"] == "idea" for m in ms]
    if any(ideas) and not all(ideas):
        raise Refused("ideas go into a prompt of their own: they are planned, not built")
    end = "\n\nThe clip folders are evidence from the spoken bug report. Copy nothing from them into the repository."
    if all(ideas):
        go = start("plan", "Help me think this through. Look into the code as far as needed, then tell me in plain words where things stand, what you would do and in which steps. Change nothing yet.")
        if len(ms) == 1:
            return go + one(ms[0]) + end
        return (go + f"These {len(ms)} ideas come from my spoken brain dumps. Think them through together, in one plan.\n\n"
                + "\n\n".join(f"{i}. {m['result']['title']}\n{one(m)}" for i, m in enumerate(ms, 1)) + end)
    go = start("build", "Please work on this. First tell me what you found and what you would change, and wait for my yes.")
    if len(ms) == 1:
        return go + one(ms[0]) + end
    return (go + f"These {len(ms)} items come from my spoken bug report. Handle them together, as one piece of work.\n\n" + numbered(ms) + end)


def copy(ids):
    ms = [m for m in all_moments() if m["id"] in ids]
    if not ms or len(ms) != len(set(ids)) or not all(map(copyable, ms)):
        raise Refused("only studied bugs, requests and ideas under New or Unresolved can be copied")
    text = prompt(ms)
    for m in ms:
        put(MOMENTS / m["id"], "unresolved", "", copied=time.time())
    return text


def own_actions(m):
    """The project's own buttons that fit this item."""
    return [a for a in PROJECT["actions"] if m["result"] and m["result"]["result"] in a["for"] and not m["result"].get("listed") and m["place"]["place"] in ("new", "unresolved")]


def run(action, ids):
    """Presses one of them, for one item or, when it copies a prompt, for several. Returns {"say": what happened} and, for a prompt, "copy": the text."""
    ms = [m for m in all_moments() if m["id"] in ids]
    a = next((a for a in PROJECT["actions"] if a["id"] == action), None)
    if not a or not ms or len(ms) != len(set(ids)) or not all(a in own_actions(m) for m in ms):
        raise Refused("this button does not fit " + ("this item" if len(ids) == 1 else "all of these items"))
    m, mid = ms[0], ms[0]["id"]
    if "prompt" in a:
        what = one(m) if len(ms) == 1 else f"These {len(ms)} items come from my spoken bug report.\n\n{numbered(ms)}"
        out = {"copy": a["prompt"].replace("{item}", what), "say": ("Copied" if len(ms) == 1 else f"{len(ms)} items as one prompt copied") + ". Paste into a new Claude session"}
    elif len(ms) > 1:
        raise Refused("this button works on one item at a time")
    else:
        code = Path(os.environ.get("SBC_NIGHT") or Path.home() / "pineapple-bug-capture-work" / ("projects/" + PROJECT["id"] if PROJECT["id"] else "")) / "night"
        give = {"id": mid, **{k: m["result"].get(k, "") for k in ("title", "line", "detail", "tested", "deliver", "question", "result")}, "group": RESULTS[m["result"]["result"]][0], "notes": [o["said"] for o in m["owner"]],
                "words": (MOMENTS / mid / "words.txt").read_text() if (MOMENTS / mid / "words.txt").is_file() else "", "folder": str(MOMENTS / mid), "code": str(code) if code.is_dir() else "", "source": PROJECT.get("source", "")}
        own = HERE / "path.txt"
        env = {**os.environ, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:" + (own.read_text().strip() if own.is_file() else os.environ.get("PATH", ""))}
        try:
            r = subprocess.run(["/usr/bin/python3" if a["script"].endswith(".py") else "/bin/bash", str(HOME / "actions" / a["script"])], input=json.dumps(give, ensure_ascii=False), cwd=HOME, env=env, capture_output=True, text=True, timeout=120)
        except subprocess.TimeoutExpired:
            raise Refused(f"“{a['label']}” took longer than two minutes and was stopped")
        said = ([x.strip() for x in r.stdout.splitlines() if x.strip()] or [""])[-1][:200]
        if r.returncode:
            raise Refused(f"“{a['label']}” did not work: " + (([x.strip() for x in r.stderr.splitlines() if x.strip()] or [said])[-1][:200] or "it gave no reason"))
        out = {"say": said or "Done"}
    then = a.get("then", "stay")
    for m in ms:
        if then == "archive" or then == "unresolved" and m["place"]["place"] == "new":
            put(MOMENTS / m["id"], then, a["label"] if then == "archive" else "")
    return out


# ---- to and from a colleague --------------------------------------------------------------------

CARRY = re.compile(r"clip\.json|words\.(txt|json)|notes(-back)?\.jsonl|result\.json|owner\.json|part-\d{1,3}\.mov|pictures/(before|after)-\d{1,6}\.\d\.jpg")
IDS = re.compile(r"\d{4}-\d\d-\d\d_\d{6}_(note|bug|request|idea)(-\d+)?")
MOST_BYTES, MOST_FILES = 4 * 10**9, 5000


def exportable(m):
    return m["place"]["place"] in ("new", "unresolved") and (m["result"] or not m["owner"])   # not while it is being reviewed


def person():
    return " ".join(subprocess.run(["/usr/bin/id", "-F"], capture_output=True, text=True).stdout.split())[:60] or "A colleague"


def export(out, ids):
    ms = [m for m in all_moments() if m["id"] in ids]
    if not ms or len(ms) != len(set(ids)) or not all(map(exportable, ms)):
        raise Refused("only items under New or Unresolved that are not under review can be exported")
    out = Path(out)
    t = out.with_name(f".{out.name}.{os.getpid()}.new")
    try:
        with zipfile.ZipFile(t, "w", zipfile.ZIP_DEFLATED) as z:
            z.writestr("manifest.json", json.dumps({"format": 1, "project": PROJECT["id"], "addresses": PROJECT["addresses"], "from": person(), "at": time.time(), "items": [{"id": m["id"], "from": m["from"]} for m in ms]}))
            for m in ms:
                for f in sorted((MOMENTS / m["id"]).rglob("*")):
                    name = f.relative_to(MOMENTS / m["id"]).as_posix()
                    if f.is_file() and CARRY.fullmatch(name):
                        z.write(f, f"{m['id']}/{name}", zipfile.ZIP_STORED if name.endswith((".mov", ".jpg")) else zipfile.ZIP_DEFLATED)
        os.chmod(t, 0o600)
        os.replace(t, out)
    finally:
        t.unlink(missing_ok=True)
    for m in ms:
        put(MOMENTS / m["id"], "archive", "exported")
    return f"{len(ms)} item{'' if len(ms) == 1 else 's'} exported to {out.name}"


def one_line(v, most):
    return " ".join(str(v).split())[:most]


def came_in(z, mid, sender, at):
    """One item into a folder of its own. The file comes from another Mac, so only known names are taken and everything is checked."""
    files = {n[len(mid) + 1:]: n for n in z.namelist() if n.startswith(mid + "/") and CARRY.fullmatch(n[len(mid) + 1:])}
    try:
        c = json.loads(z.read(files["clip.json"]))
        m = c["moment"]
        clip = {"moment": {"kind": mid[18:].split("-")[0], **{k: float(m[k]) for k in ("start", "markedAt", "end")}, "how": one_line(m["how"], 20)}, "app": one_line(c.get("app", ""), 20),
                "parts": [{"file": p["file"], "start": float(p["start"]), "end": float(p["end"]), "picture": p["picture"] is True} for p in c["parts"] if p["file"] in files and p["file"].endswith(".mov")]}
    except (KeyError, TypeError, ValueError):
        raise Refused("the file is damaged or was not made by this tool")
    for x in all_moments():
        if (x["from"] or x)["id"] == mid and abs((read(MOMENTS / x["id"] / "clip.json")["moment"].get("markedAt") or 0) - clip["moment"]["markedAt"]) < 0.01:
            return None
    base = re.sub(r"-\d+$", "", mid)
    name, n = base, 2
    while (MOMENTS / name).exists():
        name, n = f"{base}-{n}", n + 1
    d = MOMENTS / f".import-{name}"
    shutil.rmtree(d, ignore_errors=True)
    (d / "pictures").mkdir(parents=True)
    for short, full in files.items():
        if short not in ("clip.json", "result.json", "owner.json"):
            with z.open(full) as a, open(d / short, "wb") as b:
                shutil.copyfileobj(a, b)
    write(d / "clip.json", clip)
    write(d / "from.json", {"name": sender, "id": mid, "at": at})
    os.replace(d, MOMENTS / name)

    def more(f):
        try:
            return json.loads(z.read(files[f]))
        except (KeyError, ValueError):
            return None
    return name, more("result.json"), more("owner.json")


def take_in(file):
    try:
        z = zipfile.ZipFile(file)
        about = json.loads(z.read("manifest.json"))
        items = about["items"]
        ids = [i["id"] for i in items]
        if about["format"] != 1 or not ids or not all(isinstance(i, str) and IDS.fullmatch(i) for i in ids) or len(set(ids)) != len(ids):
            raise ValueError
        sender = one_line(about["from"], 60) or "A colleague"
    except (OSError, ValueError, KeyError, TypeError, zipfile.BadZipFile):
        raise Refused("this is not a file made with Export")
    theirs, mine = set(about["addresses"]) if isinstance(about.get("addresses"), list) else set(), set(PROJECT["addresses"])
    if not (theirs & mine if theirs and mine else about.get("project", "") == PROJECT["id"]):   # the same app may have another id on another Mac
        raise Refused("this file belongs to another project: import it in that project's report")
    if sum(i.file_size for i in z.infolist()) > MOST_BYTES or len(z.infolist()) > MOST_FILES:
        raise Refused("the file is too big")
    if shutil.disk_usage(MOMENTS).free < sum(i.file_size for i in z.infolist()) + 2 * 10**9:
        raise Refused("there is not enough free disk space")
    new, there = {}, 0
    for i in items:
        first = i.get("from") if isinstance(i.get("from"), dict) else {}   # passed on by somebody else
        got = came_in(z, i["id"], one_line(first.get("name", ""), 60) or sender, time.time())
        if got:
            new[i["id"]] = got
        else:
            there += 1
    # A result is taken only if it passes the same check as one made here. Otherwise the item is studied here.
    for again in (False, True):   # a bug that points at another item comes after that item
        for name, r, owner in new.values():
            if not isinstance(r, dict) or isinstance(r.get("known"), str) and not again or (MOMENTS / name / "result.json").exists():
                continue
            r = dict(r)
            if r.get("known") in new:
                r["known"] = new[r["known"]][0]
            try:
                store(name, {k: v for k, v in r.items() if k in FIELDS})
            except Refused:
                continue
            said = [{"said": str(o["said"])[:2000], "at": o["at"]} for o in owner if isinstance(o, dict) and o.get("said") and isinstance(o.get("at"), (int, float))] if isinstance(owner, list) else []
            if said:
                write(MOMENTS / name / "owner.json", said)
    n = len(new)
    return f"{n} item{'' if n == 1 else 's'} from {sender}" + (f", {there} already here" if there else "")


def tidy():
    """Items that need nothing go to the archive a week after the owner saw them. Old clips and removed items are deleted."""
    seen = read(RUN / "seen.json", {})
    for m in all_moments():
        d, r, p = MOMENTS / m["id"], m["result"], m["place"]
        if p["place"] == "new" and r and not waits(r) and m["id"] in seen and time.time() - max(seen[m["id"]], r["at"]) > KEEP_DAYS * 86400:
            put(d, "archive", "by itself")
        elif p["place"] in ("archive", "removed") and time.time() - p["at"] > MEDIA_DAYS * 86400:
            if p["place"] == "removed":
                shutil.rmtree(d)
                continue
            for f in d.iterdir():
                if f.name not in ("clip.json", "result.json", "place.json", "owner.json", "from.json"):
                    shutil.rmtree(f) if f.is_dir() else f.unlink()


def waits(r):
    return RESULTS[r["result"]][1] or (to_do(r) and not r.get("withdrawn"))


def seen():
    old = read(RUN / "seen.json", {})
    ms = [m for m in all_moments() if m["result"]]
    write(RUN / "seen.json", {m["id"]: old[m["id"]] if old.get(m["id"], 0) >= m["result"]["at"] else time.time() for m in ms})


def counts():
    ms = all_moments()
    new = [m for m in ms if m["place"]["place"] == "new"]
    s = read(RUN / "seen.json", {})
    return {"study": len([m for m in new if not m["result"]]), "waiting": len([m for m in new if m["result"]]), "unresolved": len([m for m in ms if m["place"]["place"] == "unresolved"]),
            "new": len([m for m in new if m["result"] and m["result"]["at"] > s.get(m["id"], 0)])}


# ---- the page -----------------------------------------------------------------------------------

CSS = """
:root{--bg:#f6f6f5;--card:#fff;--ink:#1c1c1b;--soft:#6b6a67;--line:#e2e1de;--act:#1f5c99;--on:#fff}
@media(prefers-color-scheme:dark){:root{--bg:#1c1c1c;--card:#272727;--ink:#ececea;--soft:#a3a29e;--line:#3a3a39;--act:#6aa9e6;--on:#10202f}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:15px/1.5 -apple-system,system-ui,sans-serif}
main{max-width:920px;margin:0 auto;padding:28px 24px 100px}h1{font-size:24px;margin:0 0 4px}h2{font-size:17px;margin:34px 0 12px}h3{font-size:16px;margin:0 0 4px;line-height:1.35}
p{margin:0 0 8px}.soft{color:var(--soft);font-size:13px}.item{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:16px;margin:0 0 12px;display:grid;grid-template-columns:260px 1fr;gap:18px}
.item.bare{grid-template-columns:1fr}.item img{width:100%;border-radius:6px;border:1px solid var(--line);cursor:zoom-in;display:block}
.q{font-weight:600}.row{display:flex;flex-wrap:wrap;gap:8px;margin-top:12px}button{font:inherit;font-size:14px;padding:5px 13px;border-radius:7px;border:1px solid var(--line);background:transparent;color:var(--ink);cursor:pointer}
button.main{background:var(--act);border-color:var(--act);color:var(--on)}button:disabled{opacity:.45;cursor:default}button:focus-visible,summary:focus-visible,textarea:focus-visible,select:focus-visible{outline:2px solid var(--act);outline-offset:2px}
select{font:inherit;font-size:14px;padding:5px 8px;border-radius:7px;border:1px solid var(--line);background:var(--card);color:var(--ink)}details{margin:6px 0}summary{cursor:pointer;color:var(--soft);font-size:13px}pre{white-space:pre-wrap;font:13px/1.45 ui-monospace,monospace;margin:6px 0}textarea{width:100%;font:inherit;min-height:60px;margin-top:10px;padding:8px;border-radius:7px;border:1px solid var(--line);background:var(--bg);color:var(--ink)}
header{display:flex;justify-content:space-between;align-items:flex-start;gap:16px}nav{display:flex;gap:4px;margin:20px 0 22px;border-bottom:1px solid var(--line)}nav button{border:0;border-bottom:2px solid transparent;border-radius:0;padding:8px 14px;color:var(--soft)}nav button[aria-selected=true]{color:var(--ink);border-color:var(--act);font-weight:600}
.note{border-left:3px solid var(--act);padding:2px 0 2px 12px;margin:10px 0}.pick{display:inline-flex;align-items:center;gap:7px;font-size:14px;cursor:pointer;margin-right:4px}.pick input{width:16px;height:16px;accent-color:var(--act)}
#bar,#say{position:fixed;left:50%;transform:translateX(-50%);bottom:22px;background:var(--card);border:1px solid var(--line);border-radius:12px;padding:10px 16px;box-shadow:0 6px 24px rgba(0,0,0,.22);display:flex;gap:12px;align-items:center;white-space:nowrap}
[hidden]{display:none!important}#big{position:fixed;inset:0;background:rgba(0,0,0,.85);display:flex;align-items:center;justify-content:center;cursor:zoom-out}#big img{max-width:97vw;max-height:97vh}
@media(max-width:680px){.item{grid-template-columns:1fr}}
"""
JS = """
const app=window.webkit?.messageHandlers?.report,$=s=>[...document.querySelectorAll(s)],by=i=>document.getElementById(i);
if(!app){$('.row,.pick,header button').forEach(r=>r.hidden=true);by('where').hidden=false}
let tab='new',said='';const big=by('big');
const picked=()=>$('.pick input:checked').map(x=>x.closest('.item').dataset.id);
function show(t){tab=t;$('nav button').forEach(b=>b.setAttribute('aria-selected',b.dataset.tab===t));$('section').forEach(s=>s.hidden=s.id!==t);bar()}
function bar(){const p=$('.pick input:checked').map(x=>x.closest('.item').dataset.copy),n=p.length,mixed=p.includes('plan')&&p.includes('deliver'),c=by('one');
 by('bar').hidden=!n;by('n').textContent=n+' selected';c.disabled=mixed||p.includes('');
 by('why').textContent=mixed?'Ideas need a prompt of their own':p.includes('')?'Not all of these can be copied':'';by('why').hidden=!by('why').textContent;
 const fits=$('.pick input:checked').map(x=>x.closest('.item').dataset.fits.split(' '));$('[data-act=ownall]').forEach(b=>b.hidden=!fits.every(f=>f.includes(b.dataset.own)))}
function toast(t){if(!t)return;by('say').textContent=t;by('say').hidden=false;setTimeout(()=>by('say').hidden=true,5000)}
// The app reloads the page after each change and gives this back to restore().
function state(){const d={};$('textarea').forEach(t=>{if(t.value)d[t.closest('.item').dataset.id]=t.value});const s=said;said='';return JSON.stringify({tab,y:scrollY,ids:picked(),drafts:d,said:s})}
function restore(s){show(s.tab);$('.item').forEach(i=>{const id=i.dataset.id,c=i.querySelector('.pick input'),t=i.querySelector('textarea');if(c&&s.ids.includes(id))c.checked=true;if(t&&s.drafts[id]){t.value=s.drafts[id];i.querySelector('.more').hidden=false}});bar();scrollTo(0,s.y);toast(s.said)}
function send(act,ids,text,say,at){said=say||'';ids.forEach(id=>{const i=at||$('.item').find(x=>x.dataset.id===id);if(act!=='group')i.querySelectorAll('textarea').forEach(t=>t.value='');i.querySelectorAll('.pick input').forEach(c=>c.checked=false)});app.postMessage({act,ids,text:text||''})}
const SAY={ok:'Moved to Archive',later:'Moved to Unresolved',resolve:'Moved to Archive',change:'Now a request, under Unresolved',withdraw:'Moved to Archive as not a bug',remove:'Moved to Removed',restore:'Back under New',again:'Sent to Claude'};
document.addEventListener('change',e=>{const t=e.target;if(t.matches('.pick input'))bar();else if(t.matches('select')&&t.value&&app){const i=t.closest('.item');send('group',[i.dataset.id],t.value,'Now under '+t.selectedOptions[0].textContent.toLowerCase()+'s',i)}});
document.addEventListener('click',e=>{const t=e.target;
 if(t.matches('.item img')){big.firstElementChild.src=t.src;big.hidden=false;return}
 if(t.closest('#big')){big.hidden=true;return}
 const b=t.closest('button');if(!b)return;if(b.dataset.tab){show(b.dataset.tab);scrollTo(0,0);return}if(!app)return;const act=b.dataset.act;
 if(act==='clear'){$('.pick input').forEach(c=>c.checked=false);bar();return}
 if(act==='copyall'){const ids=picked();send('copy',ids,'',ids.length+(ids.length===1?' item':' items as one prompt')+' copied. Paste into a new Claude session');return}
 if(act==='every'){$('.pick input').forEach(c=>{const i=c.closest('.item');c.checked=i.dataset.fits.split(' ').includes(b.dataset.own)&&i.closest('section').id===tab});bar();return}
 if(act==='ownall'){send('own',picked(),b.dataset.own);return}
 if(act==='project'||act==='import'){app.postMessage({act,ids:[],text:''});return}
 if(act==='export'){app.postMessage({act,ids:picked(),text:''});return}
 const item=b.closest('.item'),id=item.dataset.id;
 if(act==='more'){const f=item.querySelector('.more');f.hidden=!f.hidden;if(!f.hidden)f.querySelector('textarea').focus();return}
 if(act==='copy'){send(act,[id],'','Copied. Paste into a new Claude session',item);return}
 if(act==='own'){b.disabled=true;app.postMessage({act,ids:[id],text:b.dataset.own});return}
 if(act==='play'||act==='review'){app.postMessage({act,ids:[id],text:''});return}
 const text=act==='again'?item.querySelector('textarea').value.trim():'';if(act==='again'&&!text)return;
 send(act,[id],text,SAY[act],item)});
document.addEventListener('keydown',e=>{if(e.key==='Escape')big.hidden=true});
"""


def when(mid):
    t = dt.datetime.strptime(mid[:17], "%Y-%m-%d_%H%M%S")
    return f"{t.day} {t:%b}, {t:%H:%M}"


def stamp(t):
    t = dt.datetime.fromtimestamp(t)
    return f"{t.day} {t:%b}, {t:%H:%M}"


def studies():
    """Without the night's script this Mac only collects, as a colleague's does."""
    return (HERE / "night.py").is_file()


def running():
    n = read(RUN / "night.json", {})
    try:
        os.kill(n["pid"], 0)
        return n if n["state"] == "running" else None
    except (KeyError, OSError):
        return None


def item(m, night):
    e, mid, r, place = html.escape, m["id"], m["result"], m["place"]
    d, p = MOMENTS / mid, place["place"]
    said = " ".join((d / "words.txt").read_text().split()) if (d / "words.txt").is_file() else ""
    b = lambda act, label, main=False: f'<button data-act="{act}"{" class=main" if main else ""}>{label}</button>'
    play = b("play", "Play the clip") if (d / "part-1.mov").is_file() else ""
    notes = "".join(f'<div class=note><p class=soft>{"Note" if m["from"] and not o.get("then") else "Your note"}{", " + stamp(o["at"]) if o.get("at") else ""}</p><p>{e(o["said"])}</p></div>' for o in m["owner"])
    pic, form = "", ""
    pick = '<label class=pick><input type=checkbox>Select</label>' if exportable(m) else ""
    who = f"From {m['from']['name']} · " if m["from"] else ""
    if not r:
        then = (m["owner"][-1].get("then") or {}) if m["owner"] else {}
        if then:
            now = "Claude is reviewing this now." if night and night.get("moment") == mid else "Under review: waiting its turn." if night else "Sent to Claude." if time.time() - m["owner"][-1].get("at", 0) < 60 else "Under review: not running now. The next night takes it."
            body = f'<p class=q>{now}</p><h3>{e(then["title"])}</h3><p class=soft>Claude said before: {RESULTS[then["result"]][0].lower()}. {e(then["line"])}</p>{notes}'
        else:
            now = "Claude is studying this now." if night and night.get("moment") == mid else ""
            body = f'<p class=q>{now}</p><h3>{mid[18:].split("-")[0].capitalize()}, {when(mid)}</h3><p class=soft>{e(who.rstrip(" ·"))}</p><p class=soft>{e(said[-160:])}</p>'
        body += f'<p class=soft>{e(m["tries"][-1])}</p>' if m["tries"] else ""
        buttons = (b("review", "Review now", True) if then and not night else "") + play + (b("remove", "Remove") if not now else "")
    else:
        k = r["result"]
        extra = ""
        if k == "small_bug":
            extra = "You said it is not a bug." if r.get("withdrawn") else "The same bug as another item here." if r.get("known") else f"Already on the project's list: {e(r['listed'])}." if r.get("listed") else ""
        if m["part"][1] > 1:
            extra = f"Item {m['part'][0]} of {m['part'][1]} from one note. {extra}".strip()
        if place.get("copied"):
            extra = f"{extra} Copied for Claude {stamp(place['copied'])}.".strip()
        head = f"{e(who)}{RESULTS[k][0]} · {when(mid)}" + (" · reviewed again" if m["owner"] else "") + (f' · {e(place["how"])}' if place.get("how") else "")
        body = f'<p class=soft>{head}</p><h3>{e(r["title"])}</h3><p>{e(r["line"])}</p>'
        body += f"<p class=soft>{e(extra)}</p>" if extra else ""
        body += f'<p class=q>{e(r["question"])}</p>' if r.get("question") and p == "new" else ""
        body += notes
        body += f'<details><summary>Details</summary><p>{e(r.get("detail", ""))}</p><p class=soft>Checked: {e(r.get("tested", ""))}</p><p class=soft>{"Said" if m["from"] else "You said"}: {e(said)}</p></details>'
        if copyable(m):
            body += f'<details><summary>Text for Claude</summary><pre class=deliver>{e(prompt([m]))}</pre></details>'
        if (d / "pictures" / r.get("picture", "-")).is_file():
            pic = f'<img src="{e(mid)}/pictures/{e(r["picture"])}" alt="{e(r["title"])}">'
        if p in ("archive", "removed"):
            buttons = b("restore", "Bring back") + play
        else:
            if p == "unresolved":
                buttons = b("copy", "Copy for Claude", True) + b("resolve", "Resolved")
            else:
                buttons = {"your_call": b("ok", "Keep", True) + b("change", "Change"), "serious_bug": b("copy", "Copy for Claude", True) + b("later", "Do later"),
                           **{t: b("copy", "Copy for Claude", True) + b("later", "Do later") for t in ("request", "idea")}, "small_bug": (b("copy", "Copy for Claude", True) + b("later", "Do later") if to_do(r) else b("ok", "OK", True) + b("copy", "Copy for Claude")) + b("withdraw", "Not a bug")}.get(k, b("ok", "OK", True))
            other = "".join(f"<option value={g}>{g.capitalize()}</option>" for g, x in GROUPS.items() if x != k)
            buttons += "".join(f'<button data-act=own data-own="{e(a["id"])}">{e(a["label"])}</button>' for a in own_actions(m))
            buttons += b("more", "Send back with a note") + play + f'<select aria-label="Move to another group"><option value="">Move to…</option>{other}</select>' + b("remove", "Remove")
            form = f'<div class=more hidden><textarea aria-label="What did Claude get wrong, or what should it know?" placeholder="What did Claude get wrong, or what should it know?"></textarea><div class=row>{b("again", "Send to Claude", True)}</div></div>'
    if not r and p != "new":
        buttons = b("restore", "Bring back") + play
    return f'<div class="item{"" if pic else " bare"}" data-id="{e(mid)}" data-copy="{("plan" if r["result"] == "idea" else "deliver") if copyable(m) else ""}" data-fits="{e(" ".join(a["id"] for a in own_actions(m) if "prompt" in a))}">{f"<div>{pic}</div>" if pic else ""}<div>{body}<div class=row>{pick}{buttons}</div>{form}</div></div>'


def page():
    ms, night = all_moments(), running()
    same = {}
    for m in ms:   # items that came from one moment know their number
        same.setdefault((m["id"][:17], read(MOMENTS / m["id"] / "clip.json")["moment"]["markedAt"]), []).append(m)
    for g in same.values():
        g.sort(key=lambda m: int((re.search(r"-(\d+)$", m["id"][18:]) or [0, 1])[1]))
        for i, m in enumerate(g, 1):
            m["part"] = (i, len(g))
    order = list(RESULTS)
    at = lambda place: [m for m in ms if m["place"]["place"] == place]
    ranked = lambda x: sorted(x, key=lambda m: (order.index(m["result"]["result"]) if m["result"] else 9, m["id"]))
    latest = lambda x: sorted(x, key=lambda m: -m["place"]["at"])
    new = at("new")
    unstudied = "Not studied yet" if studies() else "Marked moments"
    done = ranked([m for m in new if m["result"]])
    groups = {
        "new": [("Under review", [m for m in new if not m["result"] and m["owner"]]), ("Waiting for you", [m for m in done if waits(m["result"])]),
                ("For your information", [m for m in done if not waits(m["result"])]), (unstudied, [m for m in new if not m["result"] and not m["owner"]])],
        "unresolved": [("", ranked(at("unresolved")))], "archive": [("", latest(at("archive")))], "removed": [("", latest(at("removed")))]}
    empty = {"new": "Nothing new. Marked moments appear here" + (" after the night that studies them." if studies() else "."), "unresolved": "Nothing open. Serious bugs, requests and ideas stay here from the moment you copy them or choose Do later, until you mark them Resolved.",
             "archive": "Nothing here yet. Items you answered with OK or Resolved come here.", "removed": "Nothing here. Tests and false alarms come here."}
    foot = {"new": f'Items under "For your information" go to the archive by themselves {KEEP_DAYS} days after you saw them.', "unresolved": "", "archive": f"Clips and pictures are deleted after {MEDIA_DAYS} days here. The text stays.", "removed": f"Items here are deleted for good after {MEDIA_DAYS} days."}
    tabs = "".join(f'<button role=tab data-tab={t} aria-selected={"true" if t == "new" else "false"}>{name}{f" ({len(at(t))})" if at(t) else ""}</button>' for t, name in TABS.items())
    prompts, body = [a for a in PROJECT["actions"] if "prompt" in a], ""
    e = html.escape
    for t in TABS:
        fit = [(a, len([m for m in at(t) if a in own_actions(m)])) for a in prompts]
        every = "".join(f'<button data-act=every data-own="{e(a["id"])}">Select all {n} for “{e(a["label"])}”</button>' for a, n in fit if n)
        every = every and '<div class=row style="margin:0 0 18px">' + every + "</div>"
        inner = "".join((f"<h2>{h}</h2>" if h else "") + "".join(item(m, night) for m in g) for h, g in groups[t] if g) or f"<p>{empty[t]}</p>"
        body += f'<section id={t}{"" if t == "new" else " hidden"}>{every}{inner}<p class=soft style="margin-top:26px">{foot[t]}</p></section>'
    say = html.escape(read(RUN / "night.json", {}).get("sentence", "")) or ("No night has run yet." if studies() else "This Mac collects moments and does not study them. Select them and press Export to send them to a colleague.")
    title = f"{html.escape(PROJECT['name'])}: spoken bugs"
    write(MOMENTS / "report.html", f"""<!doctype html><html lang=en><meta charset=utf-8><meta name=viewport content="width=device-width">
<meta http-equiv=Content-Security-Policy content="default-src 'none';img-src file: 'self';style-src 'unsafe-inline';script-src 'unsafe-inline'"><title>{title}</title><style>{CSS}</style>
<main><header><h1>{title}</h1><div class=row style="margin:0"><button data-act=project>How this project works</button><button data-act=import>Import…</button></div></header><p class=soft>{say}</p><p class=soft id=where hidden>To answer, open this report from the recorder's menu.</p><nav role=tablist>{tabs}</nav>{body}</main>
<div id=bar hidden><span id=n></span><span id=why class=soft hidden></span><button class=main id=one data-act=copyall>Copy one prompt for Claude</button>{"".join(f'<button data-act=ownall data-own="{e(a["id"])}" hidden>{e(a["label"])}</button>' for a in prompts)}<button data-act=export>Export…</button><button data-act=clear>Clear</button></div><div id=say role=status hidden></div>
<div id=big hidden><img alt=""></div><script>{JS}</script></html>""")


def main(a):
    MOMENTS.mkdir(parents=True, exist_ok=True, mode=0o700)
    RUN.mkdir(exist_ok=True)
    cmd = a[0] if a else ""
    if cmd == "list":
        print(json.dumps([{"id": m["id"], **({k: m["result"][k] for k in ("result", "title", "line", "known", "listed") if k in m["result"]} if m["result"] else {"result": None}), "tab": m["place"]["place"]} for m in all_moments()], indent=1, ensure_ascii=False))
    elif cmd == "show":
        d = folder(a[1])
        c = read(d / "clip.json")["moment"]
        notes = [json.loads(x) for x in (d / "notes.jsonl").read_text().splitlines() if x.strip()] if (d / "notes.jsonl").is_file() else []
        for x in notes:   # where something was drawn is enough; the pictures show it
            if x.get("kind") == "draw" and x.get("points"):
                xs, ys = zip(*x.pop("points"))
                x["from_left_percent"], x["from_top_percent"] = [round(min(xs) * 100), round(max(xs) * 100)], [round(min(ys) * 100), round(max(ys) * 100)]
        lines, last = [], None
        for x in notes:   # the same note repeated by a page that polls is one line with a count
            t = round(x.pop("t", 0) - c["markedAt"], 1)
            x.pop("tab", None)
            if last and last["note"] == x:
                last["times"] = last.get("times", 1) + 1
            else:
                last = {"second": t, "note": x}
                lines.append(last)
        at = dt.datetime.fromtimestamp(c["markedAt"]).isoformat(timespec="seconds")
        print(json.dumps({"id": a[1], "marked_at": at, "kind": c["kind"], "from_colleague": (read(d / "from.json") or {}).get("name"), "how": c["how"], "words": (d / "words.txt").read_text() if (d / "words.txt").is_file() else "",
                          "pictures": sorted(str(p) for p in (d / "pictures").glob("*.jpg")), "notes": lines, "owner_added": read(d / "owner.json", []),
                          "other_items_from_this_moment": [{"id": m["id"], **({k: m["result"][k] for k in ("result", "title")} if m["result"] else {})} for m in siblings(a[1])]}, indent=1, ensure_ascii=False))
    elif cmd == "result":
        r = read(a[2])
        if r is None:
            raise Refused(f"{a[2]} is not readable JSON")
        store(a[1], r)
        page()
        print("stored")
    elif cmd == "act":
        act(a[1], a[2], " ".join(a[3:]))
        page()
    elif cmd == "export":
        print(export(a[1], a[2:]), end="")
        page()
    elif cmd == "import":
        try:
            print(take_in(a[1]), end="")
        finally:
            page()
    elif cmd == "copy":
        print(copy(a[1:]), end="")
        page()
    elif cmd == "run":
        print(json.dumps(run(a[1], a[2:]), ensure_ascii=False))
        page()
    elif cmd == "page":
        tidy()
        page()
    elif cmd == "seen":
        seen()
    elif cmd == "counts":
        print(json.dumps(counts()))
    else:
        print(__doc__)
        return 2
    return 0


if __name__ == "__main__":
    os.umask(0o077)
    try:
        sys.exit(main(sys.argv[1:]))
    except Refused as x:
        print(f"Refused: {x}", file=sys.stderr)
        sys.exit(1)
    except IndexError:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
