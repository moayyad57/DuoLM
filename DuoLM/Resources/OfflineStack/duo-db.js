/* DuoLM Offline Storage v2 — DuoDB.collection + native ARM64 SQLite3 + new DuoDB('x.db') compatibility */
(function () {
  const PREFIX = "duodb_";

  function collection(name) {
    const key = PREFIX + name;
    const load = () => {
      try { return JSON.parse(localStorage.getItem(key) || "[]"); }
      catch { return []; }
    };
    const save = (rows) => localStorage.setItem(key, JSON.stringify(rows));
    return {
      list: () => load(),
      get: (id) => load().find(r => r.id === id) || null,
      add: (item) => {
        const rows = load();
        const rec = { id: item.id || (Date.now().toString(36) + Math.random().toString(36).slice(2, 6)), createdAt: new Date().toISOString(), ...item };
        rows.unshift(rec); save(rows); return rec;
      },
      update: (id, patch) => {
        const rows = load().map(r => r.id === id ? { ...r, ...patch } : r);
        save(rows); return rows.find(r => r.id === id) || null;
      },
      remove: (id) => save(load().filter(r => r.id !== id)),
      clear: () => save([]),
      where: (fn) => load().filter(fn),
      exportJSON: () => JSON.stringify(load(), null, 2),
      exportCSV: () => {
        const rows = load(); if (!rows.length) return "";
        const cols = Object.keys(rows[0]);
        return [cols.join(","), ...rows.map(r => cols.map(c => JSON.stringify(r[c] ?? "")).join(","))].join("\n");
      }
    };
  }

  // Native ARM64 SQLite3 bridge
  const pending = new Map();
  let seq = 1;
  window.__duoSQLResolve = function (id, ok, payload) {
    const p = pending.get(id); if (!p) return;
    pending.delete(id);
    if (ok) p.resolve(payload); else p.reject(new Error(payload));
  };

  function sql(queryText) {
    return new Promise((resolve, reject) => {
      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.duoSQL) {
        const id = seq++;
        pending.set(id, { resolve, reject });
        window.webkit.messageHandlers.duoSQL.postMessage({ id, sql: String(queryText) });
      } else {
        reject(new Error("Native SQLite bridge unavailable (using localStorage in LAN browser)."));
      }
    });
  }

  // Compatibility constructor so small LLMs writing `const db = new DuoDB('app.db')` still work!
  function DuoDB(dbName) {
    this.name = dbName || "app.sqlite";
    this.runAsync = (q) => sql(q);
    this.exec = (q) => sql(q);
    this.query = (q) => sql(q);
    this.allAsync = (q) => sql(q);
    this.collection = collection;
  }
  DuoDB.collection = collection;

  window.DuoDB = DuoDB;
  window.DuoSQL = {
    query: sql,
    exec: sql,
    isNativeAvailable: () => !!(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.duoSQL)
  };
})();
