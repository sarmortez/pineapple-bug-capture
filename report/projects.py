#!/usr/bin/python3
"""The projects of the recorder. Each is a folder with its own recordings, moments, report and rules.

  projects.py list                              every project (JSON), also removed ones
  projects.py add <folder>                      check a set-up folder and use it (new project or update)
  projects.py share <id>                        save its set-up in the project's own code folder too
  projects.py remove <id> | restore <id>        removed projects are deleted for good after 30 days
  projects.py tidy                              delete what was removed 30 days ago
  projects.py addon                             write every project's addresses into the installed add-on

One project may live in the tool's own folder; it is called "first" here and comes from settings.json (install.sh --project).
Without an address it is only a placeholder, and is left out as soon as there is a real project.
A set-up folder holds project.json, project.md (notes for the study), README.md (for the person), and as needed
actions/ (scripts behind buttons) and files/ (made-up data laid over the code copy). SETUP.md describes them.
"""
import fnmatch
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = Path(os.environ.get("SBC_ROOT", Path.home() / ".pineapple-bug-capture"))
FIRST = "first"          # the project in ROOT itself; its id inside the program is ""
KEPT_DAYS = 30
RESULTS = ("serious_bug", "your_call", "request", "idea", "not_reproduced", "small_bug", "already_fixed", "expected")
KEYS = {"id": str, "name": str, "addresses": list, "about": str, "source": str, "repo": str, "branches": list, "build": str, "plan": str, "prepare": str, "cleanup": str, "actions": list}
PARTS = ("project.json", "project.md", "README.md", "actions", "files")
SHARED = ".pineapple-bug-capture"   # the set-up in the project's own repository, for the team and for another Mac
SECRET = [".env", ".env.local", ".env.development", ".env.production", ".env.staging", ".env.test", ".env.*.local", "*.pem", "*.key", "*.p12", "*credentials*.json", "*service-account*.json", "*.local.md"]


class Wrong(Exception):
    pass


def read(p, default=None):
    try:
        return json.loads(Path(p).read_text())
    except (OSError, ValueError):
        return default


def write(p, data):
    t = Path(p).with_name(f".{Path(p).name}.{os.getpid()}.new")
    t.write_text(data if isinstance(data, str) else json.dumps(data, indent=2, ensure_ascii=False))
    os.chmod(t, 0o600)
    os.replace(t, p)


def home(pid):
    if pid in ("", FIRST):
        return ROOT
    if not re.fullmatch(r"[a-z0-9-]{1,30}", pid):
        raise Wrong("a project's id has only small letters, digits and dashes")
    return ROOT / "projects" / pid


def settings():
    return {**(read(HERE / "settings.default.json") or read(HERE.parent / "settings.default.json") or {}), **(read(ROOT / "settings.json") or {})}


def first():
    s = settings()
    return {"id": "", "name": s["projectName"], "addresses": s["addresses"], "build": "", "plan": "", "branches": [], "actions": [], **(read(ROOT / "project.json") or {}), "id": ""}


def projects(removed=False):
    all_ = [first()] + [p for p in (read(f) for f in sorted(ROOT.glob("projects/*/project.json"))) if p]
    out = [p for p in all_ if removed or not p.get("removed")]
    return out if all_[0]["addresses"] or not any(p["id"] and not p.get("removed") for p in all_) else [p for p in out if p["id"]]


