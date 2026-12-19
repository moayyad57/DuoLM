/* DuoLM Offline Motion & Micro-Animations — zero dependencies, 60 FPS */
(function () {
  function countUp(target, endValue, opts = {}) {
    const el = typeof target === "string" ? document.querySelector(target) : target;
    if (!el) return;
    const end = Number(endValue) || 0;
    const duration = opts.duration || 650;
    const prefix = opts.prefix || "";
    const suffix = opts.suffix || "";
    const decimals = opts.decimals || 0;
    const t0 = performance.now();
    function tick(now) {
      const p = Math.min(1, (now - t0) / duration);
      const ease = 1 - Math.pow(1 - p, 3);
      const val = end * ease;
      el.textContent = prefix + val.toLocaleString(undefined, { minimumFractionDigits: decimals, maximumFractionDigits: decimals }) + suffix;
      if (p < 1) requestAnimationFrame(tick);
    }
    requestAnimationFrame(tick);
  }

  function stagger(selector = ".duo-card", stepMs = 55) {
    document.querySelectorAll(selector).forEach((el, i) => {
      el.style.animationDelay = `${i * stepMs}ms`;
    });
  }

  function confetti(originX = window.innerWidth / 2, originY = window.innerHeight * 0.35, count = 28) {
    const colors = ["#30d158", "#f0353f", "#0a84ff", "#ff9f0a", "#bf5af2", "#ffffff"];
    for (let i = 0; i < count; i++) {
      const dot = document.createElement("div");
      const size = 6 + Math.random() * 6;
      dot.style.cssText = `position:fixed;left:${originX}px;top:${originY}px;width:${size}px;height:${size}px;border-radius:${Math.random() > 0.5 ? "50%" : "2px"};background:${colors[i % colors.length]};pointer-events:none;z-index:99999;`;
      document.body.appendChild(dot);
      const angle = Math.random() * Math.PI * 2;
      const speed = 70 + Math.random() * 190;
      const dx = Math.cos(angle) * speed;
      const dy = Math.sin(angle) * speed - 90;
      dot.animate([
        { transform: "translate(0,0) rotate(0deg)", opacity: 1 },
        { transform: `translate(${dx}px, ${dy + 220}px) rotate(${360 + Math.random() * 360}deg)`, opacity: 0 }
      ], { duration: 850 + Math.random() * 400, easing: "cubic-bezier(0.2,0.8,0.2,1)" }).onfinish = () => dot.remove();
    }
  }

  window.DuoMotion = { countUp, stagger, confetti };
  document.addEventListener("DOMContentLoaded", () => stagger(".duo-card", 45));
})();
