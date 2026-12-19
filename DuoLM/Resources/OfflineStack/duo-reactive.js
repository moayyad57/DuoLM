/* DuoLM Offline Reactive Runtime (Svelte-style state + Next.js-style router + lightweight TS stripper) */
(function () {
  function state(initial, onChange) {
    const notify = () => { if (typeof onChange === "function") onChange(proxy); };
    const proxy = new Proxy(initial, {
      set(target, prop, val) { target[prop] = val; notify(); return true; }
    });
    return proxy;
  }

  function toast(message, ms = 2200) {
    document.querySelectorAll(".duo-toast").forEach(n => n.remove());
    const t = document.createElement("div");
    t.className = "duo-toast";
    t.textContent = message;
    document.body.appendChild(t);
    setTimeout(() => t.remove(), ms);
  }

  function modal({ title, bodyHTML, actions = [] }) {
    const bg = document.createElement("div");
    bg.className = "duo-modal-bg";
    const box = document.createElement("div");
    box.className = "duo-modal";
    box.innerHTML = `<div class="duo-between duo-mb"><strong>${title}</strong><button class="duo-btn icon ghost" data-close>✕</button></div><div>${bodyHTML}</div><div class="duo-row duo-mt" style="justify-content:flex-end" data-actions></div>`;
    bg.appendChild(box);
    const close = () => bg.remove();
    bg.addEventListener("click", (e) => { if (e.target === bg) close(); });
    box.querySelector("[data-close]").onclick = close;
    const act = box.querySelector("[data-actions]");
    actions.forEach(a => {
      const btn = document.createElement("button");
      btn.className = "duo-btn " + (a.variant || "");
      btn.textContent = a.label;
      btn.onclick = () => { if (!a.onClick || a.onClick() !== false) close(); };
      act.appendChild(btn);
    });
    document.body.appendChild(bg);
    if (window.DuoIcons) window.DuoIcons.hydrate(box);
    return { el: box, close };
  }

  function router(routes, outletSelector) {
    const render = () => {
      const outlet = document.querySelector(outletSelector); if (!outlet) return;
      const hash = location.hash.replace(/^#/, "") || "/";
      const fn = routes[hash] || routes["/"] || (() => "");
      outlet.innerHTML = fn(hash);
      if (window.DuoIcons) window.DuoIcons.hydrate(outlet);
      document.querySelectorAll("[data-route]").forEach(b => b.classList.toggle("active", b.getAttribute("data-route") === hash));
    };
    window.addEventListener("hashchange", render);
    render();
    return { go: (path) => { location.hash = path; render(); }, render };
  }

  // Lightweight offline TypeScript-syntax stripper for <script type="text/duots">
  function stripTS(code) {
    return code
      .replace(/^\s*(export\s+)?interface\s+\w+[^{]*\{[\s\S]*?\}/gm, "")
      .replace(/^\s*(export\s+)?type\s+\w+\s*=[^;]+;/gm, "")
      .replace(/\s+as\s+[A-Za-z_][\w<>\[\]|& ]*/g, "")
      .replace(/(\b(?:const|let|var)\s+\w+)\s*:\s*[A-Za-z_][\w<>\[\]|& ?]*(?=\s*=)/g, "$1")
      .replace(/(\b(?:function\s+\w+|\))\s*):\s*[A-Za-z_][\w<>\[\]|& ?]*(?=\s*\{)/g, "$1")
      .replace(/(\(\s*[^)]*?\))\s*:\s*[A-Za-z_][\w<>\[\]|& ?]*(?=\s*=>)/g, "$1")
      .replace(/([,(]\s*\w+)\??\s*:\s*[A-Za-z_][\w<>\[\]|& ?]*(?=[,)=])/g, "$1");
  }

  function runTSScripts() {
    document.querySelectorAll('script[type="text/duots"]').forEach(s => {
      const js = stripTS(s.textContent || "");
      const run = document.createElement("script");
      run.textContent = js;
      document.body.appendChild(run);
    });
  }

  function toggleTheme() {
    document.documentElement.classList.toggle("light");
  }

  window.DuoApp = { state, toast, modal, router, toggleTheme };
  window.DuoTS = { strip: stripTS, runAll: runTSScripts };
  document.addEventListener("DOMContentLoaded", () => runTSScripts());
})();
