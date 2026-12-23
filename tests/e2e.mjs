// Scripted checks of the recorder with a separate test browser and a computer voice.
// Usage: node e2e.mjs <scenario> [--bin <dir with SpokenBugCapture and sbc-relay>]   scenarios: start | report | pen | voice | tabs | projects | add | empty | pause | soak
// Needs: ffmpeg, node 22, "Chrome for Testing" (CHROME=<path to the .app>), and screen permission for the terminal.
// It never uses the person's Chrome, and hears a sound file, not the room.
import { execFileSync, spawn } from "node:child_process";
import fs from "node:fs";
import http from "node:http";
import net from "node:net";
import os from "node:os";
import path from "node:path";

const scenario = process.argv[2];
const arg = f => (process.argv.includes(f) ? process.argv[process.argv.indexOf(f) + 1] : undefined);
const here = path.dirname(new URL(import.meta.url).pathname);
const tool = path.resolve(decodeURIComponent(here), "..");
const bin = arg("--bin") ?? path.join(os.homedir(), ".pineapple-bug-capture-build/release");
const base = path.join(os.homedir(), ".pineapple-bug-capture-test");
const home = path.join(base, scenario);
const PORT = { start: 4787, voice: 4788, tabs: 4789, pause: 4790, soak: 4791, report: 4792, pen: 4793, projects: 4794, add: 4795, empty: 4796 }[scenario];
const SECOND = `http://localhost:${PORT + 50}`; // the second project's app, in the scenario "projects"
const SITE = `http://localhost:${PORT}`, OTHER = `http://127.0.0.1:${PORT}`;
const sleep = s => new Promise(r => setTimeout(r, s * 1000));
const now = () => Date.now() / 1000;
const results = [];
const check = (name, ok, detail = "") => { results.push(!!ok); console.log(`${ok ? "PASS" : "FAIL"}  ${name}${detail !== "" ? `  (${detail})` : ""}`); };

// ---- page -------------------------------------------------------------------------------------
const page = q => `<!doctype html><title>Test page ${q.get("n") ?? ""}</title><style>body{font:12px sans-serif;margin:0;background:#fff}#f{position:fixed;inset:0;display:none;background:#0f0}</style>
<script>${q.has("boom") ? 'throw new Error("early boom")' : ""}</script><div id=f></div><h3>Order overview ${q.get("n") ?? ""}</h3><p>Small text 12 px: 1,234 orders, 56.7% shipped, list 8891</p>
<button id=b aria-label="Show details">x</button><label>Password <input id=p type=password></label><label>Name <input id=i></label><button id=e>Break it</button><button id=r>Ask server</button><pre id=t></pre>
<script>e.onclick=()=>{setTimeout(()=>{throw new Error("late boom token=supersecret123 eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.abcDEF123")},0)};r.onclick=()=>fetch("/fail?token=abc&id=7",{headers:{Authorization:"Bearer hush"}});
${q.has("flash") ? 'setTimeout(()=>{f.style.display="block";setTimeout(()=>f.style.display="none",100)},700);' : ""}
${q.has("busy") ? 'let k=0;setInterval(()=>{k++;t.textContent=Array.from({length:60},(_,i)=>(k*7919*(i+1)%99991)+" row "+i+" value "+(k*i%977)).join("\\n");document.body.style.background=k%2?"#fff":"#f4f7fb"},3000);const c=document.createElement("canvas");c.style="position:fixed;right:0;top:60px";document.body.append(c);const x=c.getContext("2d");const S=Array.from({length:1500},(_,i)=>[(i*7919)%4000,(i*6101)%1600,8+i%40,"hsl("+(i*47%360)+" 60% "+(45+i%40)+"%)"]);let o=0;const D=()=>{if(c.width!==(innerWidth*.6|0)||c.height!==(innerHeight*.8|0)){c.width=innerWidth*.6;c.height=innerHeight*.8}x.fillStyle="#eef";x.fillRect(0,0,c.width,c.height);for(const[a,b,r,h]of S){x.fillStyle=h;x.fillRect((a+o)%4000-200,b,r,r)}x.fillStyle="#222";for(let i=0;i<60;i++)x.fillText("Item "+(i*311%999),(i*397+o)%4000-200,(i*73)%c.height)};D();setInterval(()=>{if(Date.now()/1000%20<5||c.width!==(innerWidth*.6|0)){o+=6;D()}},33);' : ""}</script>`;
const answer = (q, s) => {
  const u = new URL(q.url, SITE);
  if (u.pathname === "/fail") { s.writeHead(500); return s.end("no"); }
  s.writeHead(200, { "content-type": "text/html" });
  s.end(u.pathname === "/other" ? "<title>Private mail</title><body style='background:#f0f'>" : q.headers.host?.endsWith(String(PORT + 50)) ? "<title>Second app</title><body style='background:#00f'>" : page(u.searchParams));
};
const servers = [PORT, ...(scenario === "projects" ? [PORT + 50] : [])].map(p => http.createServer(answer).listen(p));

// ---- sound ------------------------------------------------------------------------------------
function makeSound(lines, length) {
  const pcm = Buffer.alloc(length * 32000);
  for (const [at, text, voice] of lines) {
    const f = path.join(home, "line.wav");
    execFileSync("say", ["-v", voice ?? "Samantha", "-o", f, "--data-format=LEI16@16000", "[[slnc 200]] " + text]); // without it the word starts in the middle of its first sound
    const d = execFileSync("ffmpeg", ["-v", "error", "-i", f, "-f", "s16le", "-ar", "16000", "-ac", "1", "-"], { maxBuffer: 1e8 });
    const from = Math.round((at - 0.2) * 16000) * 2;
    d.copy(pcm, from, 0, Math.min(d.length, pcm.length - from));
  }
  fs.writeFileSync(path.join(home, "s.raw"), pcm);
  execFileSync("ffmpeg", ["-v", "error", "-y", "-f", "s16le", "-ar", "16000", "-ac", "1", "-i", path.join(home, "s.raw"), path.join(home, "sound.wav")]);
  return path.join(home, "sound.wav");
}

