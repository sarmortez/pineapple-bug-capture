#!/usr/bin/python3
"""The night's work: studies every marked moment, one Claude session each.

  night.py                  started by the recorder after Stop (launchd job io.github.sarmortez.pineapplebugcapture.night)
  night.py --trial          tries out a project's new set-up (setup.py): run/trial.json says how it went

Started by launchd it does each project in turn, in a process of its own (SBC_HOME names the project's folder).
It works only in its own clone of that project's code, below ~/pineapple-bug-capture-work. It stops cleanly on battery, at Claude's usage limit,
or when run/night.stop appears; whatever is not studied stays for the next run.
"""
import datetime as dt
import fcntl
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import moments as M  # noqa: E402

P = M.PROJECT
BASE = Path(os.environ.get("SBC_NIGHT") or Path.home() / "pineapple-bug-capture-work" / ("projects/" + P["id"] if P["id"] else ""))
CODE, HERE = BASE / "night", Path(__file__).resolve().parent
BRANCH = "pineapple-study"               # only in the night's own clone
LONGEST = float(os.environ.get("SBC_LONGEST", 90 * 60))   # seconds for one moment
TRIES = 3
WORK = M.RUN / "night-work"               # a study's own files: page pictures, a signed-in test browser. Emptied after each one.
ALL = M.RUN / "night.all"                 # asked for by Stop or the menu; without it only what the owner sent back is studied
HAS_CODE = bool(P.get("repo"))
NOTES = M.HOME / "project.md" if P["id"] or (M.HOME / "project.md").is_file() else HERE / "project.md"   # how this project is studied and run
FILES = M.HOME / "files"                  # laid over the clone before each study: made-up data and settings git does not carry
TRIAL = M.RUN / "trial.json"              # there after a change of the set-up; until it says ok, nothing is studied
STOP, STATUS, LOG = M.RUN / "night.stop", M.RUN / "night.json", M.RUN / "night.log"


class Halt(Exception):
    """Stops the night; the rest waits for the next one."""


def log(s):
    with open(LOG, "a") as f:
        f.write(f"{dt.datetime.now():%Y-%m-%d %H:%M:%S} {s}\n")


def on_mains():
    if "SBC_POWER" in os.environ:
        return Path(os.environ["SBC_POWER"]).read_text().strip() == "ac"
    return "AC Power" in subprocess.run(["/usr/bin/pmset", "-g", "batt"], capture_output=True, text=True).stdout


