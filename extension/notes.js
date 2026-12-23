// Notes clicks, errors and failed requests of a project's page while the recorder records.
// Never notes anything typed, and never request contents, headers or cookies.
(() => {
  let on = false;
  let early = []; // the first seconds of a load, kept only if recording starts in time
  let out = [];
  let timer = null;
  const began = Date.now();

  const send = () => {
    timer = null;
    if (!out.length) return;
    try {
      chrome.runtime.sendMessage({ type: "notes", notes: out }).catch(() => {});
    } catch {
      /* the add-on was updated; this page keeps working without notes */
    }
    out = [];
  };
  const note = n => {
    n.t ??= Date.now() / 1000;
    if (on) {
      if (out.length < 200) out.push(n);
      timer ??= setTimeout(send, 500);
    } else if (Date.now() - began < 5000 && early.length < 200) early.push(n);
  };
  const set = v => {
    if (v && !on) {
      out.push(...early);
      if (early.length) timer ??= setTimeout(send, 0);
    }
    on = v;
    if (v) early = [];
    if (v) build();
  };

  let told = false;
  const build = () => {
    const s = document.querySelector('script[type="module"][src]');
    if (s && !told) {
      told = true;
      note({ kind: "build", app: s.src });
    }
  };

  document.addEventListener("sbc-error", e => {
    try {
      const { how, text, t } = JSON.parse(e.detail);
      note({ kind: "error", how, text, t });
    } catch {
      /* not ours */
    }
  });

  const typed = "input, textarea, select, [contenteditable]";
  const short = s => (s || "").replace(/\s+/g, " ").trim().slice(0, 80);
  const label = el => {
    const field = el.closest(typed);
    if (field) return short(field.getAttribute("aria-label") || field.labels?.[0]?.innerText || field.name || field.placeholder || field.id);
    const it = el.closest("button, a, [role], label, summary, [data-testid]") || el;
    if (it.querySelector(typed)) return short(it.getAttribute("aria-label") || it.getAttribute("data-testid"));
    return short(it.getAttribute("aria-label") || it.innerText || it.getAttribute("title") || it.getAttribute("data-testid"));
  };
  addEventListener(
    "click",
    e => {
      if (!e.isTrusted || !(e.target instanceof Element)) return;
      const it = e.target.closest("button, a, [role], input, textarea, select, label") || e.target;
      note({ kind: "click", label: label(e.target), role: it.getAttribute("role") || it.tagName.toLowerCase() });
    },
    true
  );

  try {
    new PerformanceObserver(l => {
      for (const r of l.getEntries()) {
        const call = r.initiatorType === "fetch" || r.initiatorType === "xmlhttprequest";
        if (r.responseStatus >= 400 || (call && r.responseStatus === 0 && r.decodedBodySize === 0))
          note({ kind: "request", address: r.name, status: r.responseStatus, t: (performance.timeOrigin + r.responseEnd) / 1000 });
      }
    }).observe({ type: "resource", buffered: true });
  } catch {
    /* no request notes */
  }

  chrome.runtime.onMessage.addListener(m => m.type === "recording" && set(m.on));
  chrome.runtime.sendMessage({ type: "ask" }).then(r => r && set(r.on)).catch(() => {});
  addEventListener("DOMContentLoaded", () => on && build());
  addEventListener("pagehide", send);
})();