// ---- recorder ---------------------------------------------------------------------------------
let app;
function startRecorder(plan) {
  fs.writeFileSync(path.join(home, "plan.json"), JSON.stringify({ home, assumeFront: true, ...plan }));
  app = spawn(path.join(bin, "SpokenBugCapture"), ["--test", path.join(home, "plan.json"), "--resources", path.join(home, "res")], { stdio: "ignore" });
}
const say = d => new Promise((ok, no) => { const c = net.connect(path.join(home, "run/app.sock"), () => c.end(JSON.stringify({ type: "test", do: d }) + "\n", () => setTimeout(ok, 50))); c.on("error", no); });
const status = () => { try { return JSON.parse(fs.readFileSync(path.join(home, "run/status.json"))); } catch { return {}; } };
async function until(f, s, step = 0.1) { const t = now(); while (now() - t < s) { if (await f()) return Math.max(now() - t, 0.001); await sleep(step); } return null; }
const log = () => { try { return fs.readFileSync(path.join(home, "run/app.log"), "utf8"); } catch { return ""; } };
const moments = (home_ = home) => fs.readdirSync(path.join(home_, "moments")).filter(n => !n.startsWith(".")).sort().map(n => {
  const d = path.join(home_, "moments", n);
  return { dir: d, name: n, ...JSON.parse(fs.readFileSync(path.join(d, "clip.json"))), words: fs.readFileSync(path.join(d, "words.txt"), "utf8"), raw: fs.readFileSync(path.join(d, "notes.jsonl"), "utf8"),
    notes: fs.readFileSync(path.join(d, "notes.jsonl"), "utf8").split("\n").filter(Boolean).map(l => JSON.parse(l)) };
});
const pieces = (h = home) => fs.readdirSync(path.join(h, "recordings")).filter(n => /^\d+\.json$/.test(n)).sort().map(n => ({ file: path.join(h, "recordings", n.replace("json", "mov")), ...JSON.parse(fs.readFileSync(path.join(h, "recordings", n))) }));

/** [{t, colour}] of every frame: the average colour of a small copy. */
function frames(file, start) {
  if (!execFileSync("ffprobe", ["-v", "error", "-select_streams", "v", "-show_entries", "stream=codec_type", "-of", "csv=p=0", file]).toString().trim()) return [];
  const ts = execFileSync("ffprobe", ["-v", "error", "-select_streams", "v", "-show_entries", "frame=pts_time", "-of", "csv=p=0", file]).toString().split("\n").map(l => parseFloat(l)).filter(x => !isNaN(x));
  const px = execFileSync("ffmpeg", ["-v", "error", "-i", file, "-fps_mode", "vfr", "-enc_time_base", "1:16000", "-vf", "crop=iw:ih/2:0:ih/2,scale=1:1:flags=area,format=rgb24", "-f", "rawvideo", "-"], { maxBuffer: 1e8 });
  return ts.slice(0, px.length / 3).map((t, i) => ({ t: start + t, c: [px[i * 3], px[i * 3 + 1], px[i * 3 + 2]] }));
}
const isPink = ({ c }) => c[0] > 160 && c[1] < 100 && c[2] > 160, isGreen = ({ c }) => c[1] > 160 && c[0] < 160 && c[2] < 130;

// ---- browser ----------------------------------------------------------------------------------
async function startBrowser(size = "1200,800") {
  const profile = path.join(home, "profile"), hosts = path.join(profile, "NativeMessagingHosts"), ext = path.join(home, "extension");
  fs.mkdirSync(hosts, { recursive: true });
  fs.cpSync(path.join(tool, "extension"), ext, { recursive: true });
  const m = JSON.parse(fs.readFileSync(path.join(ext, "manifest.json")));
  m.host_permissions = ["http://localhost/*"]; m.content_scripts.forEach(c => (c.matches = ["http://localhost/*"]));
  fs.writeFileSync(path.join(ext, "manifest.json"), JSON.stringify(m));
  fs.writeFileSync(path.join(ext, "config.js"), `export const ADDRESSES=${JSON.stringify(scenario === "projects" ? [SITE, SECOND] : [SITE])};export const BUILD="test";`);
  fs.writeFileSync(path.join(ext, "build.txt"), "test");
  fs.copyFileSync(path.join(bin, "sbc-relay"), path.join(home, "sbc-relay"));
  fs.writeFileSync(path.join(home, "socket-path"), path.join(home, "run/app.sock"));
  fs.writeFileSync(path.join(hosts, "io.github.sarmortez.pineapplebugcapture.json"), JSON.stringify({ name: "io.github.sarmortez.pineapplebugcapture", description: "test", path: path.join(home, "sbc-relay"), type: "stdio", allowed_origins: [`chrome-extension://${fs.readFileSync(path.join(tool, "extension/extension-id.txt"), "utf8")}/`] }));
  const debug = PORT + 1000;
  const front = execFileSync("sh", ["-c", "lsappinfo info -only bundleid $(lsappinfo front)"]).toString().match(/"([^"]+)"\s*$/)?.[1];
  spawn(path.join(process.env.CHROME, "Contents/MacOS/Google Chrome for Testing"), [`--user-data-dir=${profile}`, `--remote-debugging-port=${debug}`, `--load-extension=${ext}`, "--no-first-run", "--no-default-browser-check", "--use-mock-keychain", "--no-proxy-server", "--disable-backgrounding-occluded-windows", "--disable-renderer-backgrounding", "--disable-features=CalculateNativeWinOcclusion", `--window-size=${size}`, `--window-position=${{ voice: 40, tabs: 120, pause: 200, soak: 60, pen: 280, projects: 360, add: 440 }[scenario]},60`, `${OTHER}/other`], { stdio: "ignore" });
  const web = (p, method = "GET") => fetch(`http://127.0.0.1:${debug}/json/${p}`, { method, signal: AbortSignal.timeout(3000) });
  const list = async () => (await (await web("list")).json()).filter(t => t.type === "page");
  if ((await until(async () => { try { return (await list()).some(t => t.url.startsWith(OTHER)); } catch { return false; } }, 15, 0.3)) === null) throw new Error("the test browser did not start");
  if (front) execFileSync("open", ["-b", front]); // give the keyboard back
  const attach = async t => {
    const ws = new WebSocket(t.webSocketDebuggerUrl); await new Promise((ok, no) => { ws.onopen = ok; ws.onerror = no; });
    let id = 0; const waiting = new Map();
    ws.onmessage = e => { const m = JSON.parse(e.data); waiting.get(m.id)?.(m); };
    const cmd = (method, params = {}) => new Promise((ok, no) => { const i = ++id; const k = setTimeout(() => no(new Error(method + " got no answer")), 5000); waiting.set(i, m => { clearTimeout(k); m.error ? no(new Error(m.error.message)) : ok(m.result); }); ws.send(JSON.stringify({ id: i, method, params })); });
    const type = text => cmd("Input.insertText", { text });
    const click = async sel => {
      const { result } = await cmd("Runtime.evaluate", { expression: `(()=>{const r=document.querySelector("${sel}").getBoundingClientRect();return [r.x+r.width/2,r.y+r.height/2]})()`, returnByValue: true });
      if (!result.value) throw new Error(`click ${sel}: ${JSON.stringify(result)}`);
      const [x, y] = result.value;
      for (const type of ["mousePressed", "mouseReleased"]) await cmd("Input.dispatchMouseEvent", { type, x, y, button: "left", clickCount: 1 });
    };
    return { click, fill: async (sel, t) => { await click(sel); await type(t); }, keyboard: { type }, goto: url => cmd("Page.navigate", { url }), bringToFront: () => web(`activate/${t.id}`), close: () => web(`close/${t.id}`), cmd };
  };
  const first = await attach((await list()).find(t => t.url.startsWith(OTHER)));
  const open = async (url, newWindow = false) => {
    if (!newWindow) return attach(await (await web(`new?${encodeURIComponent(url)}`, "PUT")).json());
    const { targetId } = await first.cmd("Target.createTarget", { url, newWindow: true });
    return attach((await list()).find(t => t.id === targetId));
  };
  return { open, first, quit: () => first.cmd("Browser.close").catch(() => {}) };
}