def check(folder):
    """What is wrong with a set-up folder, in words the person and Claude both understand. Empty = ready."""
    folder, bad = Path(folder), []
    p = read(folder / "project.json")
    if not isinstance(p, dict):
        return ["project.json is missing or not valid JSON"]
    for k, v in p.items():
        if k not in KEYS:
            bad.append(f"project.json: '{k}' is not a known setting")
        elif not isinstance(v, KEYS[k]):
            bad.append(f"project.json: '{k}' must be a {KEYS[k].__name__}")
    if bad:
        return bad
    if p.get("id") and not re.fullmatch(r"[a-z0-9-]{1,30}", p["id"]) or p.get("id") == FIRST:
        bad.append("project.json: the id has only small letters, digits and dashes")
    if not p.get("name", "").strip() or len(p.get("name", "")) > 40:
        bad.append("project.json: the name is missing or longer than 40 characters")
    if not p.get("addresses") or not all(isinstance(a, str) and re.fullmatch(r"https?://[A-Za-z0-9.-]+(:\d+)?", a) for a in p["addresses"]):
        bad.append("project.json: addresses look like https://app.example.com, without a path")
    if p.get("repo") and (p["repo"].startswith("-") or not re.match(r"(https://|ssh://|git@)", p["repo"])):
        bad.append("project.json: repo must be the address of a git server (https://, ssh:// or git@)")
    if any(not isinstance(b, str) or not re.fullmatch(r"[\w][\w./-]*", b) for b in p.get("branches", [])) or p.get("repo") and not p.get("branches"):
        bad.append("project.json: branches must list at least one branch name")
    ids = set()
    for a in p.get("actions", []):
        if not isinstance(a, dict) or not re.fullmatch(r"[a-z0-9-]{1,30}", str(a.get("id", ""))) or a["id"] in ids or set(a) - {"id", "label", "for", "prompt", "script", "then"}:
            bad.append("actions: each has its own id (small letters, digits, dashes), label, for, prompt or script, and then")
            continue
        ids.add(a["id"])
        if not isinstance(a.get("label"), str) or not 1 <= len(a["label"]) <= 40:
            bad.append(f"action {a['id']}: the label is missing or longer than 40 characters")
        if not isinstance(a.get("for"), list) or not a["for"] or set(map(str, a["for"])) - set(RESULTS):
            bad.append(f"action {a['id']}: 'for' lists results from {', '.join(RESULTS)}")
        if a.get("then", "stay") not in ("stay", "unresolved", "archive"):
            bad.append(f"action {a['id']}: 'then' is stay, unresolved or archive")
        if ("prompt" in a) == ("script" in a):
            bad.append(f"action {a['id']}: it has either a prompt or a script")
        elif "prompt" in a and (not isinstance(a["prompt"], str) or "{item}" not in a["prompt"]):
            bad.append(f"action {a['id']}: the prompt needs {{item}} where the item's text goes")
        elif "script" in a and (not re.fullmatch(r"[\w-]+\.(py|sh)", str(a["script"])) or not (folder / "actions" / a["script"]).is_file()):
            bad.append(f"action {a['id']}: its script must be a .py or .sh file in actions/")
    for f, least in (("project.md", 200), ("README.md", 200)):
        if not (folder / f).is_file() or len((folder / f).read_text().strip()) < least:
            bad.append(f"{f} is missing or too short")
    if any(f.is_symlink() for f in folder.rglob("*")):
        bad.append("links to other files are not allowed")
    if set(x.name for x in folder.iterdir() if not x.name.startswith(".")) - set(PARTS):
        bad.append(f"only these belong here: {', '.join(PARTS)}")
    return bad


def private(folder):
    for f in Path(folder).rglob("*"):
        if not f.is_symlink():
            os.chmod(f, 0o700 if f.is_dir() else 0o600)


def add(folder):
    folder = Path(folder)
    bad = check(folder)
    if bad:
        raise Wrong("Not ready: " + "; ".join(bad))
    p = read(folder / "project.json")
    h = home(p.get("id", ""))
    shared = folder.resolve().name == SHARED   # straight from a repository: git may not carry all of files/, so what is here stays
    if shared:
        p["source"] = str(folder.resolve().parent)
    taken = {a.rstrip("/") for q in projects() if q["id"] != p.get("id", "") for a in q["addresses"]}
    if taken & set(p["addresses"]):
        raise Wrong("Not ready: another project already uses this address")
    h.mkdir(parents=True, exist_ok=True, mode=0o700)
    for d in ("actions", "files"):
        if not (shared and d == "files"):
            shutil.rmtree(h / d, ignore_errors=True)
        if (folder / d).is_dir():
            shutil.copytree(folder / d, h / d, dirs_exist_ok=True)
            private(h / d)
    for f in ("project.md", "README.md"):
        write(h / f, (folder / f).read_text())
    write(h / "project.json", {**p, "id": p.get("id", "")})
    addon()
    return p


