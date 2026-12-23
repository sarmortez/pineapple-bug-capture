// Tells the recorder which Chrome window shows a tab of a project, and passes on the notes.
// Chrome only shows this add-on the addresses of those tabs; every other tab has no address here.
import { ADDRESSES, BUILD } from "./config.js";

const HOST = "io.github.sarmortez.pineapplebugcapture";
let port = null;
let recording = false;

const isOurs = url => !!url && ADDRESSES.some(a => url === a || url.startsWith(a + "/"));
const urlOf = tab => tab?.pendingUrl || tab?.url || "";
const post = m => {
  try {
    port?.postMessage(m);
  } catch {
    port = null;
  }
};

function connect() {
  if (port) return;
  port = chrome.runtime.connectNative(HOST);
  port.onDisconnect.addListener(() => {
    void chrome.runtime.lastError;
    port = null;
    setRecording(false);
  });
  port.onMessage.addListener(m => {
    if (m.type === "connected") {
      post({ type: "hello", build: BUILD });
      last = ""; // a restarted recorder knows nothing yet
      sendState();
    } else if (m.type === "recording") setRecording(m.on);
    else if (m.type === "reload") chrome.runtime.reload();
  });
}

async function setRecording(on) {
  if (on === recording) return;
  recording = on;
  for (const t of await chrome.tabs.query({}))
    if (isOurs(t.url)) chrome.tabs.sendMessage(t.id, { type: "recording", on }).catch(() => {});
  if (on)
    for (const w of await chrome.windows.getAll({ populate: true })) {
      const t = w.tabs?.find(x => x.active);
      if (isOurs(urlOf(t))) note({ kind: "address", how: "open", url: urlOf(t), title: t.title }, t.id);
    }
}

const note = (n, tab) => recording && post({ type: "note", t: Date.now() / 1000, page: n.url, ...n, tab });

let last = "";
async function sendState() {
  const all = await chrome.windows.getAll({ populate: true });
  const focused = all.find(w => w.focused && w.type !== "devtools");
  const current = focused ?? (await chrome.windows.getLastFocused().catch(() => null));
  const m = {
    type: "state",
    focused: !!focused,
    current: current?.id ?? null,
    windows: all
      .filter(w => w.state !== "minimized")
      .map(w => {
        const t = w.tabs?.find(x => x.active);
        return { id: w.id, left: w.left, top: w.top, width: w.width, height: w.height, tab: t?.id, url: isOurs(urlOf(t)) ? urlOf(t) : "" };
      }),
  };
  const text = JSON.stringify(m);
  if (text === last && port) return;
  last = text;
  post(m);
}

const changed = () => {
  connect();
  sendState();
};

chrome.tabs.onActivated.addListener(async ({ tabId }) => {
  changed();
  const t = await chrome.tabs.get(tabId).catch(() => null);
  if (isOurs(urlOf(t))) note({ kind: "address", how: "tab in front", url: urlOf(t), title: t.title }, tabId);
});
chrome.tabs.onUpdated.addListener((id, change, tab) => {
  const url = urlOf(tab);
  if (change.status === "loading" && isOurs(url) && tab.active) {
    changed();
    post({ type: "load", window: tab.windowId, tab: id, url });
  } else if (change.url !== undefined || change.status) changed();
  if (change.url && isOurs(change.url)) note({ kind: "address", how: "moved", url: change.url, title: tab.title }, id);
});
chrome.tabs.onRemoved.addListener(changed);
chrome.tabs.onAttached.addListener(changed);
chrome.windows.onFocusChanged.addListener(changed);
chrome.windows.onRemoved.addListener(changed);
chrome.windows.onBoundsChanged.addListener(changed);
chrome.runtime.onStartup.addListener(changed);
chrome.runtime.onInstalled.addListener(changed);
chrome.alarms.create("connect", { periodInMinutes: 0.5 });
chrome.alarms.onAlarm.addListener(connect);

chrome.runtime.onMessage.addListener((m, sender, reply) => {
  if (!sender.tab || !isOurs(sender.url)) return;
  if (m.type === "ask") reply({ on: recording });
  else if (m.type === "notes" && recording) for (const n of m.notes) post({ type: "note", ...n, page: sender.url, tab: sender.tab.id });
});

connect();
