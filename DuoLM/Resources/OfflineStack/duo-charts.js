/* DuoLM Offline Charts & Graphics Engine v2 — Animated SVG + Canvas, zero CDN */
(function () {
  const PALETTE = ["#30d158", "#f0353f", "#0a84ff", "#ff9f0a", "#bf5af2", "#64d2ff"];

  function el(target) {
    return typeof target === "string" ? document.querySelector(target) : target;
  }

  function bar(target, data, opts = {}) {
    const host = el(target); if (!host) return;
    const W = opts.width || Math.max(host.clientWidth || 320, 260);
    const H = opts.height || 190;
    const pad = { t: 18, r: 16, b: 30, l: 38 };
    const max = Math.max(...data.map(d => Number(d.value) || 0), 1);
    const iw = W - pad.l - pad.r, ih = H - pad.t - pad.b;
    const bw = Math.max(8, (iw / Math.max(data.length, 1)) * 0.6);
    const step = iw / Math.max(data.length, 1);
    const color = opts.color || PALETTE[0];
    let bars = "";
    data.forEach((d, i) => {
      const val = Number(d.value) || 0;
      const h = (val / max) * ih;
      const x = pad.l + i * step + (step - bw) / 2;
      const y = pad.t + ih - h;
      const c = d.color || color;
      bars += `<rect class="duo-bar-anim" style="animation-delay:${i * 55}ms" x="${x}" y="${y}" width="${bw}" height="${Math.max(h, 2)}" rx="5" fill="${c}" opacity="0.93"><title>${d.label}: ${val}</title></rect>`;
      bars += `<text x="${x + bw / 2}" y="${H - 10}" text-anchor="middle" fill="#9898a6" font-size="10">${d.label}</text>`;
      if (opts.showValues !== false) {
        bars += `<text x="${x + bw / 2}" y="${y - 5}" text-anchor="middle" fill="currentColor" font-size="10" font-weight="700">${val}</text>`;
      }
    });
    const grid = [0, 0.5, 1].map(f => {
      const y = pad.t + ih * (1 - f);
      return `<line x1="${pad.l}" y1="${y}" x2="${W - pad.r}" y2="${y}" stroke="rgba(255,255,255,0.08)" stroke-dasharray="3 3"/>
              <text x="${pad.l - 6}" y="${y + 3}" text-anchor="end" fill="#9898a6" font-size="9">${Math.round(max * f)}</text>`;
    }).join("");
    host.innerHTML = `<svg viewBox="0 0 ${W} ${H}" width="100%" height="${H}" style="overflow:visible;direction:ltr">${grid}${bars}</svg>`;
  }

  function line(target, data, opts = {}) {
    const host = el(target); if (!host || !data.length) return;
    const W = opts.width || Math.max(host.clientWidth || 320, 260);
    const H = opts.height || 190;
    const pad = { t: 18, r: 16, b: 30, l: 38 };
    const vals = data.map(d => Number(d.value) || 0);
    const max = Math.max(...vals, 1);
    const min = Math.min(...vals, 0);
    const span = Math.max(max - min, 1);
    const iw = W - pad.l - pad.r, ih = H - pad.t - pad.b;
    const color = opts.color || PALETTE[2];
    const gid = "grad_" + Math.random().toString(36).slice(2, 8);
    const pts = data.map((d, i) => ({
      x: pad.l + (data.length === 1 ? iw / 2 : (i / (data.length - 1)) * iw),
      y: pad.t + ih - (((Number(d.value) || 0) - min) / span) * ih,
      d
    }));
    const path = pts.map((p, i) => `${i === 0 ? "M" : "L"}${p.x.toFixed(1)},${p.y.toFixed(1)}`).join(" ");
    const area = `${path} L${pts[pts.length - 1].x},${pad.t + ih} L${pts[0].x},${pad.t + ih} Z`;
    const dots = pts.map(p => `<circle cx="${p.x}" cy="${p.y}" r="3.8" fill="${color}" stroke="#09090d" stroke-width="1.5"><title>${p.d.label}: ${p.d.value}</title></circle>
      <text x="${p.x}" y="${H - 10}" text-anchor="middle" fill="#9898a6" font-size="10">${p.d.label}</text>`).join("");
    const grid = [0, 0.5, 1].map(f => {
      const y = pad.t + ih * (1 - f);
      return `<line x1="${pad.l}" y1="${y}" x2="${W - pad.r}" y2="${y}" stroke="rgba(255,255,255,0.08)" stroke-dasharray="3 3"/>
              <text x="${pad.l - 6}" y="${y + 3}" text-anchor="end" fill="#9898a6" font-size="9">${Math.round(min + span * f)}</text>`;
    }).join("");
    host.innerHTML = `<svg viewBox="0 0 ${W} ${H}" width="100%" height="${H}" style="overflow:visible;direction:ltr">
      <defs><linearGradient id="${gid}" x1="0" y1="0" x2="0" y2="1"><stop offset="0%" stop-color="${color}" stop-opacity="0.34"/><stop offset="100%" stop-color="${color}" stop-opacity="0"/></linearGradient></defs>
      ${grid}
      ${opts.fill === false ? "" : `<path d="${area}" fill="url(#${gid})"/>`}
      <path class="duo-line-anim" d="${path}" fill="none" stroke="${color}" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"/>
      ${dots}
    </svg>`;
  }

  function donut(target, data, opts = {}) {
    const host = el(target); if (!host) return;
    const size = opts.size || 156, r = 56, cx = size / 2, cy = size / 2, C = 2 * Math.PI * r;
    const total = Math.max(data.reduce((s, d) => s + (Number(d.value) || 0), 0), 1);
    let offset = 0, arcs = "", legend = "";
    data.forEach((d, i) => {
      const val = Number(d.value) || 0;
      const color = d.color || PALETTE[i % PALETTE.length];
      const frac = val / total;
      const len = frac * C;
      arcs += `<circle cx="${cx}" cy="${cy}" r="${r}" fill="none" stroke="${color}" stroke-width="18" stroke-dasharray="${len} ${C}" stroke-dashoffset="${-offset}" transform="rotate(-90 ${cx} ${cy})" style="transition:stroke-dasharray 0.6s ease"><title>${d.label}: ${val}</title></circle>`;
      offset += len;
      legend += `<div style="display:flex;align-items:center;gap:6px;font-size:0.8rem"><span style="width:10px;height:10px;border-radius:3px;background:${color};display:inline-block"></span><span>${d.label}</span><span style="color:#9898a6;margin-inline-start:auto;font-variant-numeric:tabular-nums">${Math.round(frac * 100)}%</span></div>`;
    });
    const center = opts.center ?? `${total}`;
    host.innerHTML = `<div style="display:flex;align-items:center;gap:16px;flex-wrap:wrap;justify-content:center">
      <svg width="${size}" height="${size}" viewBox="0 0 ${size} ${size}">${arcs}
        <text x="${cx}" y="${cy + 5}" text-anchor="middle" fill="currentColor" font-size="20" font-weight="800">${center}</text>
      </svg>
      <div style="display:flex;flex-direction:column;gap:6px;min-width:120px;flex:1">${legend}</div>
    </div>`;
  }

  function progressRing(target, value, max = 100, opts = {}) {
    const host = el(target); if (!host) return;
    const size = opts.size || 96, r = size * 0.39, C = 2 * Math.PI * r;
    const pct = Math.max(0, Math.min(1, max > 0 ? value / max : 0));
    const color = opts.color || "#30d158";
    host.innerHTML = `<svg width="${size}" height="${size}" viewBox="0 0 ${size} ${size}">
      <circle cx="${size/2}" cy="${size/2}" r="${r}" fill="none" stroke="rgba(255,255,255,0.12)" stroke-width="9"/>
      <circle cx="${size/2}" cy="${size/2}" r="${r}" fill="none" stroke="${color}" stroke-width="9" stroke-linecap="round"
        stroke-dasharray="${pct * C} ${C}" transform="rotate(-90 ${size/2} ${size/2})" style="transition:stroke-dasharray 0.55s cubic-bezier(0.2,0.8,0.2,1)"/>
      <text x="${size/2}" y="${size/2 + 5}" text-anchor="middle" fill="currentColor" font-size="${Math.round(size*0.2)}" font-weight="800">${Math.round(pct * 100)}%</text>
    </svg>`;
  }

  function sparkline(target, values, color = "#30d158") {
    const host = el(target); if (!host || !values.length) return;
    const W = 120, H = 34, max = Math.max(...values), min = Math.min(...values), span = Math.max(max - min, 1);
    const pts = values.map((v, i) => `${(i / Math.max(values.length - 1, 1)) * W},${H - 4 - ((v - min) / span) * (H - 8)}`).join(" ");
    host.innerHTML = `<svg viewBox="0 0 ${W} ${H}" width="${W}" height="${H}" style="direction:ltr"><polyline class="duo-line-anim" fill="none" stroke="${color}" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" points="${pts}"/></svg>`;
  }

  window.DuoCharts = { palette: PALETTE, bar, line, donut, progressRing, sparkline };
})();
