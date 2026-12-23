#!/usr/bin/python3
"""Setting up a project in a conversation between the person and Claude.

  setup.py new <request.json>   {"name", "address", "source" (code folder, may be empty), "about", "hints": [...]}; prints the id
  setup.py edit <id>            open an existing project for changes
  setup.py say <id>             the person's message comes on stdin; returns when Claude has answered
  setup.py look <id>            the conversation and where the draft stands (JSON)
  setup.py use <id>             check the draft and make it the project's set-up; prints whether it should be tried out
  setup.py trial <id>           try the set-up out
  setup.py stop <id> | undo <id> (forget changes not in use) | drop <id> (give up a new project)

Claude works on a draft folder. It can read the code folder and nothing else on the Mac, write only the draft, and has no
command line. Nothing takes effect before the person presses "Use this set-up".
"""
import filecmp
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
import uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import projects as P  # noqa: E402

HERE = Path(__file__).resolve().parent
LONGEST = float(os.environ.get("SBC_LONGEST", 15 * 60))


def room(pid):
    P.home(pid)
    return P.ROOT / "setup" / (pid or P.FIRST)


def chat(pid, who=None, text=None):
    f = room(pid) / "chat.json"
    c = P.read(f, [])
    if who:
        c.append({"who": who, "text": text.strip(), "at": time.time()})
        P.write(f, c)
    return c


def busy(pid):
    b = P.read(room(pid) / "busy.json")
    try:
        os.kill(b["pid"], 0)
        return b["what"]
    except (TypeError, KeyError, OSError):
        return ""