def share(pid):
    """Saves the set-up in the project's code folder, beside the code. Never commits. What git would not carry there, such as
    settings with keys, is left out. Returns one line for the person; empty when the project has no code folder."""
    h = home(pid)
    p = next((p for p in projects() if p["id"] == ("" if pid == FIRST else pid)), None) or {}
    source = Path(p.get("source") or "/nowhere")
    if not source.is_dir():
        return ""
    to, left = source / SHARED, []
    if to.is_symlink() or to.exists() and not to.is_dir():
        return f"The set-up could not be saved in the code folder: {SHARED} there is not a folder."

    def ignored(rel):
        return any(fnmatch.fnmatch(Path(rel).name, s) for s in SECRET) or subprocess.run(["/usr/bin/git", "-C", str(source), "check-ignore", "-q", "--", rel], capture_output=True).returncode == 0
    try:
        to.mkdir(exist_ok=True, mode=0o755)
        for n in ("actions", "files"):
            if (to / n).is_symlink():
                return f"The set-up could not be saved in the code folder: {SHARED}/{n} there is a link."
            shutil.rmtree(to / n, ignore_errors=True)
        for f in sorted(x for n in PARTS[1:] for x in ([h / n] if (h / n).is_file() else (h / n).rglob("*")) if x.is_file() and x.name != ".DS_Store"):
            rel = f.relative_to(h).as_posix()
            if rel.startswith("files/") and ignored(rel[6:]):
                left.append(rel[6:])
                continue
            write_open(to / rel, f.read_bytes())
        write_open(to / "project.json", (json.dumps({k: v for k, v in p.items() if k in KEYS and k != "source"}, indent=2, ensure_ascii=False) + "\n").encode())
    except OSError as x:
        return f"The set-up could not be saved in the code folder ({x.strerror})."
    some = ", ".join(left[:4]) + (f" and {len(left) - 4} more" if len(left) > 4 else "")
    return f"The set-up is also saved in your code folder, in {SHARED}. Nothing was committed: do that when you like." + (f" Left out, because git does not carry them or they may hold keys: {some}." if left else "")


def write_open(p, data):
    """A normal file for a repository, not a private one. Replaces a link instead of writing through it."""
    p.parent.mkdir(parents=True, exist_ok=True)
    t = p.with_name(f".{p.name}.{os.getpid()}.new")
    t.write_bytes(data)
    os.chmod(t, 0o644)
    os.replace(t, p)


def remove(pid):
    left = [p for p in projects() if p["id"] != ("" if pid == FIRST else pid)]
    if not left:
        raise Wrong("The last project cannot be removed. Add another one first.")
    mark(pid, True)


def mark(pid, gone):
    p = next((p for p in projects(removed=True) if p["id"] == ("" if pid == FIRST else pid)), None)
    if not p:
        raise Wrong("there is no such project")
    p.pop("removed", None)
    if gone:
        p["removed"] = time.time()
    write(home(pid) / "project.json", p)
    addon()


def tidy():
    for p in projects(removed=True):
        if p.get("removed") and time.time() - p["removed"] > KEPT_DAYS * 86400:
            if p["id"]:
                shutil.rmtree(home(p["id"]))
                shutil.rmtree(Path.home() / "pineapple-bug-capture-work/projects" / p["id"], ignore_errors=True)   # the tool's own copy of the code
            else:
                for d in ("moments", "recordings"):   # the tool itself lives beside them
                    shutil.rmtree(ROOT / d, ignore_errors=True)


def addon():
    ext = ROOT / "extension"
    if not (ext / "manifest.json").is_file():
        return
    addresses = list(dict.fromkeys(a.rstrip("/") for p in projects() for a in p["addresses"]))
    manifest = read(ext / "manifest.json")
    # Chrome's patterns know no port: a page on another port of the same host is sorted out by the add-on itself.
    # No project yet: Chrome wants at least one, so an address that cannot exist.
    patterns = sorted({re.sub(r"^(https?://[^/:]+)(:\d+)?$", r"\1/*", a) for a in addresses}) or ["https://no-project.invalid/*"]
    manifest["host_permissions"] = patterns
    for c in manifest["content_scripts"]:
        c["matches"] = patterns
    (ext / "manifest.json").write_text(json.dumps(manifest, indent=2))
    build = hashlib.sha256(b"".join((ext / f).read_bytes() for f in ("manifest.json", "background.js", "page.js", "notes.js")) + json.dumps(addresses).encode()).hexdigest()[:12]
    (ext / "config.js").write_text(f"export const ADDRESSES = {json.dumps(addresses)};\nexport const BUILD = {json.dumps(build)};\n")
    (ext / "build.txt").write_text(build)   # the recorder compares it and tells the add-on to reload


if __name__ == "__main__":
    os.umask(0o077)
    a = sys.argv[1:]
    try:
        if a[:1] == ["add"] and len(a) == 2:
            print(f"{add(a[1])['name']} is ready.")
        elif a[:1] == ["share"] and len(a) == 2:
            print(share(a[1]) or "This project has no code folder.")
        elif a[:1] in (["remove"], ["restore"]) and len(a) == 2:
            remove(a[1]) if a[0] == "remove" else mark(a[1], False)
        elif a == ["tidy"]:
            tidy()
        elif a == ["addon"]:
            addon()
        elif a == ["list"]:
            print(json.dumps([{"id": p["id"] or FIRST, "name": p["name"], "addresses": p["addresses"], "removed": p.get("removed")} for p in projects(removed=True)], ensure_ascii=False))
        else:
            sys.exit(__doc__)
    except Wrong as x:
        sys.exit(str(x))
