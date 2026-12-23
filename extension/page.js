// Runs inside the page, before the app's own code, only to hear errors. Passes them to notes.js.
(() => {
  const words = v => {
    try {
      if (v instanceof Error) return v.stack || `${v.name}: ${v.message}`;
      return typeof v === "string" ? v : typeof v === "object" && v !== null ? Object.prototype.toString.call(v) : String(v);
    } catch {
      return "?";
    }
  };
  const tell = (how, text) => document.dispatchEvent(new CustomEvent("sbc-error", { detail: JSON.stringify({ how, text: text.slice(0, 2000), t: Date.now() / 1000 }) }));
  addEventListener("error", e => (e instanceof ErrorEvent ? tell("error", words(e.error ?? e.message)) : tell("file", `did not load: ${e.target?.src || e.target?.href || "?"}`)), true);
  addEventListener("unhandledrejection", e => tell("promise", words(e.reason)));
  const original = console.error;
  console.error = function (...a) {
    try {
      tell("console", a.map(words).join(" "));
    } catch {
      /* never disturb the page */
    }
    return original.apply(this, a);
  };
})();