def environment():
    e = {k: v for k, v in os.environ.items() if not k.startswith(("CLAUDE", "ANTHROPIC"))}
    own = HERE / "path.txt"
    e["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:" + (own.read_text().strip() if own.is_file() else e.get("PATH", ""))
    return e


def git(source, *a):
    r = subprocess.run(["git", "-C", source, *a], capture_output=True, text=True, env=environment())
    return r.stdout.strip() if r.returncode == 0 else ""


def facts(source):
    """What Claude cannot find out without a command line."""
    if not source:
        return "There is no code folder: the study can only sort and tidy what was said."
    remote = re.sub(r"//[^/@]*@", "//", git(source, "remote", "get-url", "origin"))
    out = [f"Code folder (read only): {source}", f"Git server: {remote or 'none: the study gets no copy of the code'}"]
    if remote:
        out += ["Branches on the server: " + ", ".join(b[7:] for b in git(source, "for-each-ref", "--sort=-committerdate", "--count=12", "--format=%(refname:short)", "refs/remotes/origin").split() if b.startswith("origin/")),
                f"Main branch there: {git(source, 'symbolic-ref', '--short', 'refs/remotes/origin/HEAD') or 'unknown'}"]
    skills = sorted(p.parent.name for p in Path(source).glob(".claude/skills/*/SKILL.md"))
    out.append("Claude skills in the code: " + (", ".join("/" + s for s in skills) or "none"))
    return "\n".join(out)


def code_folder(pid, draft):
    """The app's own copy of the code when there is one: it is what the study sees, and the Mac asks nothing about it."""
    copy = Path(os.environ.get("SBC_NIGHT") or Path.home() / "pineapple-bug-capture-work" / ("" if pid == P.FIRST else "projects/" + pid)) / "night"
    source = draft.get("source", "")
    return str(copy) if (copy / ".git").is_dir() else source if source and Path(source).is_dir() else ""


def new(request):
    r = P.read(request) or {}
    name, address = " ".join(str(r.get("name", "")).split())[:40], str(r.get("address", "")).strip()
    address = re.sub(r"^(https?://[^/]+).*$", r"\1", address if "://" in address else "https://" + address)
    source = str(Path(r["source"]).expanduser()) if r.get("source") else ""
    if not name or not re.fullmatch(r"https?://[A-Za-z0-9.-]+(:\d+)?", address):
        raise P.Wrong("A project needs a name and a web address such as https://app.example.com.")
    if source and not Path(source).is_dir():
        raise P.Wrong("The code folder is not there.")
    there = Path(source or "/nowhere") / P.SHARED   # a set-up that came with the code
    old = P.read(there / "project.json")
    old = {k: v for k, v in old.items() if k in P.KEYS and isinstance(v, P.KEYS[k])} if isinstance(old, dict) and not there.is_symlink() and not (there / "project.json").is_symlink() else None
    base = (old or {}).get("id") if re.fullmatch(r"[a-z0-9-]{1,24}", (old or {}).get("id", "")) else re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")[:24] or "project"
    used = {P.FIRST} | {p["id"] for p in P.projects(removed=True)}
    pid, n = base, 2
    while pid in used or room(pid).exists():
        pid, n = f"{base}-{n}", n + 1
    d = room(pid) / "draft"
    d.mkdir(parents=True, mode=0o700)
    for n in P.PARTS[1:] if old else ():
        if (there / n).is_dir() and not (there / n).is_symlink():
            shutil.copytree(there / n, d / n, symlinks=True)   # a link stays one, and is refused by the check
        elif (there / n).is_file() and not (there / n).is_symlink():
            P.write(d / n, (there / n).read_text())
    P.write(d / "project.json", {**(old or {}), "id": pid, "name": name, "addresses": list(dict.fromkeys([address] + (old or {}).get("addresses", []))), "about": str(r.get("about", ""))[:4000] or (old or {}).get("about", ""), "source": source})
    hints = "\n".join("- " + str(h)[:200] for h in r.get("hints", []))
    P.write(room(pid) / "first.txt", f"This is a new project. Web address: {address}\n{facts(source)}\n\nHow I want to use the results, in my words:\n{r.get('about') or '(nothing written)'}\n" + (f"I also ticked:\n{hints}\n" if hints else "")
            + (f"\nThe code came with a set-up made earlier, in {P.SHARED}. It is in the draft already. Start from it: check that it still fits the code, change only what I ask for or what is wrong, and tell me what it does. Made-up data or settings that git does not carry may be missing from files/.\n" if old else ""))
    chat(pid, "you", (r.get("about") or "Please set this up.") + (f"\n\n{hints}" if hints else ""))
    return pid


def edit(pid):
    h, r = P.home(pid), room(pid)
    p = next((q for q in P.projects() if q["id"] == ("" if pid == P.FIRST else pid)), None)
    if not p:
        if (r / "draft/project.json").is_file():
            return   # a new one, not in use yet
        raise P.Wrong("there is no such project")
    if (r / "draft").is_dir() and changes(pid):
        return   # an unfinished change goes on
    shutil.rmtree(r / "draft", ignore_errors=True)
    (r / "draft").mkdir(parents=True, mode=0o700)
    for n in P.PARTS:
        for f in (h / n, HERE / {"project.md": "project.md", "README.md": "project-readme.md"}.get(n, "-") if h == P.ROOT else h / n):
            if f.is_dir():
                shutil.copytree(f, r / "draft" / n)
                break
            if f.is_file():
                P.write(r / "draft" / n, f.read_text())
                break
    P.write(r / "draft/project.json", {k: v for k, v in p.items() if k in P.KEYS})


def turn(pid, text):
    """One message to Claude and its answer."""
    r, d = room(pid), room(pid) / "draft"
    if busy(pid):
        raise P.Wrong("Claude is still working on the last message.")
    source = code_folder(pid, P.read(d / "project.json") or {})
    session, known = P.read(r / "session.json"), True
    if not session:
        session, known = str(uuid.uuid4()), False
        first = r / "first.txt"
        opening = first.read_text() if first.is_file() else f"This project is already in use and I want to change its set-up. Read the draft first.\n{facts(source)}\n"
        before = chat(pid)[1 if first.is_file() else 0:-1]
        if before:   # the earlier session is gone
            opening += "\nWhat we said before:\n" + "\n".join(f"{c['who']}: {c['text']}" for c in before[-12:]) + "\n"
        text = f"{opening}\nThe folder you write to: {d}\n" + ("" if first.is_file() and not before else f"\nWhat I want: {text}")
    at = "/" + str(d)   # a path from the root is written with two slashes in a rule
    cmd = [os.environ.get("SBC_CLAUDE", "claude"), "-p", text, "--resume" if known else "--session-id", session, "--model", P.settings().get("reportModel", "opus"), "--output-format", "json",
           "--append-system-prompt", (HERE / "SETUP.md").read_text(), "--setting-sources", "", "--strict-mcp-config", "--permission-mode", "default",
           "--tools", "Read,Glob,Grep,Write,Edit", "--allowedTools", f"Write({at}/**)", f"Edit({at}/**)",
           "--disallowedTools", *[f"Read(//**/{s})" for s in P.SECRET], *(["--add-dir", source] if source else [])]
    out = r / "session-out.json"
    try:
        with open(out, "w") as f:
            p = subprocess.Popen(cmd, cwd=d, env=environment(), stdin=subprocess.DEVNULL, stdout=f, stderr=subprocess.STDOUT, start_new_session=True)
    except FileNotFoundError:
        raise P.Wrong("Claude Code was not found on this Mac. Install it, sign in, and run install.sh again.")
    P.write(r / "busy.json", {"pid": p.pid, "what": "Claude is working on it."})
    try:
        p.wait(LONGEST)
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL)
        p.wait()
    (r / "busy.json").unlink(missing_ok=True)
    a = next((x for x in (loads(l) for l in reversed(out.read_text().splitlines())) if isinstance(x, dict)), {})
    if known and "No conversation found" in out.read_text():
        (r / "session.json").unlink()
        return turn(pid, text)
    if p.returncode or a.get("is_error") or not a.get("result"):
        if (r / "stopped").exists():
            (r / "stopped").unlink()
            chat(pid, "app", "Stopped.")
        else:
            said = str(a.get("result") or out.read_text()).strip()[-300:]
            chat(pid, "app", "Claude could not answer. " + (said or "It took too long.") + " Send your message again.")
        if a.get("session_id"):
            P.write(r / "session.json", session)
        return
    P.write(r / "session.json", session)
    chat(pid, "claude", a["result"])


