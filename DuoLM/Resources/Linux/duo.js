"use strict";
// Glue between the app (Swift), the terminal (xterm.js) and the emulated PC (v86).
(function () {
  const post = (m) => window.webkit.messageHandlers.duo.postMessage(m);

  function toBase64(bytes) {
    let s = "";
    for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
    return btoa(s);
  }
  function fromBase64(text) {
    const s = atob(text), out = new Uint8Array(s.length);
    for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
    return out;
  }

  // v86 speaks the Wisp protocol over a WebSocket. This stand-in hands the same frames to Swift directly,
  // so no port is opened that another app on the phone could use as a proxy.
  let link = null;
  class BridgeSocket {
    constructor() {
      this.readyState = 1; link = this;
      setTimeout(() => this.onmessage && this.onmessage({ data: new Uint8Array([3, 0, 0, 0, 0, 128, 0, 0, 0]).buffer }), 0);
    }
    send(data) { post({ t: "wisp", data: toBase64(new Uint8Array(data.buffer || data, data.byteOffset || 0, data.byteLength)) }); }
    close() { this.readyState = 3; }
  }
  window.WebSocket = BridgeSocket;

  const term = new Terminal({
    fontFamily: "ui-monospace, Menlo, monospace", fontSize: 13, cursorBlink: true, scrollback: 4000,
    theme: {
      background: "#000000", foreground: "#EDEDEE", cursor: "#E5202B", cursorAccent: "#000000",
      selectionBackground: "#4A4A4F", black: "#1A1A1C", red: "#FF5A5F", green: "#C9C9CE", yellow: "#FFFFFF",
      blue: "#A0A0A6", magenta: "#FF8A8E", cyan: "#D6D6DA", white: "#EDEDEE", brightBlack: "#77777D",
      brightRed: "#FF7A7E", brightGreen: "#E4E4E7", brightYellow: "#FFFFFF", brightBlue: "#C0C0C5",
      brightMagenta: "#FFB0B2", brightCyan: "#F0F0F2", brightWhite: "#FFFFFF"
    }
  });
  const fit = new FitAddon.FitAddon();
  term.loadAddon(fit);
  term.open(document.getElementById("term"));

  let vm = null, agentLine = "", ready = false, paused = false;
  const queue = [];
  const jobMeta = new Map();

  function resize() {
    fit.fit();
    if (ready && !paused) runInternal("winsize", "stty -F /dev/ttyS0 rows " + term.rows + " cols " + term.cols, 10);
  }
  let resizeTimer = 0;
  new ResizeObserver(() => { clearTimeout(resizeTimer); resizeTimer = setTimeout(resize, 250); }).observe(document.body);

  async function sendFile(name, kind) {
    const bytes = await vm.read_file("/" + name);
    const step = 3 * 1024 * 1024, parts = Math.max(1, Math.ceil(bytes.length / step));
    for (let i = 0; i < parts; i++) {
      post({ t: "file", kind, name, part: i, parts, data: toBase64(bytes.subarray(i * step, (i + 1) * step)) });
    }
  }

  function echoToTerminal(text) {
    term.write(text.replace(/\r?\n/g, "\r\n"));
  }

  async function agentSays(line) {
    const [verb, a, b] = line.trim().split(" ");
    if (verb === "READY") {
      ready = true; post({ t: "ready" }); resize();
      for (const [id, limit] of queue.splice(0)) sendLine("RUN " + id + " " + limit);
    } else if (verb === "DONE") {
      if (a === "winsize") return;
      let out = new Uint8Array(0);
      try { out = await vm.read_file("/job-" + a + ".out"); } catch (e) { /* the job printed nothing */ }
      const rc = parseInt(b, 10);
      const meta = jobMeta.get(a);
      jobMeta.delete(a);
      const outText = new TextDecoder().decode(out);
      if (meta && !meta.silent) {
        const secs = ((Date.now() - meta.t0) / 1000).toFixed(1);
        const color = rc === 0 ? "\x1b[32m" : "\x1b[31m";
        if (outText.trim().length > 0) {
          echoToTerminal(outText.slice(0, 4000) + (outText.endsWith("\n") ? "" : "\n"));
        }
        echoToTerminal(`${color}[exit ${rc} • ${secs}s]\x1b[0m\r\n`);
      }
      post({ t: "job", id: a, rc, out: toBase64(out) });
    } else if (verb === "SAVED") {
      try { await sendFile(a, "state"); } catch (e) { post({ t: "log", text: "save: " + e }); }
    } else if (verb === "SHARE") {
      try { await sendFile(a, "share"); } catch (e) { post({ t: "log", text: "share: " + e }); }
    }
  }
  function sendLine(line) { vm.serial_send_bytes(1, new TextEncoder().encode(line + "\n")); }

  function runInternal(id, script, limit) {
    vm.create_file("/job-" + id + ".sh", new TextEncoder().encode(script)).then(() => {
      if (ready) sendLine("RUN " + id + " " + limit); else queue.push([id, limit]);
    });
  }

  function run(id, script, limit) {
    const firstLine = (script || "").trim().split("\n")[0].slice(0, 140);
    const silent = script.startsWith("mkdir -p ") && script.includes("/mnt/phone/put-");
    jobMeta.set(id, { t0: Date.now(), silent });
    if (!silent && firstLine) {
      echoToTerminal(`\r\n\x1b[36m[agent $]\x1b[0m ${firstLine}${script.includes("\n") ? " …" : ""}\r\n`);
    }
    runInternal(id, script, limit);
  }

  window.Duo = {
    async start(memoryMB) {
      fit.fit();
      term.write("\x1b[90mDuoLM Linux (Alpine 3.22 • Python 3.12 • Flask • SQLite • jq • Bash) ...\x1b[0m\r\n");
      vm = new V86({
        wasm_path: "v86.wasm", bios: { url: "seabios.bin" }, vga_bios: { url: "vgabios.bin" },
        bzimage: { url: "kernel.bin" }, initrd: { url: "initrd.bin" },
        cmdline: "console=ttyS0 quiet loglevel=3 tsc=reliable random.trust_cpu=on rdinit=/init",
        memory_size: memoryMB * 1024 * 1024, vga_memory_size: 2 * 1024 * 1024,
        filesystem: {}, uart1: true, disable_keyboard: true, disable_mouse: true, disable_speaker: true,
        net_device: { type: "virtio", relay_url: "wisp://bridge" }, autostart: false
      });
      const decoder = [];
      let flush = 0;
      vm.add_listener("serial0-output-byte", (b) => {
        decoder.push(b);
        if (!flush) flush = setTimeout(() => { flush = 0; term.write(new Uint8Array(decoder.splice(0))); }, 8);
      });
      vm.add_listener("serial1-output-byte", (b) => {
        if (b === 10) { const l = agentLine; agentLine = ""; agentSays(l); } else if (b !== 13) agentLine += String.fromCharCode(b);
      });
      vm.add_listener("emulator-loaded", async () => {
        try {
          const saved = await fetch("state.tar.gz");
          if (saved.ok) await vm.create_file("/state.tar.gz", new Uint8Array(await saved.arrayBuffer()));
        } catch (e) { /* first start: nothing saved yet */ }
        paused = false;
        vm.run();
      });
      term.onData((d) => {
        if (paused) window.Duo.resume();
        vm.serial_send_bytes(0, new TextEncoder().encode(d));
      });
    },
    run(id, scriptBase64, limit) {
      if (paused) window.Duo.resume();
      run(id, new TextDecoder().decode(fromBase64(scriptBase64)), limit);
    },
    async pause() {
      if (!vm || paused) return;
      paused = true;
      await vm.stop();
      post({ t: "paused", on: true });
    },
    async resume() {
      if (!vm || !paused) return;
      paused = false;
      await vm.run();
      post({ t: "paused", on: false });
    },
    put(name, base64) {
      if (paused) window.Duo.resume();
      return vm.create_file("/" + name, fromBase64(base64));
    },
    wisp(base64) { if (link && link.onmessage) link.onmessage({ data: fromBase64(base64).buffer }); },
    type(text) {
      if (paused) window.Duo.resume();
      vm && vm.serial_send_bytes(0, new TextEncoder().encode(text));
      term.focus();
    },
    blur() { term.blur(); },
    fontSize(n) { term.options.fontSize = n; resize(); },
    log(text) { echoToTerminal(text + "\n"); },
    get isReady() { return ready; },
    get isPaused() { return paused; }
  };
  post({ t: "page" });
})();
