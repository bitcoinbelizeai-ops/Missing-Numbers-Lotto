/* Lucky Drop — Missing Numbers mini game (prototype, 7 Dec 2026).
   Drop a numbered ball into a column. Same numbers that touch (left, right, above, below) merge:
   n + one match = n+1, n + two matches = n+2 ... Merges can chain. Reach 10 = gold Jackpot ball.
   No network, no cookies: progress lives in localStorage on this device only. */
(() => {
  'use strict';
  const COLS = 5, ROWS = 7, GAP = 6, POP_EVERY = 2500, KEY = 'luckydrop-v1';
  // Spanish page (/es/lucky-drop/) loads es.js first: T() swaps each line for Spanish; {x} parts are filled in.
  const ES = document.documentElement.lang === 'es' && window.LD_ES || null;
  const T = (s, v) => { let o = (ES && ES[s]) || s; if (v) o = o.replace(/\{(\w+)\}/g, (m, k) => (k in v ? v[k] : m)); return o; };
  window.__ldT = T;

  // Ball colours: 1-4 are the site's four lottery balls; the rest extend the set.
  const PAL = {
    1: ['#fff3a8', '#f7c600', '#c98f00'],   // yellow (site)
    2: ['#ffaaa0', '#dd2f2f', '#961616'],   // red (site)
    3: ['#a6f0c4', '#1fa35a', '#0d6534'],   // green (site)
    4: ['#dcbcff', '#8a4ad6', '#4f2589'],   // purple (site)
    5: ['#bfe0ff', '#2f86e6', '#164a9a'],   // sky blue
    6: ['#ffd2a6', '#f07a1a', '#a84a06'],   // orange
    7: ['#aef3ec', '#14a59c', '#0a645e'],   // teal
    8: ['#ffb8e3', '#d2359b', '#871a60'],   // magenta (site's special-game ball)
    9: ['#ffffff', '#c9cfda', '#7d8594'],   // silver
    10: ['#fff6c8', '#fec207', '#b07a00'],  // gold Jackpot (logo yellow)
  };
  const palFor = v => v <= 10 ? PAL[v] : PAL[((v - 1) % 9) + 1];

  const $ = id => document.getElementById(id);
  // browser storage can be blocked (cookies off): never let that stop the game
  const store = {
    get(k) { try { return localStorage.getItem(k); } catch (e) { return null; } },
    set(k, v) { try { localStorage.setItem(k, v); } catch (e) { /* storage blocked: play on */ } },
  };
  const field = $('field'), board = $('board'), rail = $('rail'), lanesEl = $('lanes');
  const reduceMotion = matchMedia('(prefers-reduced-motion: reduce)');
  const sideways = matchMedia('(orientation: landscape) and (max-height: 520px)');
  const ms = n => reduceMotion.matches ? 10 : n;
  const wait = t => new Promise(r => setTimeout(r, ms(t)));

  let demo = false, saved = null;   // demo = the game plays itself until the player taps Play
  let S, uid = 1, busy = false, popMode = false, sel = 2, cell = 56;
  let best = +store.get(KEY + '-best') || 0;
  // sound mode: 'all' = music + sounds, 'fx' = sounds only, 'off'
  let mode = store.get(KEY + '-sound') || (store.get(KEY + '-mute') === '1' ? 'off' : 'all');
  let muted = mode === 'off';
  const els = new Map();        // ball id -> element
  const grooves = [], lanes = [];
  let held, ghost;

  /* ---------- state ---------- */
  function fresh() {
    return { cols: [[], [], [], [], []], cur: 0, next: 0, score: 0, swaps: 3, pops: 1, made: 4, nextPopAt: POP_EVERY, over: false, moves: 0, ticket: null, saved: false, rs: 0, log: null };
  }
  function spawn() {
    const top = Math.min(Math.max(4, S.made - 2), 7);            // 1..4 at start, up to 1..7 later
    if (S.rs) {
      // leaderboard games: the server's seed decides every ball, so it can replay the game (same maths as ld__spawn in lucky-drop.sql)
      S.rs = (S.rs * 48271) % 2147483647;
      let x = S.rs % (top * (top + 1) / 2);
      for (let k = 1; k <= top; k++) { x -= top + 1 - k; if (x < 0) return k; }
      return 1;
    }
    let total = 0; const w = [];
    for (let k = 1; k <= top; k++) { w.push(top + 1 - k); total += top + 1 - k; }
    let r = Math.random() * total;
    for (let k = 0; k < w.length; k++) { r -= w[k]; if (r < 0) return k + 1; }
    return 1;
  }
  function save() {
    if (demo) return;                 // the demo never touches the player's saved game
    const out = { ...S, cols: S.cols.map(c => c.map(b => b.v)) };
    store.set(KEY, JSON.stringify(out));
  }
  function load() {
    try {
      const d = JSON.parse(store.get(KEY));
      if (!d || !Array.isArray(d.cols) || d.cols.length !== COLS) return null;
      d.cols = d.cols.map(c => c.slice(0, ROWS).map(v => ({ id: uid++, v: Math.max(1, Math.min(99, v | 0)) })));
      delete d.pending;
      return { ...fresh(), ...d };
    } catch (e) { return null; }
  }

  /* ---------- geometry ---------- */
  function measure() {
    const app = document.querySelector('.app');
    const side = sideways.matches;          // phone on its side: the controls sit beside the board, not above/below it
    const chrome = side ? 0 : ['.top', '.queue', '.place', '.tools'].reduce((h, s) => h + document.querySelector(s).getBoundingClientRect().height, 0);
    const padding = parseFloat(getComputedStyle(app).paddingTop) + parseFloat(getComputedStyle(app).paddingBottom) + (side ? 0 : 4 * (parseFloat(getComputedStyle(app).rowGap) || 10));
    const maxW = Math.min(window.innerWidth - 28 - (side ? 300 : 0), 420);
    const byW = (maxW - GAP * (COLS + 1)) / COLS;
    // board rows + the rail above (one ball high + 8px)
    const byH = (document.documentElement.clientHeight - chrome - padding - GAP * (ROWS + 1) - 8) / (ROWS + 1);
    const minCell = side ? 29 : 32;
    cell = Math.max(minCell, Math.floor(Math.min(byW, byH, 70)));
    applySize();
    // second pass: if the page still runs taller than the screen (late fonts/images), shrink to fit
    const over = app.getBoundingClientRect().height - document.documentElement.clientHeight;
    if (over > 1 && cell > minCell) { cell = Math.max(minCell, cell - Math.ceil(over / (ROWS + 1))); applySize(); }
  }
  function applySize() {
    const W = cell * COLS + GAP * (COLS + 1), H = cell * ROWS + GAP * (ROWS + 1);
    field.style.width = W + 'px';
    board.style.height = H + 'px';
    rail.style.height = (cell + 8) + 'px';
    document.documentElement.style.setProperty('--cell', cell + 'px');
    grooves.forEach((g, c) => { g.style.left = x(c) - GAP / 2 + 'px'; g.style.width = cell + GAP + 'px'; });
    lanesEl.style.top = '0';
  }
  const x = c => GAP + c * (cell + GAP);
  const y = i => GAP + (ROWS - 1 - i) * (cell + GAP);
  const railY = -(cell + 8) + 4;          // where the held ball sits, measured from the board top

  /* ---------- ball elements ---------- */
  function makeBall(v) {
    const el = document.createElement('div');
    el.className = 'ball';
    el.innerHTML = '<div class="orb"><span></span></div>';
    paint(el, v);
    return el;
  }
  function paint(el, v) {
    const [hi, main, deep] = palFor(v);
    el.style.setProperty('--hi', hi); el.style.setProperty('--main', main); el.style.setProperty('--deep', deep);
    el.querySelector('span').textContent = v;
    el.classList.toggle('big', v >= 10);
    el.classList.toggle('jack', v >= 10);
  }
  window.__ldPaint = paint;   // the leaderboard draws its little top-ball with the same colours
  function place(el, px, py, instant) {
    if (instant) { el.style.transition = 'none'; }
    el.style.transform = `translate(${px}px,${py}px)`;
    el.dataset.p = px + ',' + py;
    if (instant) { el.offsetWidth; el.style.transition = ''; }
  }
  function renderAll() {
    board.querySelectorAll('.ball,.plus,.spark,.spark-ring').forEach(n => n.remove());
    els.clear();
    S.cols.forEach((col, c) => col.forEach((b, i) => {
      const el = makeBall(b.v); el.dataset.id = b.id;
      board.appendChild(el); place(el, x(c), y(i), true); els.set(b.id, el);
    }));
    board.appendChild(ghost);
    paintQueue(); updateHUD(); aim(sel, true);
  }
  // Move every ball to where it belongs; return ids that moved.
  function settleLayout() {
    const moved = [];
    S.cols.forEach((col, c) => col.forEach((b, i) => {
      const el = els.get(b.id); const p = x(c) + ',' + y(i);
      if (el.dataset.p !== p) { moved.push(b.id); place(el, x(c), y(i)); }
    }));
    return moved;
  }
  function find(id) {
    for (let c = 0; c < COLS; c++) { const i = S.cols[c].findIndex(b => b.id === id); if (i >= 0) return { c, i }; }
    return null;
  }
  const at = (c, i) => (S.cols[c] || [])[i];

  /* ---------- queue + HUD ---------- */
  function paintQueue() {
    paint($('nowBall'), S.cur); paint($('nextBall'), S.next); paint(held, S.cur);
  }
  function updateHUD(bump) {
    if (!demo && S.score > best) { best = S.score; store.set(KEY + '-best', best); }
    $('score').textContent = S.score.toLocaleString();
    $('best').textContent = best.toLocaleString();
    if (bump) { const s = $('score'); s.classList.remove('bump'); s.offsetWidth; s.classList.add('bump'); }
    const top = Math.max(0, ...S.cols.flat().map(b => b.v));
    const tb = $('topBall');                      // the top ball, drawn as a real ball (owner, 7 Dec 2026)
    if (+tb.dataset.v !== top) {
      tb.dataset.v = top; tb.classList.toggle('empty', !top);
      tb.setAttribute('aria-label', top ? T('Top ball: {v}', { v: top }) : T('Top ball: none yet'));
      if (top) { paint(tb, top); if (bump) { tb.classList.remove('merged'); tb.offsetWidth; tb.classList.add('merged'); } }
      else tb.querySelector('span').textContent = '';
    }
    $('swapCount').textContent = S.swaps; $('popCount').textContent = S.pops;
    $('swapBtn').disabled = S.swaps < 1 || S.over;
    $('popBtn').disabled = (S.pops < 1 && !popMode) || S.over;
    S.cols.forEach((col, c) => {
      const full = col.length >= ROWS;
      grooves[c].classList.toggle('full', full);
      const top = col[col.length - 1];
      lanes[c].setAttribute('aria-label',
        T('Column {c}: {n} of {r} balls', { c: c + 1, n: col.length, r: ROWS }) + (top ? T(', top ball {v}', { v: top.v }) : '') + (full ? T(', full') : ''));
    });
  }
  function aim(c, instant) {
    const moved = sel !== c; sel = c;
    grooves.forEach((g, k) => g.classList.toggle('hot', k === c && !popMode));
    place(held, x(c), 4, instant);
    const col = S.cols[c];
    const show = !popMode && !S.over && col.length < ROWS;
    ghost.hidden = !show;
    // a "winning position": the ball would merge here. Gold ring on the landing spot + a soft glint sound.
    const i = col.length, win = !popMode && !S.over && (i < ROWS ? [at(c - 1, i), at(c + 1, i), at(c, i - 1)].some(n => n && n.v === S.cur) : !!(col[i - 1] && col[i - 1].v === S.cur));
    ghost.classList.toggle('win', win);
    if (show) { paint(ghost, S.cur); place(ghost, x(c), y(col.length), true); }
    if (win && moved && !instant && !busy) SFX.ready();
    board.querySelectorAll('.target').forEach(n => n.classList.remove('target'));
    const top = col[col.length - 1];
    if (!popMode && col.length >= ROWS && top && top.v === S.cur) els.get(top.id)?.classList.add('target');
  }

  /* ---------- feedback: sound (owner 7 Dec 2026: vibrant, louder than the music, on in the demo too) ---------- */
  // Everything is made live with Web Audio: no sound files to download. A small reverb + limiter keep it full but clean.
  let ac, bus, send;
  function audio() {
    if (muted) return null;
    if (!ac) {
      // browsers only allow sound after the first tap; before that the demo plays silently
      if (!(navigator.userActivation ? navigator.userActivation.hasBeenActive : touched)) return null;
      try {
        ac = new (window.AudioContext || window.webkitAudioContext)();
        const lim = ac.createDynamicsCompressor();
        lim.threshold.value = -10; lim.knee.value = 8; lim.ratio.value = 6; lim.attack.value = 0.002; lim.release.value = 0.18;
        lim.connect(ac.destination);
        bus = ac.createGain(); bus.gain.value = 0.95; bus.connect(lim);
        const verb = ac.createConvolver(), len = Math.floor(ac.sampleRate * 1.3), ir = ac.createBuffer(2, len, ac.sampleRate);
        for (let ch = 0; ch < 2; ch++) { const d = ir.getChannelData(ch); for (let i = 0; i < len; i++) d[i] = (Math.random() * 2 - 1) * Math.pow(1 - i / len, 3); }
        verb.buffer = ir; send = ac.createGain(); send.gain.value = 0.3; send.connect(verb).connect(lim);
      } catch (e) { ac = null; return null; }
    }
    if (ac.state === 'suspended') ac.resume().catch(() => {});
    return ac;
  }
  const lvl = () => (demo ? 0.55 : 1);       // the demo is a little quieter than real play
  // one note: osc -> envelope; slide = pitch multiplier over the note; rev = how much goes to the reverb
  function note(f, { d = 0.15, type = 'sine', vol = 0.2, delay = 0, slide = 1, attack = 0.004, rev = 0.15, detune = 0 } = {}) {
    const a = audio(); if (!a) return;
    const t = a.currentTime + delay + 0.005, o = a.createOscillator(), g = a.createGain();
    o.type = type; o.detune.value = detune; o.frequency.setValueAtTime(f, t);
    if (slide !== 1) o.frequency.exponentialRampToValueAtTime(Math.max(20, f * slide), t + d);
    const v = Math.max(0.0002, vol * lvl());
    g.gain.setValueAtTime(0.0001, t); g.gain.exponentialRampToValueAtTime(v, t + attack);
    g.gain.exponentialRampToValueAtTime(0.0001, t + d);
    o.connect(g); g.connect(bus); if (rev) { const r = a.createGain(); r.gain.value = rev; g.connect(r).connect(send); }
    o.start(t); o.stop(t + d + 0.03);
  }
  // filtered noise: whooshes, clicks, fizz. from/to = filter sweep
  let noiseBuf;
  function noise({ d = 0.15, vol = 0.1, delay = 0, from = 1200, to = 1200, q = 1, kind = 'bandpass', rev = 0.1 } = {}) {
    const a = audio(); if (!a) return;
    if (!noiseBuf) { noiseBuf = a.createBuffer(1, a.sampleRate, a.sampleRate); const n = noiseBuf.getChannelData(0); for (let i = 0; i < n.length; i++) n[i] = Math.random() * 2 - 1; }
    const t = a.currentTime + delay + 0.005, s = a.createBufferSource(), f = a.createBiquadFilter(), g = a.createGain();
    s.buffer = noiseBuf; f.type = kind; f.Q.value = q;
    f.frequency.setValueAtTime(from, t); f.frequency.exponentialRampToValueAtTime(to, t + d);
    const v = Math.max(0.0002, vol * lvl());
    g.gain.setValueAtTime(0.0001, t); g.gain.exponentialRampToValueAtTime(v, t + Math.min(0.03, d / 3));
    g.gain.exponentialRampToValueAtTime(0.0001, t + d);
    s.connect(f).connect(g); g.connect(bus); if (rev) { const r = a.createGain(); r.gain.value = rev; g.connect(r).connect(send); }
    s.start(t, Math.random() * 0.5); s.stop(t + d + 0.03);
  }
  // a bright bell / marimba: fundamental + two inharmonic partials that fade faster
  function bell(f, vol = 0.22, delay = 0, d = 0.5, rev = 0.35) {
    note(f, { d, vol, delay, rev });
    note(f * 2.76, { d: d * 0.45, vol: vol * 0.35, delay, rev });
    note(f * 5.4, { d: d * 0.2, vol: vol * 0.18, delay, rev });
    note(f * 2, { d: d * 0.6, vol: vol * 0.25, delay: delay + 0.004, type: 'triangle', rev, detune: 6 });
  }
  // the major pentatonic scale from G4: every ball number lands on a happy note, chains climb it
  const PENTA = [0, 2, 4, 7, 9];
  const scale = k => 392 * Math.pow(2, (Math.floor(k / 5) * 12 + PENTA[((k % 5) + 5) % 5]) / 12);
  const SFX = {
    tap() { note(1650, { d: 0.035, type: 'triangle', vol: 0.09, rev: 0 }); noise({ d: 0.025, vol: 0.05, from: 5000, to: 5000, kind: 'highpass', rev: 0 }); },
    release() { noise({ d: 0.2, vol: 0.06, from: 700, to: 2600, q: 2.5, rev: 0.05 }); },
    land(h) { // a wooden "plock" that rises as the column fills
      const f = 230 + h * 34;
      note(f, { d: 0.13, vol: 0.34, slide: 0.55, rev: 0.06 });
      note(f * 2.4, { d: 0.05, type: 'triangle', vol: 0.12, slide: 0.7, rev: 0 });
      noise({ d: 0.04, vol: 0.12, from: 2600, to: 1400, q: 1.5, rev: 0 });
    },
    merge(v, count, chain) {
      const k = v + (chain - 1) * 2;
      noise({ d: 0.09, vol: 0.08, from: 3000, to: 900, q: 2, rev: 0 });          // the two balls "clack" together
      bell(scale(k), 0.24);
      bell(scale(k + 2), 0.16, 0.07);
      if (count > 1) bell(scale(k + 4), 0.14, 0.13);                              // three-way merge: a fuller chord
      for (let i = 1; i < chain; i++) note(scale(k + 2 + i * 2) * 2, { d: 0.18, type: 'triangle', vol: 0.09, delay: 0.1 + i * 0.06, rev: 0.4 });
    },
    coins(pts) { // the score "ka-ching": more points, more coins
      const n = Math.min(6, 1 + Math.floor(Math.log10(Math.max(10, pts))) - 1 + (pts >= 500 ? 1 : 0));
      for (let i = 0; i < n; i++) {
        const t = 0.06 + i * 0.055;
        note(1976, { d: 0.05, type: 'square', vol: 0.045, delay: t, rev: 0.2 });
        note(2637, { d: 0.22, type: 'square', vol: 0.05, delay: t + 0.045, rev: 0.35 });
        note(2637 * 2, { d: 0.12, vol: 0.05, delay: t + 0.045, rev: 0.35 });
      }
    },
    sparkle(vol = 0.06) { for (let i = 0; i < 5; i++) note(2093 * Math.pow(2, (i * 3 + Math.random() * 2) / 12), { d: 0.16, vol, delay: 0.12 + i * 0.035, rev: 0.6 }); },
    newTop(v) { [0, 2, 4, 5].forEach((s, i) => bell(scale(v + s), 0.2, 0.18 + i * 0.09, 0.45)); SFX.sparkle(0.07); },
    jackpot() {
      note(98, { d: 0.6, vol: 0.35, slide: 0.5, rev: 0.2 }); noise({ d: 0.9, vol: 0.1, from: 400, to: 9000, q: 0.8, rev: 0.5 });
      [0, 2, 4, 5, 7, 9, 10].forEach((s, i) => bell(scale(5 + s), 0.22, 0.1 + i * 0.075, 0.6));
      [0, 2, 4].forEach(s => bell(scale(15 + s), 0.16, 0.7, 1.1));
      SFX.sparkle(0.09); setTimeout(() => SFX.sparkle(0.07), 500);
    },
    swap() { // a quick "flip": whoosh and two notes trading places
      noise({ d: 0.22, vol: 0.12, from: 500, to: 4200, q: 3, rev: 0.15 });
      note(660, { d: 0.12, type: 'triangle', vol: 0.16, slide: 1.33, rev: 0.2 });
      note(880, { d: 0.14, type: 'triangle', vol: 0.16, slide: 0.75, delay: 0.07, rev: 0.25 });
      note(1760, { d: 0.12, vol: 0.06, delay: 0.14, rev: 0.4 });
    },
    arm(on) { on ? (note(300, { d: 0.22, type: 'sawtooth', vol: 0.05, slide: 3, rev: 0.1 }), note(600, { d: 0.22, vol: 0.12, slide: 2.5, rev: 0.3 }))
                 : note(900, { d: 0.16, vol: 0.1, slide: 0.4, rev: 0.1 }); },
    pop() { // a juicy bubble pop with a fizz
      note(260, { d: 0.09, vol: 0.38, slide: 5.5, rev: 0.1 });
      note(120, { d: 0.14, vol: 0.3, slide: 0.4, rev: 0 });
      noise({ d: 0.12, vol: 0.14, from: 6000, to: 2500, kind: 'highpass', rev: 0.3 });
      noise({ d: 0.35, vol: 0.04, from: 8000, to: 8000, kind: 'highpass', delay: 0.05, rev: 0.4 });
    },
    earned() { [0, 2, 4, 5, 7].forEach((s, i) => note(scale(10 + s), { d: 0.12, type: 'triangle', vol: 0.13, delay: i * 0.05, rev: 0.3 })); bell(scale(17), 0.18, 0.27, 0.7); },
    full() { note(110, { d: 0.18, type: 'square', vol: 0.09, slide: 0.65, rev: 0 }); note(330, { d: 0.1, type: 'triangle', vol: 0.12, rev: 0 }); note(247, { d: 0.16, type: 'triangle', vol: 0.12, delay: 0.1, rev: 0 }); },
    ready() { note(3136, { d: 0.12, vol: 0.05, rev: 0.6 }); note(4186, { d: 0.1, vol: 0.03, delay: 0.04, rev: 0.6 }); },
    start() { noise({ d: 0.3, vol: 0.07, from: 300, to: 3000, q: 1.5, rev: 0.2 }); [0, 2, 4].forEach((s, i) => bell(scale(5 + s), 0.17, 0.05 + i * 0.08, 0.4)); },
    over() { [7, 5, 4, 2, 0].forEach((s, i) => bell(scale(s), 0.18, i * 0.16, 0.7)); note(98, { d: 1.2, type: 'triangle', vol: 0.12, delay: 0.7, rev: 0.4 }); },
    scene() { noise({ d: 0.5, vol: 0.06, from: 300, to: 1800, q: 0.7, rev: 0.4 }); },
  };
  window.__ldSfx = SFX;
  const buzz = n => { if (!demo && !reduceMotion.matches && navigator.vibrate && navigator.userActivation?.hasBeenActive) navigator.vibrate(n); };
  // the merge sparkle (Blender-rendered gold glint): a burst of glints from the merged ball; bigger for chains + jackpot
  function burst(px, py, n, big) {
    if (reduceMotion.matches) n = Math.min(n, 3);
    for (let k = 0; k < n; k++) {
      const s = document.createElement('i'); s.className = 'spark';
      const a = (k / n) * Math.PI * 2 + Math.random() * 0.6, dist = cell * (big ? 1.8 : 1.1) * (0.7 + Math.random() * 0.6);
      const size = cell * (big ? 0.95 : 0.66) * (0.65 + Math.random() * 0.6);
      s.style.cssText = `--x:${px - size / 2}px;--y:${py - size / 2}px;--dx:${Math.cos(a) * dist}px;--dy:${Math.sin(a) * dist}px;--s:${size}px;--r:${Math.random() * 90 - 45}deg;animation-delay:${Math.random() * 60}ms`;
      board.appendChild(s); setTimeout(() => s.remove(), 900);
    }
    const ring = document.createElement('i'); ring.className = 'spark-ring' + (big ? ' big' : '');
    ring.style.cssText = `--x:${px}px;--y:${py}px`; board.appendChild(ring); setTimeout(() => ring.remove(), 700);
  }
  let toastT;
  function toast(msg) {
    if (demo) return;
    const t = $('toast'); t.textContent = msg; t.hidden = false;
    t.style.animation = 'none'; t.offsetWidth; t.style.animation = '';
    clearTimeout(toastT); toastT = setTimeout(() => { t.hidden = true; }, 1700);
  }
  const say = msg => { $('live').textContent = msg; };
  function floatText(px, py, text, chain) {
    const n = document.createElement('div');
    n.className = 'plus' + (chain ? ' chain' : ''); n.textContent = text;
    n.style.setProperty('--x', px + 'px'); n.style.setProperty('--y', py + 'px');
    board.appendChild(n); setTimeout(() => n.remove(), 850);
  }

  /* ---------- core moves ---------- */
  const waitTicket = () => { if (S.pending) { say(T('Getting your leaderboard game ready…')); return true; } return false; };
  async function drop(c) {
    if (busy || S.over || waitTicket()) return;
    if (popMode) { const col = S.cols[c]; if (col.length) popBall(col[col.length - 1].id); return; }
    aim(c);
    const col = S.cols[c], v = S.cur, top = col[col.length - 1];
    if (col.length >= ROWS && !(top && top.v === v)) {
      held.classList.remove('shake'); held.offsetWidth; held.classList.add('shake');
      SFX.full(); buzz(30);
      say(T('Column {c} is full. It only takes a {v}.', { c: c + 1, v: top.v }));
      return;
    }
    if (S.log) S.log.push(c);                 // the move list the server replays
    busy = true; const t0 = performance.now(); S.moves = (S.moves || 0) + 1;
    S.cur = S.next; S.next = spawn();
    held.style.visibility = 'hidden'; ghost.hidden = true;
    SFX.release();

    const el = makeBall(v); board.appendChild(el);
    place(el, x(c), railY, true);
    el.classList.add('falling');
    let landed;
    if (col.length < ROWS) {
      landed = { id: uid++, v }; col.push(landed);
      el.dataset.id = landed.id; els.set(landed.id, el);
      place(el, x(c), y(col.length - 1));
      await wait(240); el.classList.remove('falling');
      SFX.land(col.length); buzz(8);
      paintQueue();
      held.style.visibility = '';
      await resolve([landed.id]);
    } else {
      // Full column, matching top ball: drop straight onto it and merge.
      place(el, x(c), y(col.length - 1));
      await wait(240);
      el.classList.add('absorb'); setTimeout(() => el.remove(), ms(160));
      paintQueue(); held.style.visibility = '';
      await mergeInto(top, 1, 1);
      await resolve([top.id], 1);
    }
    // never faster than one drop per 0.25 s (the leaderboard checks this too)
    const left = 250 - (performance.now() - t0); if (left > 0) await new Promise(r => setTimeout(r, left));
    afterMove();
  }

  // Merge `count` matching balls into ball b (already removed from the board): grow, score, animate.
  async function mergeInto(b, count, chain) {
    b.v += count;
    const el = els.get(b.id); paint(el, b.v);
    el.classList.remove('merged'); el.offsetWidth; el.classList.add('merged');
    const pts = b.v * 10 * count * Math.pow(2, chain - 1);
    S.score += pts;
    const p = find(b.id);
    floatText(x(p.c), y(p.i) - 4, '+' + pts, false);
    if (chain > 1) floatText(x(p.c) - 6, y(p.i) - 26, T('Chain ×{n}', { n: Math.pow(2, chain - 1) }), true);
    SFX.merge(b.v, count, chain); SFX.coins(pts);
    burst(x(p.c) + cell / 2, y(p.i) + cell / 2, 8 + Math.min(8, (chain - 1) * 3 + (count - 1) * 2), b.v >= 10);
    buzz(15);
    updateHUD(true);
    say(T('Merged into {v}. Score {s}.', { v: b.v, s: S.score }));
    if (b.v > S.made) {
      const was = S.made; S.made = b.v;
      if (b.v >= 10 && was < 10) { toast(T('Jackpot! Gold {v}', { v: b.v })); SFX.jackpot(); burst(x(p.c) + cell / 2, y(p.i) + cell / 2, 16, true); }
      else if (b.v >= 6) { toast(T('New top ball: {v}', { v: b.v })); SFX.newTop(b.v); }
    }
  }

  // Check queued balls for touching matches, merge, apply gravity, repeat until still.
  async function resolve(queue, chain = 0) {
    while (queue.length) {
      const id = queue.shift(); const p = find(id); if (!p) continue;
      const b = at(p.c, p.i);
      const nb = [[p.c - 1, p.i], [p.c + 1, p.i], [p.c, p.i - 1], [p.c, p.i + 1]]
        .filter(([c, i]) => at(c, i) && at(c, i).v === b.v).map(([c, i]) => ({ c, i }));
      if (!nb.length) continue;
      chain++;
      nb.forEach(q => { const e = els.get(at(q.c, q.i).id); place(e, x(p.c), y(p.i)); e.classList.add('absorb'); });
      await wait(150);
      nb.sort((a, z) => z.i - a.i).forEach(q => {
        const r = S.cols[q.c].splice(q.i, 1)[0]; els.get(r.id).remove(); els.delete(r.id);
      });
      await mergeInto(b, nb.length, chain);
      const moved = settleLayout();
      await wait(moved.length ? 190 : 120);
      queue = [b.id, ...moved, ...queue.filter(q => q !== b.id && !moved.includes(q))];
    }
  }

  async function popBall(id) {
    if (busy || S.pops < 1) return;
    const p = find(id); if (!p) return;
    if (S.log) S.log.push(100 + p.c * 10 + p.i);
    busy = true;
    const [b] = S.cols[p.c].splice(p.i, 1);
    const el = els.get(b.id); el.classList.add('gone'); els.delete(b.id);
    setTimeout(() => el.remove(), ms(200));
    S.pops--; setPopMode(false);
    SFX.pop(); buzz(12);
    say(T('Popped a {v} from column {c}.', { v: b.v, c: p.c + 1 }));
    await wait(120);
    const moved = settleLayout();
    if (moved.length) { await wait(190); await resolve(moved); }
    afterMove();
  }

  function canPlace(v) { return S.cols.some(col => col.length < ROWS || col[col.length - 1].v === v); }
  function afterMove() {
    while (S.score >= S.nextPopAt) {
      S.pops++; S.nextPopAt += POP_EVERY; toast(T('+1 Pop earned')); SFX.earned();
    }
    if (!canPlace(S.cur)) {
      if (S.pops > 0 || (S.swaps > 0 && canPlace(S.next))) toast(T('No room for a {v}: use Pop or Swap', { v: S.cur }));
      else S.over = true;
    }
    busy = false;
    updateHUD(); paintQueue(); aim(sel, false); save();
    if (S.over) { if (demo) setTimeout(demoRestart, 1800); else { const g = S; clearTimeout(overT); overT = setTimeout(() => { if (S === g && !demo) gameOver(); }, ms(500)); } }
  }
  let overT;
  function gameOver() {
    const top = Math.max(0, ...S.cols.flat().map(b => b.v), S.made > 4 ? S.made : 0);
    $('overScore').textContent = S.score.toLocaleString();
    $('overLine').textContent = (S.score >= best && S.score > 0 ? T('New best score!') + ' ' : T('Best: {b}.', { b: best.toLocaleString() }) + ' ') + T('Top ball: {v}.', { v: top });
    SFX.over();
    $('overBoard').hidden = true;
    $('overDlg').showModal();
    document.dispatchEvent(new CustomEvent('ld:over', { detail: { score: S.score, top, moves: S.moves || 0 } }));
  }
  function newGame() {
    clearTimeout(overT);
    S = fresh(); S.cur = spawn(); S.next = spawn();
    setPopMode(false); renderAll(); save(); say(T('New game.')); SFX.start();
    nextScene();
    document.dispatchEvent(new CustomEvent('ld:newgame'));
  }

  /* ---------- tools ---------- */
  function setPopMode(on) {
    popMode = on && S.pops > 0;
    field.classList.toggle('popmode', popMode);
    $('popBtn').setAttribute('aria-pressed', String(popMode));
    if (popMode) say(T('Pop: tap a ball to remove it, or pick a column to pop its top ball.'));
    aim(sel, true); updateHUD();
  }
  $('swapBtn').addEventListener('click', () => {
    if (demo) { leaveDemo(); return; }
    if (busy || S.swaps < 1 || S.over || waitTicket()) return;
    if (S.log) S.log.push(9);
    [S.cur, S.next] = [S.next, S.cur]; S.swaps--;
    SFX.swap(); buzz(10);
    paintQueue(); updateHUD(); aim(sel, true); save(); say(T('Swapped. Now {a}, next {b}.', { a: S.cur, b: S.next }));
  });
  $('popBtn').addEventListener('click', () => { if (demo) { leaveDemo(); return; } if (busy || waitTicket()) return; setPopMode(!popMode); SFX.arm(popMode); });
  board.addEventListener('click', e => {
    if (!popMode) return;
    const b = e.target.closest('.ball[data-id]'); if (b) popBall(+b.dataset.id);
  });
  $('soundBtn').addEventListener('click', () => {
    mode = mode === 'all' ? 'fx' : mode === 'fx' ? 'off' : 'all';
    muted = mode === 'off'; store.set(KEY + '-sound', mode);
    paintSound(); music(); SFX.tap();
    say(T(mode === 'all' ? 'Music and sounds on' : mode === 'fx' ? 'Sounds only' : 'Sound off'));
  });
  $('helpBtn').addEventListener('click', () => $('helpDlg').showModal());
  // general button taps: a soft click for every button without a sound of its own
  const OWN = '#swapBtn,#popBtn,#soundBtn,.lane';
  document.addEventListener('click', e => { const b = e.target.closest('button,a.btn'); if (b && !b.matches(OWN) && !b.disabled) SFX.tap(); }, true);
  $('newBtn').addEventListener('click', () => { if (demo) { leaveDemo('new'); return; } if (S.over || S.score === 0) newGame(); else $('newDlg').showModal(); });
  $('newYes').addEventListener('click', () => { $('newDlg').close(); newGame(); });
  $('againBtn').addEventListener('click', () => { $('overDlg').close(); newGame(); });
  document.querySelectorAll('[data-close]').forEach(b => b.addEventListener('click', () => b.closest('dialog').close()));
  document.querySelectorAll('dialog').forEach(d => d.addEventListener('click', e => { if (e.target === d && d.id !== 'overDlg') d.close(); }));
  $('helpDlg').addEventListener('close', () => store.set(KEY + '-seen', '1'));


  /* ---------- Belize scenes (scenes.json: place, area, photo credit) ---------- */
  function paintSound() {
    $('soundIc').src = 'img/ui/ic-' + (muted ? 'mute' : 'sound') + '.webp';
    $('soundLabel').textContent = T(mode === 'all' ? 'Music' : mode === 'fx' ? 'Sounds' : 'Off');
    $('soundBtn').setAttribute('aria-pressed', String(mode !== 'off'));
    $('soundBtn').setAttribute('aria-label', T('Sound: {m}. Tap to change.', { m: T(mode === 'all' ? 'music and sounds' : mode === 'fx' ? 'sounds only' : 'off') }));
  }
  /* background music: the owner's two free-licence beach tracks, alternating, only after the first tap */
  const TRACKS = ['music/tropical-beach-loop.mp3', 'music/caribbean-beach.mp3'], MUSIC_VOL = 0.15;
  let bgm = null, track = +store.get(KEY + '-track') || 0, touched = false;
  function music() {
    const want = mode === 'all' && touched && !document.hidden;
    if (!want) { if (bgm) bgm.pause(); return; }
    if (!bgm) {
      bgm = new Audio(TRACKS[track % TRACKS.length]); bgm.preload = 'auto';
      bgm.volume = MUSIC_VOL;   // owner: music lower than the effects
      // iPhone ignores audio.volume, so play the music through Web Audio with its own quiet gain
      const a = audio();
      if (a) { try { const g = a.createGain(); g.gain.value = MUSIC_VOL; a.createMediaElementSource(bgm).connect(g).connect(a.destination); bgm.volume = 1; } catch (e) { bgm.volume = MUSIC_VOL; } }
      bgm.addEventListener('ended', () => {
        track = (track + 1) % TRACKS.length; store.set(KEY + '-track', track);
        bgm.src = TRACKS[track]; bgm.play().catch(() => {});
      });
    }
    bgm.play().catch(() => {});
  }
  const firstTouch = () => { if (touched) return; touched = true; music(); };
  // iPhone/iPad: sound must be switched on inside a tap, so wake the audio on every tap (a silent blip the first time)
  let unlocked = false;
  const wakeAudio = () => {
    const a = audio(); if (!a) return;
    if (a.state !== 'running') a.resume().catch(() => {});
    if (!unlocked) { unlocked = true; try { const s = a.createBufferSource(); s.buffer = a.createBuffer(1, 1, 22050); s.connect(a.destination); s.start(0); } catch (e) {} }
  };
  ['pointerdown', 'touchend', 'keydown'].forEach(ev => document.addEventListener(ev, () => { touched = true; wakeAudio(); }, { capture: true, passive: true }));
  document.addEventListener('pointerdown', firstTouch, { capture: true });
  document.addEventListener('keydown', firstTouch, { capture: true });
  document.addEventListener('visibilitychange', music);
  let scenes = [], sceneIdx = +store.get(KEY + '-scene') || 0, front = 'A';
  const sceneUrl = sc => `img/${sc.id}-${innerHeight >= innerWidth ? 'p' : 'l'}.webp`;
  function showScene(instant) {
    if (!scenes.length) return;
    const sc = scenes[((sceneIdx % scenes.length) + scenes.length) % scenes.length];
    const url = sceneUrl(sc), img = new Image();
    img.onload = () => {
      const back = front === 'A' ? 'B' : 'A';
      const on = $('scene' + back), off = $('scene' + front);
      on.style.backgroundImage = `url("${url}")`;
      if (instant) on.style.transition = 'none';
      on.classList.add('on'); off.classList.remove('on');
      if (instant) { on.offsetWidth; on.style.transition = ''; }
      front = back;
      const nx = scenes[(sceneIdx + 1) % scenes.length]; new Image().src = sceneUrl(nx);   // warm the next one
    };
    img.src = url;
    const t = $('placeText'); t.textContent = '';
    const place = T(sc.place), area = T(sc.area);   // descriptive names in Spanish on /es/; proper names stay
    const b = document.createElement('b'); b.textContent = place; t.append(b, ' · ' + area);
    $('placeBtn').setAttribute('aria-label', T('Scene: {p}, {a}. Tap for the next place.', { p: place, a: area }));
  }
  function nextScene() {
    if (!scenes.length) return;
    sceneIdx = (sceneIdx + 1) % scenes.length; store.set(KEY + '-scene', sceneIdx); showScene();
  }
  function loadScenes() {
    fetch('scenes.json').then(r => r.json()).then(list => {
      scenes = Array.isArray(list) ? list.filter(s => /^[a-z0-9-]+$/.test(s.id)) : [];
      showScene(true);
    }).catch(() => {});
  }
  $('placeBtn').addEventListener('click', () => { nextScene(); SFX.scene(); });


  /* ---------- demo: on opening, the game plays itself (owner, 7 Dec 2026) ---------- */
  // simple player: land next to matching numbers, otherwise keep columns low
  function demoPick() {
    let bestC = -1, bestV = -1e9;
    for (let c = 0; c < COLS; c++) {
      const col = S.cols[c], i = col.length, top = col[i - 1];
      let v;
      if (i >= ROWS) { if (!top || top.v !== S.cur) continue; v = 120; }
      else {
        const m = [at(c - 1, i), at(c + 1, i), at(c, i - 1)].filter(b => b && b.v === S.cur).length;
        v = m * 100 - i * 6 + Math.random() * 8;
      }
      if (v > bestV) { bestV = v; bestC = c; }
    }
    return bestC;
  }
  async function demoLoop() {
    while (demo) {
      await new Promise(r => setTimeout(r, 480));
      if (!demo || busy || S.over || document.hidden) continue;
      const c = demoPick();
      if (c < 0) { S.over = true; setTimeout(demoRestart, 1800); continue; }
      aim(c, false);
      await new Promise(r => setTimeout(r, 260));     // let the ball slide over first, like a person aiming
      if (demo) await drop(c);
    }
  }
  function demoBoard() { S = fresh(); S.cur = spawn(); S.next = spawn(); renderAll(); }
  function demoRestart() { if (!demo) return; demoBoard(); nextScene(); }
  function startDemo() {
    saved = S;                                   // the player's own game, kept safe
    const canContinue = saved && !saved.over && saved.cols.some(c => c.length);
    demo = true; document.body.classList.add('demo');
    $('contBtn').hidden = !canContinue;
    $('playBtn').textContent = T(canContinue ? 'New game' : 'Tap to play');
    $('playBtn').classList.toggle('ghost', canContinue);
    $('attract').hidden = false;
    demoBoard(); demoLoop();
  }
  function leaveDemo(how) {
    if (!demo) return;
    if (busy) { setTimeout(() => leaveDemo(how), 60); return; }      // let the moving ball land
    const cont = how !== 'new' && !$('contBtn').hidden;
    demo = false; document.body.classList.remove('demo'); $('attract').hidden = true;
    if (cont) { S = saved; renderAll(); save(); say(T('Welcome back. Your game is ready.')); document.dispatchEvent(new CustomEvent('ld:resume')); }
    else newGame();
    if (!store.get(KEY + '-seen')) $('helpDlg').showModal();
    lanes[sel] && lanes[sel].focus({ preventScroll: true });
  }
  $('playBtn').addEventListener('click', e => { e.stopPropagation(); leaveDemo('new'); });
  $('contBtn').addEventListener('click', e => { e.stopPropagation(); leaveDemo('continue'); });
  $('attract').addEventListener('click', () => leaveDemo($('contBtn').hidden ? 'new' : 'continue'));

  /* ---------- setup ---------- */
  for (let c = 0; c < COLS; c++) {
    const g = document.createElement('div'); g.className = 'groove'; board.appendChild(g); grooves.push(g);
    const l = document.createElement('button'); l.type = 'button'; l.className = 'lane';
    l.addEventListener('click', () => { if (demo) leaveDemo(); else drop(c); });
    l.addEventListener('pointerenter', e => { if (e.pointerType === 'mouse' && !busy) aim(c); });
    l.addEventListener('focus', () => { if (!busy) aim(c); });
    lanesEl.appendChild(l); lanes.push(l);
  }
  held = makeBall(1); held.classList.add('held'); rail.appendChild(held);
  ghost = makeBall(1); ghost.classList.add('ghost');

  document.addEventListener('keydown', e => {
    if (document.querySelector('dialog[open]') || e.metaKey || e.ctrlKey || e.altKey) return;
    if (demo) { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); leaveDemo(); } return; }
    if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
      e.preventDefault(); const c = Math.max(0, Math.min(COLS - 1, sel + (e.key === 'ArrowLeft' ? -1 : 1)));
      lanes[c].focus(); aim(c);
    } else if (/^[1-5]$/.test(e.key)) { drop(+e.key - 1); }
    else if ((e.key === 'Enter' || e.key === ' ') && !(document.activeElement instanceof HTMLButtonElement)) { e.preventDefault(); drop(sel); }
    else if (e.key === 's' || e.key === 'S') $('swapBtn').click();
    else if (e.key === 'p' || e.key === 'P') $('popBtn').click();
    else if (e.key === 'Escape' && popMode) setPopMode(false);
  });
  let rt;
  const relayout = () => { clearTimeout(rt); rt = setTimeout(() => { if (busy) return relayout(); measure(); renderAll(); }, 120); };   // wait for a moving ball to land
  window.addEventListener('resize', relayout);

  $('soundBtn').setAttribute('aria-pressed', String(!muted)); paintSound();
  S = load();
  if (!S) { S = fresh(); S.cur = spawn(); S.next = spawn(); }
  measure();
  if (document.fonts) document.fonts.ready.then(() => { if (!busy) { measure(); renderAll(); } });
  window.addEventListener('load', () => { if (!busy) { measure(); renderAll(); } });
  startDemo();
  // test hook for automated checks (harmless in play)
  // leaderboard: members.js hands over the server's seed before the first move; the two opening balls are re-drawn from it
  function setSeed(seed) {
    seed = Math.floor(+seed);
    if (!(seed >= 1 && seed <= 2147483646) || demo || S.moves || S.swaps !== 3 || S.pops !== 1 || S.score) return false;
    S.made = 4; S.rs = seed; S.log = [];
    S.cur = spawn(); S.next = spawn();
    paintQueue(); aim(sel, true); save();
    return true;
  }
  window.__luckyDrop = { get state() { return S; }, drop, newGame, save, toast, leaveDemo, setSeed, get busy() { return busy; }, get demo() { return demo; } };
  loadScenes();
})();