def loads(s):
    try:
        return json.loads(s)
    except ValueError:
        return None


def say(pid, text):
    chat(pid, "you", text)
    turn(pid, text)


def tree(d):
    return {f.relative_to(d).as_posix(): f for n in P.PARTS for f in ([d / n] if (d / n).is_file() else (d / n).rglob("*")) if f.is_file()}


def changes(pid):
    """What the draft would change, as the person should see it."""
    h, d = P.home(pid), room(pid) / "draft"
    a, b, out = tree(h), tree(d), []
    if h == P.ROOT:
        for n, f in (("project.md", "project.md"), ("README.md", "project-readme.md")):
            if n not in a and (HERE / f).is_file():
                a[n] = HERE / f
    now = next((p for p in P.projects() if p["id"] == ("" if pid == P.FIRST else pid)), {})
    draft = P.read(d / "project.json") or {}
    clean = lambda p: {k: v for k, v in p.items() if k in P.KEYS and v not in ("", [], False, None)}
    names = {"name": "Name", "addresses": "Web address", "source": "Code folder", "repo": "Git server", "branches": "Branches", "build": "Prompt for bugs and requests starts with", "plan": "Prompt for ideas starts with",
             "prepare": "Runs on this Mac when the code has changed", "cleanup": "Runs on this Mac after each night of studying"}
    for k, label in names.items():
        if clean(now).get(k) != clean(draft).get(k):
            v = clean(draft).get(k, "nothing")
            out.append(f"{label}: {', '.join(v) if isinstance(v, list) else 'yes' if v is True else v}")
    if clean(now).get("actions") != clean(draft).get("actions"):
        out += [f"Button “{x.get('label')}”: " + (f"runs {x['script']} on this Mac" if "script" in x else "copies a prompt") for x in draft.get("actions", []) if isinstance(x, dict)] or ["No buttons of its own"]
    source = clean(draft).get("source")
    for n in sorted(set(a) | set(b) - {"project.json"}):
        if n == "project.json" or n in a and n in b and filecmp.cmp(a[n], b[n], shallow=False):
            continue
        what = {"project.md": "Rules for the study", "README.md": "This project's page"}.get(n, n)
        out.append(f"{what}: {'removed' if n not in b else 'new' if n not in a else 'changed'}")
    if out and source and Path(source).is_dir():
        out.append(f"Also saved in your code folder, in {P.SHARED}, not committed")
    return out


def look(pid):
    r = room(pid)
    has = (r / "draft/project.json").is_file()
    live = any(p["id"] == ("" if pid == P.FIRST else pid) for p in P.projects())
    diff = changes(pid) if has else []
    readme = next((f for f in ([] if diff == [] or not has else [r / "draft/README.md"]) + [P.home(pid) / "README.md"] + ([HERE / "project-readme.md"] if P.home(pid) == P.ROOT else []) if f.is_file()), None)
    return {"chat": chat(pid), "busy": busy(pid), "live": live, "changes": diff, "problems": P.check(r / "draft") if diff else [], "page": readme.read_text() if readme else "", "trial": (tried(pid) or {}).get("ok", True) if live else True, "unanswered": bool(chat(pid)) and chat(pid)[-1]["who"] == "you" and not busy(pid), "name": (P.read(r / "draft/project.json") or {}).get("name", "")}