function prepare(settings = {}) {
  fs.rmSync(home, { recursive: true, force: true });
  fs.mkdirSync(path.join(home, "res"), { recursive: true });
  fs.mkdirSync(path.join(home, "run"), { recursive: true });
  fs.copyFileSync(path.join(tool, "settings.default.json"), path.join(home, "res/settings.default.json"));
  fs.copyFileSync(path.join(tool, "recheck/transcribe.py"), path.join(home, "res/transcribe.py"));
  fs.writeFileSync(path.join(home, "settings.json"), JSON.stringify({ projectName: "Demo", addresses: [SITE], browsers: ["com.google.chrome.for.testing"], ...settings }));
}
const ready = () => until(() => status().mode === "waiting" && !status().trouble?.length, 20);

const scenarios = {
  /** Opens no browser: the script plays the add-on's part. If an app is using the microphone now, the real pause is checked too. */
  async start() {
    prepare();
    startRecorder({ sound: makeSound([[6, "Pineapple bug."], [8, "The label is cut off."], [11, "Pineapple done."]], 60), noBadge: true });
    await until(() => fs.existsSync(path.join(home, "run/app.sock")), 5);
    const c = net.connect(path.join(home, "run/app.sock")); await sleep(0.3);
    const tell = o => c.write(JSON.stringify(o) + "\n");
    tell({ type: "state", current: 1, focused: true, windows: [{ id: 1, left: 0, top: 0, width: 900, height: 700, tab: 2, url: SITE + "/en" }] });
    await sleep(0.3); await say("start like a person"); await sleep(1);
    if (status().mode === "paused") {
      check("Start says which app is in the way", / is using the microphone$| call is open$/.test(status().sentence), status().sentence);
      await say("ignore us.zoom.xos");
    }
    check("records when the project's tab was in front before Start", (await until(() => status().mode === "recording", 2)) !== null, status().sentence);
    await say("settings");
    check("a phrase is saved", await until(() => moments().length === 1 && moments()[0].moment.how === "voice", 25));
    await say("do not ignore"); await sleep(0.5);
    const mic = spawn("ffmpeg", ["-v", "error", "-f", "avfoundation", "-i", ":MacBook Pro Microphone", "-t", "25", "-f", "null", "-"]);
    const is = (m, s = 6) => until(() => status().mode === m, s);
    check("pauses for another app by default", await is("paused"), status().sentence);
    await say("settings"); await say("record anyway");
    check("Record anyway starts it again", await is("recording", 2), status().sentence);
    await say("pause"); check("Pause still works in the meeting", await is("paused", 2), status().sentence);
    await say("pause"); check("Resume goes on in the meeting", await is("recording", 2));
    await say("stop"); await sleep(0.3); await say("start"); check("a new Start pauses again", await is("paused", 4), status().sentence);
    await say("do not pause during meetings"); check("the setting starts it again at once", await is("recording", 2), status().sentence);
    check("the setting is saved", JSON.parse(fs.readFileSync(path.join(home, "settings.json"))).pauseDuringMeetings === false);
    await say("pause during meetings"); check("switched back, it pauses again", await is("paused", 4));
    mic.kill(); await is("recording", 10); await sleep(3);
    const pid = status().pid; process.kill(pid, "SIGTERM");
    const alive = () => { try { process.kill(pid, 0); return true; } catch { return false; } };
    check("closes when asked to, while recording", await until(() => !alive(), 8));
    const last = fs.readdirSync(path.join(home, "recordings")).filter(n => n.endsWith(".mov")).sort().at(-1);
    let long = 0; try { long = +execFileSync("ffprobe", ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path.join(home, "recordings", last)]).toString(); } catch {}
    check("the open file is finished", long > 1, `${long.toFixed(1)} s`);
    check("only changed settings are written", !("tailSeconds" in JSON.parse(fs.readFileSync(path.join(home, "settings.json")))));
    check("the settings window can be drawn", fs.existsSync(path.join(home, "run/settings.png")));
    c.end();
  },

  /** The report inside the app: a button in the window must reach the moment. No browser. */
  async report() {
    prepare();
    for (const f of ["moments.py", "night.py"]) { fs.mkdirSync(path.join(home, "report"), { recursive: true }); fs.copyFileSync(path.join(tool, "report", f), path.join(home, "report", f)); }
    const made = ["2026-12-22_200000_bug", "2026-12-22_200100_request"], b = path.join(home, "projects/second");
    fs.mkdirSync(b, { recursive: true }); fs.writeFileSync(path.join(b, "project.json"), JSON.stringify({ id: "second", name: "Shop", addresses: [OTHER] }));
    for (const [h, id] of [...made.map(id => [home, id]), [b, made[0]]]) {
      const d = path.join(h, "moments", id); fs.mkdirSync(path.join(d, "pictures"), { recursive: true });
      fs.writeFileSync(path.join(d, "clip.json"), JSON.stringify({ moment: { kind: id.slice(18), start: 0, markedAt: 30, end: 40, how: "voice" }, parts: [], app: "test" }));
      execFileSync("ffmpeg", ["-v", "error", "-f", "lavfi", "-i", "color=c=steelblue:s=800x500", "-frames:v", "1", path.join(d, "pictures/after-000.0.jpg")]);
      fs.writeFileSync(path.join(home, "r.json"), JSON.stringify({ result: id.endsWith("bug") ? "your_call" : "request", title: "A title", line: "A line.", tested: "nothing", question: "Keep or change?", deliver: "Do it.", picture: "after-000.0.jpg" }));
      execFileSync("/usr/bin/python3", [path.join(home, "report/moments.py"), "result", id, path.join(home, "r.json")], { env: { ...process.env, SBC_HOME: h } });
    }
    startRecorder({ noSound: true, ignoreOtherMicrophones: true, noBadge: true });
    await until(() => fs.existsSync(path.join(home, "run/app.sock")), 5); await sleep(0.5); await say("report");
    check("Keep in the window archives the item", await until(() => { try { return JSON.parse(fs.readFileSync(path.join(home, "moments", made[0], "place.json"))).place === "archive"; } catch { return false; } }, 10));
    check("the other item stays", !fs.existsSync(path.join(home, "moments", made[1], "place.json")));
    check("the window shows the report", await until(() => fs.existsSync(path.join(home, "run/report.png")), 6));
    const menu = async () => { const f = path.join(home, "run/menu.txt"); fs.rmSync(f, { force: true }); await say("menu"); await until(() => fs.existsSync(f), 5); return fs.readFileSync(f, "utf8").split("\n"); };
    const m1 = await menu(), about = m => m.filter(l => /report/i.test(l)).join(" | ");
    check("the menu has one report, the current project's", about(m1) === "Report (1 new)…" && m1.includes("Project: Demo"), about(m1));
    check("the list of projects says what waits in the other", m1.includes("  Demo") && m1.includes("  Shop (1 new)"), m1.filter(l => l.startsWith("  ")).join(" |"));
    await say("use second"); await sleep(0.5); const m2 = await menu();
    check("after a switch it is the other's report", about(m2) === "Report (1 new)…" && m2.includes("Project: Shop") && m2.includes("  Demo (1 new)") && m2.includes("  Shop"), m2.join(" | "));
  },

  /** Straight after installing: there is no project, and the first one takes its place. No browser. */
  async empty() {
    prepare({ addresses: [], projectName: undefined });
    fs.mkdirSync(path.join(home, "report")); for (const f of fs.readdirSync(path.join(tool, "report")).filter(f => /\.(py|md)$/.test(f))) fs.copyFileSync(path.join(tool, "report", f), path.join(home, "report", f));
    fs.copyFileSync(path.join(tool, "settings.default.json"), path.join(home, "report/settings.default.json"));
    startRecorder({ noSound: true, ignoreOtherMicrophones: true, noBadge: true });
    await until(() => fs.existsSync(path.join(home, "run/app.sock")), 5); await sleep(0.5);
    const menu = async () => { const f = path.join(home, "run/menu.txt"); fs.rmSync(f, { force: true }); await say("menu"); await until(() => fs.existsSync(f), 5); return fs.readFileSync(f, "utf8").split("\n"); };
    const m = await menu(); check("the menu says that there is no project and how to add one", m[0].startsWith("No project yet") && m.includes("Project: none yet") && m.includes("  Add a project…") && !m.some(l => l.includes("My app")), m.join(" | "));
    await say("settings"); check("the settings window can be drawn", await until(() => fs.existsSync(path.join(home, "run/settings.png")), 4));
    const draft = path.join(home, "draft"); fs.mkdirSync(draft);
    fs.writeFileSync(path.join(draft, "project.json"), JSON.stringify({ id: "shop", name: "Shop", addresses: [SITE] }));
    for (const f of ["project.md", "README.md"]) fs.writeFileSync(path.join(draft, f), "# Shop\n\n" + "How it works. ".repeat(20));
    execFileSync("/usr/bin/python3", [path.join(home, "report/projects.py"), "add", draft], { env: { ...process.env, SBC_ROOT: home } });
    await say("reload projects"); await sleep(1); const n = await menu();
    check("the first project takes its place and is the current one", n.includes("Project: Shop") && n.filter(l => l.startsWith("  ")).length === 4 && JSON.parse(fs.readFileSync(path.join(home, "settings.json"))).currentProject === "shop", n.join(" | "));
  },

  /** An idea by shortcut with the pen: the strokes must be on the pictures, in the right place, and not in the film. */
  async pen() {
    prepare();
    startRecorder({ sound: makeSound([[2, "Something ordinary."]], 120), ignoreOtherMicrophones: true });
    const w = await startBrowser(); await say("start"); await w.open(`${SITE}/?n=1`);
    await until(() => status().mode === "recording", 10); await sleep(3);
    await say("idea"); await sleep(1); check("an idea is open", status().open === "idea", status().open);
    const last = re => [...log().matchAll(new RegExp(re, "g"))].at(-1);
    await say("drag"); await sleep(0.3); check("the sign can be dragged", last(/sign moved by (-?\d+),(-?\d+)/)?.slice(1).join() === "-120,-60", last(/sign moved.*/)?.[0]);
    await say("draw"); await sleep(0.5); check("with the pen on, the sheet takes the mouse", last(/sheet .*/)?.[0] === "sheet takes the mouse, 2 strokes", last(/sheet .*/)?.[0]);
    if (process.env.SHOT) execFileSync("screencapture", ["-x", process.env.SHOT]);
    await sleep(2); await say("erase"); await sleep(0.5); check("the eraser removes one", last(/sheet .*/)?.[0] === "sheet takes the mouse, 1 strokes", last(/sheet .*/)?.[0]);
    await say("pen off"); await sleep(0.3); check("with the pen off, clicks go to the page and the drawing stays", last(/sheet .*/)?.[0] === "sheet lets clicks through, 1 strokes", last(/sheet .*/)?.[0]);
    await sleep(2); await say("idea"); await until(() => moments().length === 1, 10);
    const m = moments()[0]; check("saved as an idea", m?.moment.kind === "idea");
    const marks = m.notes.filter(n => n.kind === "draw"), gone = m.notes.filter(n => n.kind === "erase")[0], z = m.moment.markedAt;
    check("the notes hold both strokes and the erasing", marks.length === 2 && gone?.id === marks[1].id, JSON.stringify(m.notes.map(n => n.kind)));
    const pics = (...a) => execFileSync(path.join(bin, "SpokenBugCapture"), ["--test", path.join(home, "plan.json"), "--resources", path.join(home, "res"), "--pictures", m.dir, ...a]).toString().trim().split("\n");
    const colour = (file, x, y) => { const [W, H] = execFileSync("ffprobe", ["-v", "error", "-select_streams", "v", "-show_entries", "stream=width,height", "-of", "csv=p=0", file]).toString().split(",").map(Number);
      return [...execFileSync("ffmpeg", ["-v", "error", "-i", file, "-frames:v", "1", "-vf", `crop=2:2:${Math.round(x * W) - 1}:${Math.round(y * H) - 1},scale=1:1:flags=area,format=rgb24`, "-f", "rawvideo", "-"])]; };
    const red = c => c[0] > 180 && c[1] < 90 && c[2] < 90, blue = c => c[2] > 180 && c[0] < 90;
    const all = pics(), both = all.find(f => blue(colour(f, 0.62, 0.6)) && red(colour(f, 0.22, 0.4)));
    check("a picture chosen by itself shows both circles where they were drawn", !!both, all.map(f => path.basename(f) + colour(f, 0.62, 0.6)).join(" "));
    const [late] = pics("--at", String(gone.t - z + 0.5)); check("after the eraser only the red one is left", red(colour(late, 0.22, 0.4)) && !blue(colour(late, 0.62, 0.6)));
    const [early] = pics("--at", String(marks[0].t - z - 0.5)); check("nothing before it was drawn", !red(colour(early, 0.22, 0.4)));
    const film = m.parts.filter(p => p.picture).at(-1); execFileSync("ffmpeg", ["-v", "error", "-y", "-sseof", "-1", "-i", path.join(m.dir, film.file), "-update", "1", path.join(home, "last.png")]);
    check("the film itself is untouched", !red(colour(path.join(home, "last.png"), 0.22, 0.4)));
    if (both) fs.copyFileSync(both, path.join(home, "run/drawn.jpg"));
    await w.quit();
  },

  async voice() {
    prepare();
    const sound = makeSound([[1, "This is some ordinary talk about dinner and the weather that has nothing to do with the app, and the pineapple I cut is not done yet."], [20, "We could also call them back after lunch."],
      [36, "Pineapple note."], [38, "The coverage label is cut off when I open the order overview."], [46, "Pineapple done."], [49, "Pineapple request.", "Daniel"], [51.5, "Please make this table sortable.", "Daniel"], [55, "Pineapple stop.", "Daniel"],
      [58, "Pineapple idea."], [60, "We could plan a whole week at a time."], [64, "Pineapple idea."], [67, "Pineapple done."]], 300);
    startRecorder({ sound, ignoreOtherMicrophones: true });
    const w = await startBrowser();
    await until(() => fs.existsSync(path.join(home, "run/app.sock")), 5); await say("start");
    check("waits while another tab is in front", await ready());
    const p = await w.open(`${SITE}/?n=1&resetToken=verysecret`);
    check("starts when the project's tab opens", await until(() => status().mode === "recording", 5));
    const t0 = parseFloat(log().match(/test sound began ([\d.]+)/)[1]);
    await sleep(t0 + 40 - now());
    await p.click("#b"); await p.fill("#p", "hunter2typed"); await p.click("#i"); await p.keyboard.type("privatename"); await p.click("#e"); await p.click("#r");
    await sleep(t0 + 73 - now());
    const heard = [...log().matchAll(/^([\d.]+) heard/gm)].map(m => +m[1] - t0), said = [36, 46, 49, 55, 58, 64, 67].map(x => x + 0.9);
    check("all phrases heard within 2 s of being said", heard.length === 7 && heard.every((h, i) => h - said[i] < 2), heard.map((h, i) => (h - said[i]).toFixed(1)).join(", "));
    const ms = moments();
    check("a note, a request and one idea, though it named itself twice", ms.map(m => m.moment.kind).join() === "note,request,idea", ms.map(m => m.name).join(" "));
    const m = ms[0];
    check("clip starts 30 s before the phrase", Math.abs(m.moment.markedAt - m.moment.start - 30) < 0.1 && Math.abs(m.moment.markedAt - t0 - 36) < 1, (m.moment.markedAt - t0).toFixed(2));
    const len = m.parts.reduce((a, x) => a + x.end - x.start, 0);
    check("clip has no hole", Math.abs(len - (m.moment.end - m.moment.start)) < 0.3 && m.parts.some(x => x.picture), `${len.toFixed(1)} s of ${(m.moment.end - m.moment.start).toFixed(1)}, ${m.parts.length} parts`);
    check("words are saved", /coverage label/i.test(m.words), m.words.slice(-90));
    const kinds = k => m.notes.filter(n => n.kind === k);
    check("click noted with its label", kinds("click").some(n => n.label === "Show details"));
    check("error noted", kinds("error").some(n => n.text.includes("late boom")));
    check("failed request noted", kinds("request").some(n => n.status === 500 && n.address.includes("id=7")));
    check("nothing typed and no secret in the notes", !/hunter2|privatename|supersecret|verysecret|eyJ|hush|token=abc/.test(m.raw));
    execFileSync("ffmpeg", ["-v", "error", "-y", "-ss", "3", "-i", path.join(m.dir, m.parts.filter(x => x.picture).at(-1).file), "-frames:v", "1", path.join(home, "frame.png")]);
    await w.quit();
  },

  async tabs() {
    prepare({ tailSeconds: 8 });
    const sound = makeSound([[2, "Pineapple bug."], [4, "It broke while loading."], [8, "Pineapple done."], ...Array.from({ length: 12 }, (_, i) => [11 + i * 4, "And I keep talking about something else entirely here."])], 300);
    startRecorder({ sound, ignoreOtherMicrophones: true });
    const w = await startBrowser();
    await until(() => fs.existsSync(path.join(home, "run/app.sock")), 5); await say("start");
    check("waits while another tab is in front", await ready());
    const opened = now();
    const one = await w.open(`${SITE}/?n=1&boom&flash`);
    await sleep(14);
    const m = moments()[0];
    check("moment said while loading is saved from the start of the recording", m && m.moment.markedAt - m.moment.start < 4, m && (m.moment.markedAt - m.moment.start).toFixed(2));
    check("loading error noted", m?.notes.some(n => n.text?.includes("early boom")));
    const fr = m.parts.flatMap(x => frames(path.join(m.dir, x.file), x.start));
    const nav = opened;
    console.log(`INFO  sound began ${(pieces()[0].start - nav).toFixed(2)} s and picture ${(fr[0]?.t - nav).toFixed(2)} s after a fresh page was asked for`);
    check("0.1 s flash is in the pictures (fresh load)", fr.some(isGreen), `${fr.length} frames`);
    await one.goto(`${SITE}/?n=1&flash`); await sleep(3);
    const other = w.first;
    const two = await w.open(`${SITE}/?n=2`); await sleep(2);
    await one.bringToFront(); await sleep(2);
    const three = await w.open(`${SITE}/?n=3`, true); await sleep(3); // second window
    await two.bringToFront(); await sleep(3);
    check("still recording after tab and window switches", status().mode === "recording");
    const pink0 = now(); await other.bringToFront(); await sleep(4);
    check("another tab: sound goes on", status().mode === "recording");
    const pink1 = now(); await two.bringToFront(); await sleep(3);
    await three.close().catch(() => {});
    await other.bringToFront(); const left = now();
    const ended = await until(() => status().mode === "waiting", 15);
    check("recording ends after the tail", ended && Math.abs(ended - 8) < 2, ended?.toFixed(1));
    await sleep(2);
    const ps = pieces(), all = ps.flatMap(p => frames(p.file, p.start));
    check("no gap in the sound", ps.every((p, i) => !i || Math.abs(p.start - ps[i - 1].end) < 0.05), ps.slice(1).map((p, i) => (p.start - ps[i].end).toFixed(3)).join(" "));
    check("the other tab is in no picture", !all.some(isPink), `${all.length} frames`);
    check("no picture while the other tab shows", !all.some(f => f.t > pink0 + 0.2 && f.t < pink1 - 0.05));
    const back = all.find(f => f.t > pink1); check("picture is back within 1 s", back && back.t - pink1 < 1, back && (back.t - pink1).toFixed(2));
    check("0.1 s flash is in the pictures (reload)", all.filter(isGreen).length >= 2, all.filter(isGreen).length);
    await w.quit();
  },

  /** Two projects, one in use: the other's tab is not recorded, and a sign offers to switch. Nothing of one reaches the other. */
  async projects() {
    prepare({ silenceSeconds: 8, tailSeconds: 60 });
    const b = path.join(home, "projects/second"); fs.mkdirSync(b, { recursive: true });
    fs.writeFileSync(path.join(b, "project.json"), JSON.stringify({ id: "second", name: "Shop", addresses: [SECOND] }));
    startRecorder({ sound: makeSound([[4, "Pineapple note."], [6, "The first list is cut off."], [10, "Pineapple done."], [17, "Pineapple note.", "Samantha"], [19, "This must not be kept."], [27, "Pineapple note.", "Samantha"], [29, "The second list has the wrong order.", "Daniel"], [50, "Pineapple note."], [52, "And this button is too small."]], 300), ignoreOtherMicrophones: true });
    const w = await startBrowser();
    await until(() => fs.existsSync(path.join(home, "run/app.sock")), 5); await say("start"); await ready();
    const one = await w.open(`${SITE}/?n=1`); await until(() => status().mode === "recording", 5);
    const t0 = parseFloat(log().match(/test sound began ([\d.]+)/)[1]);
    await sleep(t0 + 14 - now()); check("the note is in the current project", moments().length === 1);
    const change = now(); const two = await w.open(`${SECOND}/list`);
    check("going to the other project stops the recording at once", await until(() => status().mode === "waiting", 4), status().sentence);
    check("the menu says why", status().sentence === "On for Demo. The tab in front belongs to Shop", status().sentence);
    await say("sign"); await sleep(5.5);
    check("nothing said there is kept", moments().length === 1 && moments(b).length === 0 && !fs.readdirSync(path.join(b, "recordings")).length);
    await say("switch"); check("Switch on the sign starts it in the other project", await until(() => status().mode === "recording", 4), status().sentence);
    check("the choice is remembered", await until(() => JSON.parse(fs.readFileSync(path.join(home, "settings.json"))).currentProject === "second", 2));
    check("a note there ends by itself after 8 quiet seconds", await until(() => moments(b).length === 1, t0 + 44 - now()));
    const back = now(); await one.bringToFront(); await sleep(1);
    check("the first tab is not recorded now", await until(() => status().mode === "waiting", 3), status().sentence);
    await say("use "); check("choosing it in the menu switches back", await until(() => status().mode === "recording", 4)); await sleep(t0 + 57 - now()); await say("stop"); await sleep(3);
    const a = moments(), [b1] = moments(b);
    check("each has its own notes", a.length === 2 && moments(b).length === 1 && a.every(m => !m.raw.includes(SECOND)) && !b1.raw.includes(SITE) && b1.raw.includes(SECOND), `${a.length} and ${moments(b).length}`);
    const isBlue = ({ c }) => c[2] > 160 && c[0] < 110 && c[1] < 110;
    const fa = pieces().flatMap(p => frames(p.file, p.start)), fb = pieces(b).flatMap(p => frames(p.file, p.start));
    check("no picture of the second app with the first", fa.length > 5 && !fa.some(isBlue), `${fa.filter(isBlue).length} of ${fa.length}`);
    check("only the second app with the second", fb.length > 2 && fb.every(isBlue), `${fb.filter(isBlue).length} of ${fb.length}`);
    check("no sound of the other project", pieces().every(p => p.end < change + 1.5 || p.start > back - 0.1) && pieces(b).every(p => p.start > change && p.end < back + 1.5));
    await w.quit();
  },

  /** Adding and removing a project while the recorder runs: the add-on must take the new address up by itself. */
  async add() {
    prepare();
    fs.mkdirSync(path.join(home, "report")); for (const f of fs.readdirSync(path.join(tool, "report")).filter(f => /\.(py|md)$/.test(f))) fs.copyFileSync(path.join(tool, "report", f), path.join(home, "report", f));
    fs.copyFileSync(path.join(tool, "settings.default.json"), path.join(home, "report/settings.default.json"));
    startRecorder({ sound: makeSound([[2, "Something ordinary."]], 90), ignoreOtherMicrophones: true, noBadge: true });
    const w = await startBrowser(); await say("start"); await ready();
    const x = await w.open("chrome://extensions"); await sleep(1.5);   // without Developer mode Chrome drops an unpacked add-on that reloads
    await x.cmd("Runtime.evaluate", { expression: "chrome.developerPrivate.updateProfileConfiguration({inDeveloperMode:true})", awaitPromise: true }); await x.close(); await w.first.bringToFront(); await sleep(1);
    check("the new address is not recorded yet", status().mode === "waiting", status().mode);
    const draft = path.join(home, "draft"), b = path.join(home, "projects/second"); fs.mkdirSync(draft);
    fs.writeFileSync(path.join(draft, "project.json"), JSON.stringify({ id: "second", name: "Shop", addresses: [OTHER] }));
    for (const f of ["project.md", "README.md"]) fs.writeFileSync(path.join(draft, f), "# Shop\n\n" + "How it works. ".repeat(20));
    execFileSync("/usr/bin/python3", [path.join(home, "report/projects.py"), "add", draft], { env: { ...process.env, SBC_ROOT: home } });
    await say("reload projects"); await say("use second");
    check("without a restart the open tab of the new project is recorded, in its folder", await until(() => status().mode === "recording", 45) && await until(() => fs.readdirSync(path.join(b, "recordings")).length > 0, 5), log().split("\n").slice(-8).join(" | "));
    await w.open(`${OTHER}/?n=1`); await sleep(4); await say("settings"); await say("project second"); await sleep(2);
    await say("remove second"); await sleep(1);
    check("removing it goes back to the first project and stops recording there", await until(() => status().mode === "waiting" && /Demo/.test(status().sentence), 6), status().sentence);
    check("it is kept, marked as removed", JSON.parse(fs.readFileSync(path.join(b, "project.json"))).removed > 0);
    const notes = fs.readdirSync(path.join(b, "recordings")).filter(n => n.endsWith("notes.jsonl")).map(n => fs.readFileSync(path.join(b, "recordings", n), "utf8")).join("");
    check("its notes arrived", notes.includes(OTHER + "/?n=1"), notes.slice(0, 200));
    check("nothing went to the first project", !fs.readdirSync(path.join(home, "recordings")).length);
    check("the project window can be drawn", await until(() => fs.existsSync(path.join(home, "run/project.png")), 3));
    await say("quit"); await w.quit();
  },

  async pause() {
    prepare({ tailSeconds: 8 });
    fs.symlinkSync(process.env.SBC_VENV ?? path.join(os.homedir(), ".pineapple-bug-capture/venv"), path.join(home, "venv"));
    const sound = makeSound([[3, "Something ordinary first."], [30, "Pineapple request."], [32, "I would like a darker outline here."], [36, "Pineapple done."]], 300);
    startRecorder({ sound, deafTo: ["request", "done"] });
    const w = await startBrowser();
    await until(() => fs.existsSync(path.join(home, "run/app.sock")), 5); await say("start");
    check("waits while another tab is in front", await ready());
    // files that are 25 h and 23 h old
    const old = String(Math.round((now() - 25 * 3600) * 1000)), young = String(Math.round((now() - 23 * 3600) * 1000));
    await w.open(`${SITE}/?n=1`);
    check("records", await until(() => status().mode === "recording", 5));
    await sleep(3); await say("bug"); await sleep(0.3);
    check("shortcut opens a moment", status().open === "bug");
    await sleep(2);
    const mic = spawn("ffmpeg", ["-v", "error", "-f", "avfoundation", "-i", ":MacBook Pro Microphone", "-t", "9", "-f", "null", "-"]);
    const paused = await until(() => status().mode === "paused", 8);
    check("pauses within 5 s when another app uses the microphone", paused && paused < 5, `${paused?.toFixed(1)} s, ${status().sentence}`);
    await say("bug"); await sleep(0.2);
    check("shortcut records nothing while paused", status().open === "");
    await new Promise(r => mic.on("exit", r));
    const back = await until(() => status().mode === "recording", 12);
    check("resumes within 10 s", back && back < 10, `${back?.toFixed(1)} s`);
    check("the open moment was saved at the pause", moments().length === 1 && moments()[0].moment.kind === "bug", moments()[0]?.moment.how);
    await sleep(8);
    const before = now(); process.kill(status().pid, "SIGKILL"); await sleep(1);
    startRecorder({ sound, deafTo: ["request", "done"] });
    const again = await until(() => now() - before > 1.5 && status().t > before && status().mode === "recording", 15);
    check("carries on by itself after a crash", again, `${again?.toFixed(1)} s`);
    const broken = fs.readdirSync(path.join(home, "recordings")).filter(n => n.endsWith(".mov") && n > young && !fs.existsSync(path.join(home, "recordings", n.replace(".mov", ".json")))).sort()[0];
    let saved = 0; try { saved = +execFileSync("ffprobe", ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path.join(home, "recordings", broken)]).toString(); } catch {}
    check("the piece cut off by the crash still plays", saved > 1, `${saved.toFixed(1)} s kept, ${((before - parseInt(broken) / 1000) - saved).toFixed(1)} s lost`);
    // the sound file starts over in the new process: "Pineapple request" comes 30 s after this start
    const t0 = parseFloat([...log().matchAll(/test sound began ([\d.]+)/g)].at(-1)[1]);
    await sleep(t0 + 40 - now());
    check("the live check was made to miss the request", moments().length === 1);
    await say("stop"); await sleep(4);
    const done = await until(() => !status().checking && log().includes("end-of-day check found"), 90, 0.5);
    const late = moments().find(m => m.moment.how === "found later");
    check("the end-of-day check finds the missed request", late?.moment.kind === "request", `${done?.toFixed(0)} s; ${late?.words}`);
    for (const n of [old, young]) for (const e of [".mov", ".notes.jsonl"]) fs.writeFileSync(path.join(home, "recordings", n + e), "x");
    execFileSync(path.join(bin, "SpokenBugCapture"), ["--test", path.join(home, "plan.json"), "--resources", path.join(home, "res"), "--cleanup"]);
    const after = fs.readdirSync(path.join(home, "recordings"));
    check("the hourly job deletes 25 h old files and keeps 23 h old ones", !after.some(n => n.startsWith(old)) && after.filter(n => n.startsWith(young)).length === 2);
    check("moments are kept", moments().length === 2);
    await w.quit();
  },

  /** Long measurement: node e2e.mjs soak --minutes 60. Half on a very wide window, half at laptop size, both almost off-screen. */
  async soak() {
    const minutes = +(arg("--minutes") ?? 60);
    prepare();
    const talk = ["I am looking at the orders and comparing the two lists.", "The numbers in this table look about right to me.", "Let me open the next page and check the delivery times.", "We should remember to call them back tomorrow morning."];
    const lines = []; for (let t = 5; t < 580; t += 15) lines.push([t, talk[(t / 5) % 4 | 0]]);
    lines.push([100.5, "Pineapple bug."], [116, "Pineapple done."]);
    startRecorder({ sound: makeSound(lines.filter(l => l[0] !== 95 && l[0] !== 110), 600), ignoreOtherMicrophones: true });
    const w = await startBrowser("1728,1080");
    const p = await w.open(`${SITE}/?n=1&busy`), q = await w.open(`${SITE}/?n=2&busy`);
    const place = async (width, height) => { const { windowId } = await p.cmd("Browser.getWindowForTarget"); await p.cmd("Browser.setWindowBounds", { windowId, bounds: { left: +(arg("--left") ?? 3380), top: 200, width, height } }); };
    await until(() => fs.existsSync(path.join(home, "run/app.sock")), 5);
    const measure = (m, name) => new Promise(r => spawn("/usr/bin/python3", [path.join(tool, "measure.py"), String(m), "--home", home, "--json", path.join(home, name)], { stdio: "ignore" }).on("exit", r));
    await measure(Math.min(1, minutes / 10), "idle.json");
    await say("start");
    for (const [i, [width, height]] of [[3440, 1400], [1728, 1080]].entries()) {
      await place(width, height); await until(() => status().mode === "recording", 10); await sleep(5);
      let on = true; const m = measure(minutes / 2, `size-${width}.json`).then(() => (on = false));
      for (let k = 0; on; k++) { await sleep(20); if (!on) break; await (k % 2 ? p : q).bringToFront().catch(() => {}); if (k % 3 === 0) await (k % 2 ? p : q).goto(`${SITE}/?n=${k}&busy`).catch(() => {}); }
      await m;
      console.log(`${width}x${height}`, fs.readFileSync(path.join(home, `size-${width}.json`), "utf8"));
    }
    console.log("before start", fs.readFileSync(path.join(home, "idle.json"), "utf8"));
    const ps = pieces(); const gaps = ps.slice(1).map((x, i) => x.start - ps[i].end).filter(g => Math.abs(g) > 0.05);
    check("no gap in the sound", gaps.length === 0, gaps.map(g => g.toFixed(2)).join(" "));
    const n = Math.round((now() - ps[0].start) / 600 - 0.2), ms = moments();
    check("a moment every ten minutes", ms.length >= n && ms.every(m => m.moment.kind === "bug" && m.moment.end - m.moment.markedAt < 25), `${ms.length} of ${n}`);
    await w.quit();
  },
};

try { await scenarios[scenario](); } catch (e) { check("scenario ran to its end", false, e.stack); }
try { await say("quit"); } catch {}
await sleep(1.5); app?.kill();
try { execFileSync("pkill", ["-f", `user-data-dir=${path.join(home, "profile")}`]); } catch {}
servers.forEach(s => s.close());
console.log(`${results.filter(Boolean).length}/${results.length} passed`);
process.exit(results.every(Boolean) ? 0 : 1);
