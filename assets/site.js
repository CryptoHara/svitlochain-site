/* Svitlo Chain — shared site behaviour.
   1. Menus: aria-expanded on the language switch, Esc closes language switch / mobile menu.
   2. Home hero scene (.hero-cosmic): night sky with a sun (AI core), planets on orbits
      (GPU nodes) and constellations (neural net) that light up turquoise one at a time.
      Ported from the brandbook (brandbook/hero.js), canvas only. Colours come from the
      hero's CSS tokens. Pauses off-screen / in hidden tabs; static frame under
      prefers-reduced-motion. No dependencies, no external URLs. */
(function () {
  'use strict';

  /* ---------- menus ---------- */
  function initMenus() {
    var sw = document.getElementById('lang-switch');
    var swBtn = sw && sw.querySelector('button');
    if (swBtn) {
      swBtn.setAttribute('aria-haspopup', 'true');
      swBtn.setAttribute('aria-expanded', 'false');
      swBtn.addEventListener('click', function () {
        // the inline onclick has already toggled .open
        swBtn.setAttribute('aria-expanded', String(sw.classList.contains('open')));
      });
      document.addEventListener('click', function (e) {
        if (!sw.contains(e.target)) swBtn.setAttribute('aria-expanded', 'false');
      });
    }
    document.addEventListener('keydown', function (e) {
      if (e.key !== 'Escape') return;
      if (sw && sw.classList.contains('open')) {
        sw.classList.remove('open');
        if (swBtn) { swBtn.setAttribute('aria-expanded', 'false'); swBtn.focus(); }
        return;
      }
      var nav = document.getElementById('nav-links');
      var toggle = document.getElementById('nav-toggle');
      if (nav && nav.classList.contains('open')) {
        nav.classList.remove('open');
        if (toggle) { toggle.setAttribute('aria-expanded', 'false'); toggle.focus(); }
      }
    });
  }

  /* ---------- hero scene ---------- */
  var FALLBACK = {
    '--bg': '#0D0B08', '--primary': '#F5B700', '--accent': '#FF7A1A', '--teal': '#34E3D3',
    '--ink': '#F7F1E6', '--ink-m': '#ABA293'
  };
  var CONST_WIDE = [
    { x: .50, y: .13, r: .10, s: 3 }, { x: .93, y: .16, r: .09, s: 11 }, { x: .60, y: .84, r: .10, s: 5 },
    { x: .94, y: .72, r: .10, s: 17 }, { x: .30, y: .90, r: .08, s: 23 }, { x: .82, y: .40, r: .07, s: 29 }
  ];
  var CONST_NARROW = [
    { x: .14, y: .09, r: .13, s: 3 }, { x: .86, y: .10, r: .13, s: 11 }, { x: .12, y: .27, r: .11, s: 5 },
    { x: .90, y: .29, r: .11, s: 17 }
  ];
  var FADE_IN = 0.6, HOLD = 1.0, FADE_OUT = 0.8;

  function rng(seed) {
    return function () {
      seed |= 0; seed = seed + 0x6D2B79F5 | 0;
      var x = Math.imul(seed ^ seed >>> 15, 1 | seed);
      x = x + Math.imul(x ^ x >>> 7, 61 | x) ^ x;
      return ((x ^ x >>> 14) >>> 0) / 4294967296;
    };
  }

  function initHero() {
    var heroEl = document.querySelector('.hero-cosmic');
    if (!heroEl || heroEl.querySelector('.sc-stage')) return;
    var stage = document.createElement('div');
    stage.className = 'sc-stage';
    stage.setAttribute('aria-hidden', 'true');
    stage.innerHTML = '<canvas class="sc-canvas"></canvas>';
    heroEl.insertBefore(stage, heroEl.firstChild);
    var canvas = stage.querySelector('canvas');
    var ctx = canvas.getContext('2d');
    if (!ctx) return;

    var mq = window.matchMedia ? window.matchMedia('(prefers-reduced-motion: reduce)') : { matches: false };
    var reduced = mq.matches;

    var probe = document.createElement('canvas').getContext('2d');
    var C = {};
    function parseColor(str, fb) {
      probe.fillStyle = '#000';
      probe.fillStyle = str || fb;
      var v = probe.fillStyle, m;
      if (v.charAt(0) === '#') return [parseInt(v.substr(1, 2), 16), parseInt(v.substr(3, 2), 16), parseInt(v.substr(5, 2), 16)];
      m = v.match(/[\d.]+/g);
      return m ? [+m[0], +m[1], +m[2]] : [255, 255, 255];
    }
    function readColors() {
      var cs = getComputedStyle(heroEl);
      Object.keys(FALLBACK).forEach(function (k) { C[k] = parseColor(cs.getPropertyValue(k).trim(), FALLBACK[k]); });
    }
    function rgba(c, a) { return 'rgba(' + c[0] + ',' + c[1] + ',' + c[2] + ',' + a + ')'; }

    var W = 0, H = 0, dpr = 1, t = 0, last = 0, raf = 0, inView = true;
    var mx = 0, my = 0, tx = 0, ty = 0;
    var stars = [], groups = [];
    var lit = { i: -1, t0: 0, next: 0 };
    var PLANETS = [
      { k: .30, sp: .55, r: 5, ph: .6, col: '--accent' },
      { k: .48, sp: .34, r: 9, ph: 2.4, col: '--primary', moon: true },
      { k: .70, sp: .21, r: 7, ph: 4.1, col: '--teal', ring: true },
      { k: .95, sp: .13, r: 12, ph: 5.4, col: '--ink-m' }
    ];

    function layout() {
      var wide = W >= 1024, r = rng(7), area = W * H / 1e6;
      stars = [];
      [[Math.round(90 * area + 30), .35, .6], [Math.round(55 * area + 20), .7, 1], [Math.round(25 * area + 10), 1.2, 1.5]].forEach(function (L, layer) {
        for (var i = 0; i < L[0]; i++) stars.push({ x: r(), y: r(), r: (.3 + r() * .7) * L[2], ph: r() * 6.28, sp: .6 + r() * 1.6, par: L[1], layer: layer, tint: r() < .18 });
      });
      var unit = Math.min(W, H);
      groups = (wide ? CONST_WIDE : CONST_NARROW).map(function (d) {
        var g = rng(d.s), n = 5 + Math.floor(g() * 2), R = d.r * unit * (wide ? 1.15 : 1.4);
        var nodes = [], edges = [], i;
        for (i = 0; i < n; i++) {
          var a = i / n * 6.283 + g() * .8, rr = R * (.35 + g() * .65);
          nodes.push({ x: d.x * W + Math.cos(a) * rr, y: d.y * H + Math.sin(a) * rr * .8, ph: g() * 6.28, vx: .5 + g(), vy: .5 + g() });
        }
        for (i = 0; i < n; i++) {
          nodes.map(function (q, k) { return [k, Math.hypot(q.x - nodes[i].x, q.y - nodes[i].y)]; })
            .filter(function (o) { return o[0] !== i; }).sort(function (p, q) { return p[1] - q[1]; }).slice(0, 2)
            .forEach(function (o) {
              var lo = Math.min(i, o[0]), hi = Math.max(i, o[0]);
              if (!edges.some(function (e) { return e[0] === lo && e[1] === hi; })) edges.push([lo, hi]);
            });
        }
        return { nodes: nodes, edges: edges };
      });
    }

    function resize() {
      var rect = stage.getBoundingClientRect();
      W = Math.max(1, Math.round(rect.width));
      H = Math.max(1, Math.round(rect.height));
      dpr = Math.min(window.devicePixelRatio || 1, 2);
      canvas.width = Math.round(W * dpr);
      canvas.height = Math.round(H * dpr);
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      layout();
      if (!raf) draw();
    }

    function litAmount() {
      if (lit.i < 0) return 0;
      var u = t - lit.t0;
      if (u < FADE_IN) return u / FADE_IN;
      if (u < FADE_IN + HOLD) return 1;
      return Math.max(0, 1 - (u - FADE_IN - HOLD) / FADE_OUT);
    }
    function pickLit() {
      var n = groups.length, k;
      if (!n) return;
      do { k = Math.floor(Math.random() * n); } while (n > 1 && k === lit.i);
      lit.i = k; lit.t0 = t; lit.next = t + 2.5 + Math.random();
    }

    function nodePos(n) {
      var w = reduced ? 0 : 1;
      return [n.x + Math.sin(t * .35 * n.vx + n.ph) * 7 * w - tx * 8, n.y + Math.cos(t * .3 * n.vy + n.ph) * 6 * w - ty * 6];
    }
    function drawGroups() {
      var P = C['--primary'], T = C['--teal'], amt = litAmount(), gi, i, p, q, e;
      ctx.lineWidth = 1;
      for (gi = 0; gi < groups.length; gi++) {
        var gp = groups[gi], pts = gp.nodes.map(nodePos), I = gi === lit.i ? amt : 0;
        for (i = 0; i < gp.edges.length; i++) {
          e = gp.edges[i]; p = pts[e[0]]; q = pts[e[1]];
          ctx.strokeStyle = rgba(P, .2);
          ctx.beginPath(); ctx.moveTo(p[0], p[1]); ctx.lineTo(q[0], q[1]); ctx.stroke();
          if (I > 0) {
            ctx.lineWidth = 5; ctx.strokeStyle = rgba(T, .14 * I);
            ctx.beginPath(); ctx.moveTo(p[0], p[1]); ctx.lineTo(q[0], q[1]); ctx.stroke();
            ctx.lineWidth = 1.2; ctx.strokeStyle = rgba(T, .9 * I);
            ctx.beginPath(); ctx.moveTo(p[0], p[1]); ctx.lineTo(q[0], q[1]); ctx.stroke();
            ctx.lineWidth = 1;
          }
        }
        for (i = 0; i < pts.length; i++) {
          p = pts[i];
          var pulse = .5 + .5 * Math.sin(t * 1.6 + gp.nodes[i].ph);
          ctx.fillStyle = rgba(P, .35 + .45 * pulse);
          ctx.beginPath(); ctx.arc(p[0], p[1], 1.6 + pulse * .9, 0, 6.283); ctx.fill();
          if (I > 0) {
            ctx.fillStyle = rgba(T, .16 * I); ctx.beginPath(); ctx.arc(p[0], p[1], 8, 0, 6.283); ctx.fill();
            ctx.fillStyle = rgba(T, I); ctx.beginPath(); ctx.arc(p[0], p[1], 2.4, 0, 6.283); ctx.fill();
          }
        }
      }
    }

    function drawSun(x, y) {
      var k = Math.max(.5, Math.min(1, Math.min(W, H) / 800)), pulse = 1 + .05 * Math.sin(t * 1.3), P = C['--primary'], i, g;
      ctx.save(); ctx.translate(x, y); ctx.rotate(t * .03);
      for (i = 0; i < 10; i++) {
        ctx.rotate(Math.PI / 5);
        var len = (i % 2 ? 150 : 230) * k * pulse;
        g = ctx.createLinearGradient(0, 0, len, 0); g.addColorStop(0, rgba(P, .35)); g.addColorStop(1, rgba(P, 0));
        ctx.fillStyle = g; ctx.beginPath(); ctx.moveTo(0, -2); ctx.lineTo(len, 0); ctx.lineTo(0, 2); ctx.fill();
      }
      ctx.restore();
      g = ctx.createRadialGradient(x, y, 0, x, y, 260 * k * pulse);
      g.addColorStop(0, rgba(P, .55)); g.addColorStop(.25, rgba(P, .2)); g.addColorStop(1, rgba(P, 0));
      ctx.fillStyle = g; ctx.beginPath(); ctx.arc(x, y, 260 * k * pulse, 0, 6.283); ctx.fill();
      g = ctx.createRadialGradient(x, y, 0, x, y, 26 * k * pulse);
      g.addColorStop(0, '#fff'); g.addColorStop(.35, rgba(C['--ink'], 1)); g.addColorStop(1, rgba(P, 0));
      ctx.fillStyle = g; ctx.beginPath(); ctx.arc(x, y, 26 * k * pulse, 0, 6.283); ctx.fill();
    }

    function draw() {
      if (!W) return;
      var i, s, g, P = C['--primary'], TXT = C['--ink'];
      tx += (mx - tx) * .04; ty += (my - ty) * .04;
      var wide = W >= 1024, mid = W >= 640;
      var cx = wide ? W * .73 : W * .5, cy = wide ? H * .46 : (mid ? H * .26 : H * .2);
      ctx.clearRect(0, 0, W, H);
      ctx.fillStyle = rgba(C['--bg'], 1); ctx.fillRect(0, 0, W, H);
      g = ctx.createRadialGradient(cx - W * .25, cy + H * .2, 0, cx - W * .25, cy + H * .2, Math.max(W, H) * .55);
      g.addColorStop(0, rgba(C['--accent'], .1)); g.addColorStop(1, rgba(C['--accent'], 0)); ctx.fillStyle = g; ctx.fillRect(0, 0, W, H);
      g = ctx.createRadialGradient(cx, cy, 0, cx, cy, Math.max(W, H) * .5);
      g.addColorStop(0, rgba(P, .14)); g.addColorStop(1, rgba(P, 0)); ctx.fillStyle = g; ctx.fillRect(0, 0, W, H);

      for (i = 0; i < stars.length; i++) {
        s = stars[i];
        var drift = reduced ? 0 : t * (2 + s.layer * 3) * s.par;
        var x = (((s.x * W + drift - tx * 18 * s.par) % W) + W) % W, y = s.y * H - ty * 12 * s.par;
        var a = .35 + .65 * (.5 + .5 * Math.sin(t * s.sp + s.ph));
        ctx.fillStyle = rgba(s.tint ? P : TXT, a * (.4 + .2 * s.layer));
        ctx.beginPath(); ctx.arc(x, y, s.r, 0, 6.283); ctx.fill();
      }

      drawGroups();

      var base = wide ? Math.min(W * .25, H * .9) : Math.min(W * .47, H * (mid ? .5 : .36));
      var tilt = -.22, sq = .34, ox = cx - tx * 6, oy = cy - ty * 4, small = W < 700 ? .75 : 1;
      PLANETS.forEach(function (p) { ctx.strokeStyle = rgba(TXT, .09); ctx.lineWidth = 1; ctx.beginPath(); ctx.ellipse(ox, oy, base * p.k, base * p.k * sq, tilt, 0, 6.283); ctx.stroke(); });
      var list = PLANETS.map(function (p) {
        var th = p.ph + t * p.sp * .35, rx = base * p.k, ry = rx * sq, px = rx * Math.cos(th), py = ry * Math.sin(th);
        return { p: p, x: ox + px * Math.cos(tilt) - py * Math.sin(tilt), y: oy + px * Math.sin(tilt) + py * Math.cos(tilt), front: Math.sin(th) > 0 };
      });
      function planet(o) {
        var p = o.p, x = o.x, y = o.y, col = C[p.col], rad = p.r * small * (o.front ? 1.08 : .92);
        var dx = ox - x, dy = oy - y, d = Math.hypot(dx, dy) || 1, lx = dx / d * rad * .45, ly = dy / d * rad * .45;
        var gg = ctx.createRadialGradient(x + lx, y + ly, rad * .1, x, y, rad * 1.05);
        gg.addColorStop(0, rgba(TXT, .95)); gg.addColorStop(.25, rgba(col, 1)); gg.addColorStop(1, rgba(C['--bg'], .95));
        if (p.ring) { ctx.strokeStyle = rgba(col, .55); ctx.lineWidth = 1.5; ctx.beginPath(); ctx.ellipse(x, y, rad * 2, rad * .6, tilt - .3, Math.PI, 6.283); ctx.stroke(); }
        ctx.shadowColor = rgba(col, .5); ctx.shadowBlur = rad * 1.6; ctx.fillStyle = gg; ctx.beginPath(); ctx.arc(x, y, rad, 0, 6.283); ctx.fill(); ctx.shadowBlur = 0;
        if (p.ring) { ctx.strokeStyle = rgba(col, .8); ctx.beginPath(); ctx.ellipse(x, y, rad * 2, rad * .6, tilt - .3, 0, Math.PI); ctx.stroke(); }
        if (p.moon) { var m = t * 1.4; ctx.fillStyle = rgba(TXT, .85); ctx.beginPath(); ctx.arc(x + Math.cos(m) * rad * 2.2, y + Math.sin(m) * rad * .9, 2, 0, 6.283); ctx.fill(); }
        ctx.lineWidth = 1;
      }
      list.filter(function (o) { return !o.front; }).forEach(planet);
      drawSun(ox, oy);
      list.filter(function (o) { return o.front; }).forEach(planet);
    }

    function shouldRun() { return !reduced && inView && !document.hidden; }
    function frame(now) {
      raf = requestAnimationFrame(frame);
      var dt = last ? Math.min(0.05, (now - last) / 1000) : 0;
      last = now; t += dt;
      if (t >= lit.next) pickLit();
      draw();
    }
    function sync() {
      if (shouldRun()) { if (!raf) { last = 0; raf = requestAnimationFrame(frame); } }
      else { if (raf) { cancelAnimationFrame(raf); raf = 0; } draw(); }
    }
    heroEl.addEventListener('pointermove', function (e) {
      var r = heroEl.getBoundingClientRect();
      mx = (e.clientX - r.left) / r.width * 2 - 1; my = (e.clientY - r.top) / r.height * 2 - 1;
    });

    if (window.ResizeObserver) new ResizeObserver(resize).observe(stage);
    else window.addEventListener('resize', resize);
    if (window.IntersectionObserver) new IntersectionObserver(function (en) { inView = en[0].isIntersecting; sync(); }).observe(heroEl);
    document.addEventListener('visibilitychange', sync);
    function staticFrame() { t = 3.1; lit.i = 0; lit.t0 = 2; lit.next = 1e9; }
    if (mq.addEventListener) mq.addEventListener('change', function () { reduced = mq.matches; if (reduced) staticFrame(); else pickLit(); sync(); });

    readColors();
    resize();
    if (reduced) { staticFrame(); draw(); } else pickLit();
    sync();
  }

  function init() { initMenus(); initHero(); }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
  else init();
})();