def tried(pid):
    """None: nothing to try. Otherwise what run/trial.json says."""
    return P.read(P.home(pid) / "run/trial.json")


def use(pid):
    h, d = P.home(pid), room(pid) / "draft"
    new_, old = P.read(d / "project.json") or {}, next((p for p in P.projects() if p["id"] == ("" if pid == P.FIRST else pid)), {})
    study = {n: f.read_bytes() for n, f in tree(d).items() if n == "project.md" or n.startswith("files/")}
    before = {n: f.read_bytes() for n, f in tree(h).items() if n == "project.md" or n.startswith("files/")}
    if h == P.ROOT and "project.md" not in before and (HERE / "project.md").is_file():
        before["project.md"] = (HERE / "project.md").read_bytes()
    try_it = bool(new_.get("repo")) and (study != before or any(new_.get(k) != old.get(k) for k in ("repo", "branches", "prepare", "cleanup")))
    p = P.add(d)
    (h / "run").mkdir(exist_ok=True)
    if try_it:
        P.write(h / "run/trial.json", {"ok": None, "text": "Not tried out yet."})
    (room(pid) / "first.txt").unlink(missing_ok=True)
    saved = P.share(pid)
    chat(pid, "app", "This set-up is now in use." + (" " + saved if saved else "") + (" Claude tries it out first: it copies the code and checks that the app can run safely. This can take a while. Notes are studied once it has worked." if try_it else ""))
    return {"name": p["name"], "trial": try_it}


def trial(pid):
    if busy(pid):
        raise P.Wrong("Claude is still working.")
    room(pid).mkdir(parents=True, exist_ok=True, mode=0o700)   # a project added without the chat has none yet
    P.write(room(pid) / "busy.json", {"pid": os.getpid(), "what": "Claude is trying the set-up out."})
    try:
        subprocess.run([sys.executable, str(HERE / "night.py"), "--trial"], env={**os.environ, "SBC_HOME": str(P.home(pid))})
    finally:
        (room(pid) / "busy.json").unlink(missing_ok=True)
    t = tried(pid) or {}
    head = {True: "The try-out worked. ", False: "The try-out found a problem. "}.get(t.get("ok"), "The try-out did not finish. ")
    chat(pid, "app", head + str(t.get("text", ""))[:3000] + ("\n\nWrite “please fix this” and Claude changes the set-up." if t.get("ok") is False else ""))
    P.write(room(pid) / "tried.json", t)


def stop(pid):
    b = P.read(room(pid) / "busy.json")
    if b and busy(pid):
        if b["what"].startswith("Claude is trying"):
            (P.home(pid) / "run/night.stop").touch()
        else:
            (room(pid) / "stopped").touch()
            os.killpg(b["pid"], signal.SIGTERM)


def main(a):
    what, pid = a[0], a[1]
    if what == "new":
        print(new(pid))
    elif what == "edit":
        edit(pid)
    elif what == "say":
        text = sys.stdin.read().strip()[:20000]
        t = P.read(room(pid) / "tried.json")
        if text and t and t.get("ok") is False:
            (room(pid) / "tried.json").unlink()
            chat(pid, "you", text)
            turn(pid, f"The try-out of the set-up failed with this report:\n{t.get('text', '')}\n\nMy message: {text}")
        elif text:
            say(pid, text)
        else:
            turn(pid, chat(pid)[-1]["text"])   # the opening of a new project, or a message that got no answer, is already in the conversation
    elif what == "look":
        print(json.dumps(look(pid), ensure_ascii=False))
    elif what == "use":
        print(json.dumps(use(pid), ensure_ascii=False))
    elif what == "trial":
        trial(pid)
    elif what == "stop":
        stop(pid)
    elif what == "undo":   # forget changes that are not in use
        if busy(pid):
            raise P.Wrong("Claude is still working.")
        shutil.rmtree(room(pid) / "draft", ignore_errors=True)
        edit(pid)
        chat(pid, "app", "The changes were forgotten.")
    elif what == "drop":
        if busy(pid):
            stop(pid)
        shutil.rmtree(room(pid), ignore_errors=True)
    else:
        return 2


if __name__ == "__main__":
    os.umask(0o077)
    try:
        sys.exit(main(sys.argv[1:]))
    except P.Wrong as x:
        sys.exit(str(x))
    except IndexError:
        sys.exit(__doc__)
