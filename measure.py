#!/usr/bin/python3
"""Measures the running recorder: processor, memory, energy and disk.
Usage: measure.py [minutes] [--home <folder>] [--every <seconds>] [--json <file>]
Counts the app, its add-on helper and the Mac's speech service against the limits; other system services are listed apart."""
import ctypes
import json
import os
import subprocess
import sys
import time


def arg(name, default):
    return sys.argv[sys.argv.index(name) + 1] if name in sys.argv else default


minutes = float(sys.argv[1]) if len(sys.argv) > 1 and not sys.argv[1].startswith("-") else 10
home = os.path.expanduser(arg("--home", "~/.pineapple-bug-capture"))
every = float(arg("--every", "10"))


class Usage(ctypes.Structure):  # rusage_info_v6
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(n, ctypes.c_uint64) for n in (
        "user system pkg_idle_wkups interrupt_wkups pageins wired resident footprint start_abs exit_abs child_user child_system child_pkg_idle child_interrupt child_pageins "
        "child_elapsed diskio_read diskio_written qos_default qos_maintenance qos_background qos_utility qos_legacy qos_user_init qos_user_inter billed_system serviced_system "
        "logical_writes lifetime_max_footprint instructions cycles billed_energy serviced_energy interval_max_footprint runnable_time flags user_ptime system_ptime pinstructions "
        "pcycles energy_nj penergy_nj secure_time_in_system secure_ptime_in_system neural_footprint lifetime_max_neural interval_max_neural").split()] + [("reserved", ctypes.c_uint64 * 9)]


lib = ctypes.CDLL("/usr/lib/libproc.dylib")


def usage(pid):
    u = Usage()
    return u if lib.proc_pid_rusage(pid, 6, ctypes.byref(u)) == 0 else None


def processes():
    out = {}
    for line in subprocess.run(["ps", "-axo", "pid=,time=,command="], capture_output=True, text=True).stdout.splitlines():
        pid, t, command = line.split(None, 2)
        parts = [float(x) for x in t.replace("-", ":").split(":")]
        seconds = sum(p * k for p, k in zip(reversed(parts), (1, 60, 3600, 86400)))
        name = None
        if "/SpokenBugCapture" in command.split(" --")[0] and "tests" not in command:
            name = "app" if (home in command or "--home" not in sys.argv) else None
        elif "sbc-relay" in command:
            name = "add-on helper" if (home in command or "--home" not in sys.argv) else None
        elif "localspeechrecognition" in command:
            name = "speech service"
        elif command.endswith("/replayd"):
            name = "screen-capture service *"
        elif "/WindowServer" in command:
            name = "display service *"
        if name:
            out[int(pid)] = (name, seconds)
    return out


def disk():
    d = os.path.join(home, "recordings")
    return sum(os.path.getsize(os.path.join(d, f)) for f in os.listdir(d)) if os.path.isdir(d) else 0


first = processes()
begin = {p: t for p, (_, t) in first.items()}
energy = {p: usage(p).energy_nj for p in first if usage(p)}
cpu, peak, joules, memory = {}, {}, {}, []
t0, disk0 = time.time(), disk()
while True:
    left = minutes * 60 - (time.time() - t0)
    time.sleep(max(0.0, min(every, left)))
    total = 0
    for pid, (name, seconds) in processes().items():
        begin.setdefault(pid, 0 if pid not in first else seconds)
        cpu.setdefault(name, {})[pid] = seconds - begin[pid]
        u = usage(pid)
        if u:
            energy.setdefault(pid, 0)
            joules.setdefault(name, {})[pid] = (u.energy_nj - energy[pid]) / 1e9
            mb = (u.footprint + u.neural_footprint) / 1e6
            peak[name] = max(peak.get(name, 0), mb)
            if "*" not in name:
                total += mb
    memory.append(total)
    if left <= every:
        break
length = time.time() - t0
rows = {n: {"cpu_percent_of_a_core": round(100 * sum(v.values()) / length, 2), "peak_MB": round(peak.get(n, 0)), "watts": round(sum(joules.get(n, {}).values()) / length, 3)} for n, v in cpu.items()}
ours = [r for n, r in rows.items() if "*" not in n]
result = {
    "minutes": round(length / 60, 1),
    "each": rows,
    "total": {"cpu_percent_of_a_core": round(sum(r["cpu_percent_of_a_core"] for r in ours), 2), "average_MB": round(sum(memory) / len(memory)), "peak_MB": round(max(memory)), "watts": round(sum(r["watts"] for r in ours), 3)},
    "disk_MB_per_hour": round((disk() - disk0) / 1e6 / (length / 3600), 1),
}
print(json.dumps(result, indent=1))
if "--json" in sys.argv:
    json.dump(result, open(arg("--json", ""), "w"), indent=1)