def environment():
    """The person's PATH as it was at install time, and nothing left over from another Claude session."""
    e = {k: v for k, v in os.environ.items() if not k.startswith(("CLAUDE", "ANTHROPIC"))}
    p = HERE / "path.txt"
    e["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:" + (p.read_text().strip() if p.is_file() else e.get("PATH", ""))
    e["TMPDIR"] = str(WORK)
    return e


ENV = environment()


def git(*a, check=True):
    r = subprocess.run(["git", "-C", str(CODE), *a], capture_output=True, text=True, env=ENV)
    if check and r.returncode:
        raise Halt(f"the night's copy of the code could not be prepared (git {a[0]})")
    return r.stdout.strip()


def fresh():
    """The night's own clone, exactly at the head of its first branch."""
    CODE.mkdir(parents=True, exist_ok=True)
    if not HAS_CODE:
        return
    if P.get("repo") and (CODE / ".git").is_dir() and git("config", "remote.origin.url", check=False) != P["repo"]:
        shutil.rmtree(CODE)   # the project moved to another server
        CODE.mkdir()
    if P.get("repo") and not (CODE / ".git").is_dir():
        r = subprocess.run(["git", "clone", "-q", "--branch", P["branches"][0], "--", P["repo"], str(CODE)], capture_output=True, text=True, env={**ENV, "GIT_TERMINAL_PROMPT": "0"})
        if r.returncode:
            log(f"clone: {r.stderr.strip()[-300:]}")
            raise Halt("the code could not be copied from its server")
        (M.RUN / "prepared").unlink(missing_ok=True)   # a new copy is never prepared yet
    if not (CODE / ".git").is_dir():
        raise Halt("the night's copy of the code is missing")
    for i in range(4):
        if subprocess.run(["git", "-C", str(CODE), "fetch", "-q", "--tags", "--force", "origin", *P["branches"]], capture_output=True, env=ENV).returncode == 0:
            break
        time.sleep(5 * (i + 1))
    else:
        raise Halt("the server of the code could not be reached")
    git("reset", "-q", "--hard")
    git("clean", "-q", "-fd")
    git("switch", "-q", "-C", BRANCH, "origin/" + P["branches"][0])
    git("config", "remote.origin.pushurl", "no-pushing-while-studying")
    head, mark = git("rev-parse", "HEAD"), M.RUN / "prepared"
    if P.get("prepare") and M.read(mark) != head:   # for example npm ci
        r = subprocess.run(["/bin/bash", "-c", P["prepare"]], cwd=CODE, env=ENV, capture_output=True, text=True, timeout=1200)
        log(f"prepare: {r.returncode} {r.stderr[-300:] if r.returncode else ''}")
        if r.returncode:
            raise Halt("the night's copy of the code could not be prepared")
        M.write(mark, json.dumps(head))


def lay_files():
    for f in FILES.rglob("*") if FILES.is_dir() else []:
        if f.is_file():
            (CODE / f.relative_to(FILES)).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(f, CODE / f.relative_to(FILES))


def status(state, sentence, **more):
    M.write(STATUS, {"state": state, "sentence": sentence, "pid": os.getpid(), "at": time.time(), **more})
    M.page()


on_battery_too = False   # what the owner sends back by hand is studied on battery as well


def why_stop():
    if STOP.exists():
        return "you stopped it"
    if not on_battery_too and not on_mains():
        return "the Mac went on battery"
    return None


def claude(prompt, model):
    """One session. Returns (its last words or None, cost). Raises Halt when the whole night must stop."""
    out = M.RUN / "night-session.json"
    cmd = [os.environ.get("SBC_CLAUDE", "claude"), "-p", prompt, "--model", model, "--output-format", "json", "--permission-mode", "auto",
           "--strict-mcp-config", "--disallowedTools", "AskUserQuestion", "--add-dir", str(CODE), "--add-dir", str(M.MOMENTS), "--add-dir", str(HERE), "--add-dir", str(WORK), *(["--add-dir", str(NOTES.parent)] if NOTES.parent != HERE else [])]
    # Started beside the clone, not in it: inside a git folder Claude looks through every project it knows, and one in
    # Dropbox makes the Mac ask for permission, which would hold up the whole night.
    with open(out, "w") as f:
        p = subprocess.Popen(cmd, cwd=BASE, env=ENV, stdin=subprocess.DEVNULL, stdout=f, stderr=subprocess.STDOUT, start_new_session=True)
    end, stop = time.time() + LONGEST, None
    while p.poll() is None:
        time.sleep(1)
        stop = why_stop() or ("too long" if time.time() > end else None)
        if stop:
            for s in (signal.SIGTERM, signal.SIGKILL):
                try:
                    os.killpg(p.pid, s)
                    p.wait(15)
                    break
                except subprocess.TimeoutExpired:
                    continue
                except ProcessLookupError:
                    break
            break
    text = out.read_text()
    r = {}
    for line in reversed(text.splitlines()):
        try:
            r = json.loads(line)
            break
        except ValueError:
            continue
    r = r if isinstance(r, dict) else {}
    said, cost = str(r.get("result") or text)[-1500:], r.get("total_cost_usd") or 0
    if stop and stop != "too long":
        raise Halt(stop)
    if stop:
        return None, cost
    if r.get("is_error") or p.returncode:
        log(f"session error: {said[-300:]}")
        if r.get("api_error_status") == 429 or re.search(r"(usage|weekly|session|hour|opus|rate).{0,20}limit|limit (reached|will reset)|hit your .{0,20}limit", said, re.I):
            raise Halt("Claude's usage limit was reached")
        if re.search(r"log ?in|authenticat|credential|API key", said, re.I):
            raise Halt("Claude is not signed in on this Mac")
        return None, cost
    return said, cost


def pictures(mid):
    d = M.MOMENTS / mid
    if not any((d / "pictures").glob("*.jpg")):
        subprocess.run([os.environ.get("SBC_APP", "/Applications/Pineapple Bug Capture.app/Contents/MacOS/SpokenBugCapture"), "--pictures", str(d)], capture_output=True, timeout=600)


def picture(mid):
    pics = sorted((M.MOMENTS / mid / "pictures").glob("*.jpg"))
    return {"picture": pics[0].name} if pics else {}


def study(mid, i, n, model):
    if M.nothing_said(mid):
        M.store(mid, {"result": "not_reproduced", "title": "Nothing was said except the phrases", "line": "Put aside without a study. Bring it back and send it with a note if there was something.", "tested": "only the words", **picture(mid)})
        M.put(M.MOMENTS / mid, "removed", "nothing was said")
        log(f"nothing said {mid}")
        return True, 0
    status("running", f"Studying moment {i} of {n}.", moment=mid)
    pictures(mid)
    log(f"study {mid}")
    began = time.time()
    shutil.rmtree(WORK, ignore_errors=True)
    WORK.mkdir(mode=0o700)
    lay_files()
    where = f"The checkout is {CODE}: read its CLAUDE.md first, if there is one." if HAS_CODE else "There is no copy of the code: sort and describe from the clip, the words and the notes alone, and do not reproduce."
    try:
        said, cost = claude(f"Read {HERE}/SKILL.md and follow it in study mode for the moment {mid}. How it works in this project is in {NOTES}: read that too. {where} The helper is /usr/bin/python3 {HERE}/moments.py; SBC_HOME is already set for it. Put every scratch file in {WORK}, never in /tmp: it is deleted when you finish.", model)
    finally:
        shutil.rmtree(WORK, ignore_errors=True)
    ok = (M.MOMENTS / mid / "result.json").is_file()
    log(f"{'done' if ok else 'no result'} {mid}: {(time.time() - began) / 60:.0f} min, ${cost:.2f}")
    if not ok and (M.MOMENTS / mid).is_dir():
        tries = M.read(M.MOMENTS / mid / "tries.json", []) + ["The last try ended without a result."]
        M.write(M.MOMENTS / mid / "tries.json", tries)
        if len(tries) >= TRIES:
            M.store(mid, {"result": "not_reproduced", "title": "The tool could not study this moment", "line": f"It tried on {TRIES} nights and never reached a result.",
                          "tested": "nothing", **picture(mid)})
    return ok, cost


def leave_nothing_running():
    if P.get("cleanup") and (CODE / ".git").is_dir():   # for example the project's own command that stops its containers
        try:
            r = subprocess.run(["/bin/bash", "-c", P["cleanup"]], cwd=CODE, env=ENV, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=300)
            log(f"cleanup: {r.returncode} {r.stderr[-300:] if r.returncode else ''}")
        except subprocess.TimeoutExpired:
            log("cleanup: took longer than five minutes")
    # A dev server a study forgot: whatever still runs inside the night's own clone.
    r = subprocess.run(["/usr/sbin/lsof", "-a", "-d", "cwd", "-u", str(os.getuid()), "-Fpn"], capture_output=True, text=True).stdout
    pid, here = 0, os.path.realpath(CODE)
    for line in r.splitlines():
        if line[0] == "p":
            pid = int(line[1:])
        elif line[0] == "n" and (line[1:] == here or line[1:].startswith(here + "/")) and pid != os.getpid():
            try:
                os.kill(pid, signal.SIGTERM)
                log("stopped a program left running in the clone")
            except OSError:
                pass


def trial():
    """The set-up is new or changed: can the app be started here, and safely? Nothing is studied before this has worked."""
    global on_battery_too
    on_battery_too = True
    M.RUN.mkdir(parents=True, exist_ok=True)
    lock = open(M.RUN / "night.lock", "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return M.write(TRIAL, {"ok": None, "text": "A study is running. Try it out when that is done."})
    STOP.unlink(missing_ok=True)
    r = {}
    subprocess.Popen(["/usr/bin/caffeinate", "-i", "-w", str(os.getpid())])
    try:
        fresh()
        shutil.rmtree(WORK, ignore_errors=True)
        WORK.mkdir(mode=0o700)
        lay_files()
        said, cost = claude(f"Try out the study set-up of the project {P['name']}. Nobody is there to ask. Read {NOTES} and keep to its rules: what it forbids holds here too. The code is in {CODE}; read its CLAUDE.md if there is one. "
                            "Do what the notes say under Reproduce, once: check from the code and the settings files that the app will use only made-up data and local services, or exactly the shared test services that the notes name and allow, and never anything live, then start it on the ports given, sign in if it needs that, and open one page in a headless browser. "
                            "If you are not sure that it is safe, do not start it. If the notes say that nothing is started here, only check that the files and branches they name exist. Change no code, commit nothing, push nothing. A refused tool call is final. Stop everything you started. "
                            f"Put scratch files in {WORK}. At the end write {WORK}/trial.json: {{\"ok\": true or false, \"text\": what works or what is wrong, in at most five plain sentences for the person, with the exact correction if the notes are wrong}}. ok is true only when everything the notes describe worked.", settings().get("reportModel", "opus"))
        log(f"trial: ${cost:.2f}")
        r = M.read(WORK / "trial.json", {})
        r = {"ok": r.get("ok") is True, "text": str(r.get("text") or "It ended without a report.")} if isinstance(r, dict) else {}
    except Halt as h:
        r = {"ok": None, "text": f"It did not finish because {h}."}
    except Exception as x:
        log(f"trial: {x!r}")
        r = {"ok": None, "text": "It ended with an error (see night.log)."}
    finally:
        shutil.rmtree(WORK, ignore_errors=True)
        leave_nothing_running()
        STOP.unlink(missing_ok=True)
    M.write(TRIAL, r or {"ok": None, "text": "It ended without a report."})


def settings():
    return {**(M.read(HERE / "settings.default.json") or M.read(HERE.parent / "settings.default.json") or {}), **(M.read((M.HOME.parent.parent if P["id"] else M.HOME) / "settings.json") or {})}


NOTHING, DONE, NOT_ALL, STOPPED = 3, 0, 4, 5   # how one project's night ended


def every_project():
    """One project after the other, and again while something new has come in."""
    homes = [h for h in [M.HOME] + sorted(p.parent for p in M.HOME.glob("projects/*/project.json")) if not (M.read(h / "project.json") or {}).get("removed")]
    again = True
    while again:
        again = False
        for h in homes:
            code = subprocess.run([sys.executable, __file__, *sys.argv[1:]], env={**os.environ, "SBC_HOME": str(h)}).returncode
            if code == STOPPED:
                return
            again = again or code == DONE


def main():
    os.umask(0o077)
    M.RUN.mkdir(parents=True, exist_ok=True)
    M.MOMENTS.mkdir(exist_ok=True)
    lock = open(M.RUN / "night.lock", "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return NOTHING
    STOP.unlink(missing_ok=True)
    global on_battery_too
    everything = ALL.exists()
    ALL.unlink(missing_ok=True)
    if not (M.to_study() if everything else M.to_review()):
        M.page()
        return NOTHING
    if M.read(TRIAL, {"ok": True}).get("ok") is not True:
        status("stopped", "Not studied: the changed set-up of this project has not been tried out with success yet. Open “How this project works”.")
        return NOTHING
    began, done, failed, cost, reason = dt.datetime.now(), 0, set(), 0.0, None
    on_battery_too = not everything
    model = settings().get("reportModel", "opus")
    subprocess.Popen(["/usr/bin/caffeinate", "-i", "-s", "-w", str(os.getpid())])
    try:
        reason = why_stop()
        if reason:
            raise Halt(reason)
        status("running", "Getting the newest code.")
        fresh()
        while True:   # what comes in meanwhile is taken along
            if ALL.exists():
                ALL.unlink()
                everything, on_battery_too = True, False
                reason = why_stop()
                if reason:
                    raise Halt(reason)
            left = [m for m in (M.to_study() if everything else M.to_review()) if m not in failed]
            if not left:
                break
            ok, c = study(left[0], done + len(failed) + 1, done + len(failed) + len(left), model)
            cost += c
            if ok:
                done += 1
            else:
                failed.add(left[0])
            if HAS_CODE:
                git("reset", "-q", "--hard")   # a study never leaves changes behind
    except Halt as h:
        reason = str(h)
    except Exception as x:  # the report must always say how the night ended
        log(f"error: {x!r}")
        reason = "of an error (see night.log)"
    try:
        leave_nothing_running()
    except Exception as x:
        log(f"clean-up: {x!r}")
    n, left = done, len(M.to_study())
    s = f"{began.day} {began:%b}, {began:%H:%M} to {dt.datetime.now():%H:%M}: {n} moment{'' if n == 1 else 's'} studied."
    if reason:
        s += f" It stopped because {reason}."
    if left:
        s += f" {left} not studied yet; the next night takes {'it' if left == 1 else 'them'}."
    log(s + f" ${cost:.2f}")
    status("stopped" if reason else "done", s, cost=round(cost, 2))
    STOP.unlink(missing_ok=True)
    return STOPPED if reason == "you stopped it" else NOT_ALL if reason or failed else DONE


if __name__ == "__main__":
    sys.exit(trial() if "--trial" in sys.argv else main() if "SBC_HOME" in os.environ else every_project())
