/* Lucky Drop members leaderboard (7 Dec 2026).
   Uses the site's own member sign-in: same Supabase project and the same saved session ('mn-auth'),
   so a member signed in on missingnumbers.bz is signed in here too.
   Server side: supabase/lucky-drop.sql (ld_start / ld_finish / ld_board). Guests can play and read the board. */
(() => {
  'use strict';
  const CFG = window.MN_SUPABASE || {};
  const $ = id => document.getElementById(id);
  const G = () => window.__luckyDrop;
  const T = (s, v) => (window.__ldT ? window.__ldT(s, v) : s);   // Spanish on /es/lucky-drop/ (see game.js)
  const HOME = document.documentElement.lang === 'es' ? '/es/' : '/';
  let sb = null, member = null, period = 'week', ready = false;

  // same ball look as the board (palette from game.js via a tiny painted clone)
  function miniBall(v) {
    const src = document.querySelector('#nowBall');
    const el = src.cloneNode(true); el.removeAttribute('id'); el.classList.remove('q-ball');
    // repaint with the right colours by asking the game's own painter through a hidden drop-in
    const tmp = window.__ldPaint; if (tmp) tmp(el, v); else el.querySelector('span').textContent = v;
    return el;
  }

  function whenLibrary(cb) {
    let n = 0;
    (function wait() {
      if (window.supabase && window.supabase.createClient) return cb(true);
      if (++n > 100) return cb(false);
      setTimeout(wait, 100);
    })();
  }

  async function loadMember() {
    member = null;
    const { data: { session } } = await sb.auth.getSession();
    if (!session || !session.user) return;
    const { data } = await sb.from('profiles').select('nickname,age_range').eq('id', session.user.id).maybeSingle();
    if (data && data.nickname && data.age_range) member = { id: session.user.id, nickname: data.nickname };
  }

  // a member's game needs a server ticket from the start, so it can count on the board
  let asking = null;                          // the game a ticket is being fetched for (one request at a time)
  async function ensureTicket() {
    const g = G(); if (!g || !member || g.demo) return;
    const S = g.state;
    if (S.ticket || S.over || asking === S) return;
    if ((S.moves || 0) > 0) return;          // game was already under way before sign-in: not eligible
    asking = S;
    S.pending = true;                          // the game holds the first move until the seed is here (a moment)
    const giveUp = setTimeout(() => { S.pending = false; }, 8000);
    try {
      for (let i = 0; i < 2; i++) {
        // stop if the player moved on to another game, or this one already has a ticket
        if (g.state !== S || S.ticket || g.demo) return;
        const { data, error } = await sb.rpc('ld_start');
        if (!error && data && data.id) {
          // the server's seed decides every ball from here, so ld_finish can replay the game
          if (g.state === S && !S.ticket) {
            S.pending = false;
            if (g.setSeed(data.seed)) { S.ticket = data.id; S.saved = false; S.noTicket = false; g.save(); }
          }
          return;
        }
        if (i === 0) await new Promise(r => setTimeout(r, 3200));
      }
      if (g.state === S && !S.ticket) S.noTicket = true;   // the leaderboard couldn't be reached when this game began
    } finally { clearTimeout(giveUp); S.pending = false; if (asking === S) asking = null; }
  }

  async function finish(detail) {
    const g = G(); const S = g.state; const line = $('overBoard');
    if (!sb) return;
    if (!member) {
      // guest (8 Dec 2026): show where this score would land this week, and invite them to join so the next one counts
      line.hidden = false; line.textContent = T('Members get on the Leaders board. Sign in or join free from the home page.');
      const score = S.score || 0;
      if (score <= 0 || G().demo) return;
      const { data, error } = await sb.rpc('ld_board', { p_period: 'week', p_limit: 20 });
      if (error || !Array.isArray(data) || G().state !== S) return;
      const rank = data.filter(r => (r.score | 0) > score).length + 1;
      if (rank > 20) return;
      line.textContent = '';
      const b = document.createElement('b');
      b.textContent = T('{s} points would be #{r} on the board this week!', { s: fmt(score), r: rank });
      const a = document.createElement('a'); a.href = HOME + '#join'; a.className = 'over-join';
      a.textContent = T('Join free so your next game counts');
      line.append(b, document.createElement('br'), a);
      return;
    }
    if (S.saved) { line.hidden = false; line.textContent = T('This game is already on the board.'); return; }
    if (!S.ticket || !Array.isArray(S.log)) {
      line.hidden = false;
      line.textContent = T(S.noTicket ? 'We couldn\'t reach the leaderboard when this game began, so it isn\'t on the board. Your next game counts!'
                                      : 'This game started before you signed in, so it isn\'t on the board. Your next game counts!');
      return;
    }
    line.hidden = false; line.textContent = T('Saving your score…');
    // only the moves are sent: the server replays them and works out the score itself
    const { data, error } = await sb.rpc('ld_finish', { p_game: S.ticket, p_log: S.log });
    if (error) { line.textContent = T('Score not saved: {m}', { m: error.message ? T(error.message) : T('please try again later') }); return; }
    const r = Array.isArray(data) ? data[0] : data;
    // no row back = the server's replay didn't accept this game (it keeps count; 3 tries per game)
    if (!r) { line.textContent = T('Score not accepted. Your next game counts!'); return; }
    S.saved = true; g.save();
    line.textContent = T('Saved: {s} points! You\'re #{w} this week and #{a} of all time.', { s: fmt(r.score), w: r.rank_week, a: r.rank_all });
  }

  /* ---------- board dialog ---------- */
  function fmt(n) { return Number(n || 0).toLocaleString(); }
  async function showBoard() {
    const list = $('lbList'); list.textContent = '';
    const wait = document.createElement('li'); wait.className = 'lb-empty'; wait.textContent = T('Loading the leaders…'); list.appendChild(wait);
    paintFoot();
    if (!sb) { wait.textContent = T(ready ? 'The leaderboard can\'t load right now. Check your connection.' : 'Loading the leaders…'); return; }
    const { data, error } = await sb.rpc('ld_board', { p_period: period, p_limit: 20 });
    list.textContent = '';
    if (error) { const li = document.createElement('li'); li.className = 'lb-empty'; li.textContent = T('The leaderboard can\'t load right now. Please try again.'); list.appendChild(li); return; }
    if (!data || !data.length) {
      const li = document.createElement('li'); li.className = 'lb-empty';
      li.textContent = T(period === 'week' ? 'No scores yet this week. Be the first!' : 'No scores yet. Be the first!');
      list.appendChild(li); return;
    }
    data.forEach(r => {
      const li = document.createElement('li'); li.className = 'lb-row' + (r.is_me ? ' me' : '');
      const rk = document.createElement('span'); rk.className = 'lb-rank';
      if (r.rank <= 3) { const m = document.createElement('img'); m.src = `img/ui/medal-${r.rank}.webp`; m.alt = '#' + r.rank; m.width = 34; m.height = 34; rk.appendChild(m); }
      else rk.textContent = r.rank;
      const nm = document.createElement('span'); nm.className = 'lb-name'; nm.textContent = r.nickname;
      if (r.is_me) { const y = document.createElement('small'); y.textContent = T('You'); nm.appendChild(y); }
      const ball = miniBall(r.top_ball); ball.setAttribute('aria-hidden', 'true'); ball.title = T('Top ball: {v}', { v: r.top_ball });
      const sc = document.createElement('span'); sc.className = 'lb-score'; sc.textContent = fmt(r.score);
      li.setAttribute('aria-label', T('Rank {r}, {n}{me}, {s} points, top ball {t}', { r: r.rank, n: r.nickname, me: r.is_me ? T(' (you)') : '', s: fmt(r.score), t: r.top_ball }));
      li.append(rk, nm, ball, sc); list.appendChild(li);
    });
  }
  function paintFoot() {
    const f = $('lbFoot'); f.textContent = '';
    const p = document.createElement('p'); p.style.margin = '0';
    if (member) {
      const b = document.createElement('b'); b.textContent = member.nickname;
      p.append(T('Playing as') + ' ', b, T('. Your best game counts. The week starts Monday.'));
      f.appendChild(p);
    } else {
      p.textContent = T('Anyone can play. Members (free) get their name on the board.');
      const a = document.createElement('a'); a.className = 'btn'; a.href = HOME + '#signin'; a.textContent = T('Sign in or join');
      a.style.textDecoration = 'none'; a.style.textAlign = 'center';
      f.append(p, a);
    }
  }
  function openBoard() {
    const d = $('lbDlg'); if (!d.open) d.showModal(); showBoard();
  }
  document.querySelectorAll('#lbDlg [role="tab"]').forEach(t => t.addEventListener('click', () => {
    period = t.dataset.period;
    document.querySelectorAll('#lbDlg [role="tab"]').forEach(x => x.setAttribute('aria-selected', String(x === t)));
    showBoard();
  }));
  $('boardBtn').addEventListener('click', openBoard);
  $('overLeaders').addEventListener('click', () => { $('overDlg').close(); openBoard(); });

  document.addEventListener('ld:newgame', () => { if (member) ensureTicket(); });
  document.addEventListener('ld:resume', () => { if (member) ensureTicket(); });
  document.addEventListener('ld:over', e => { finish(e.detail); });

  whenLibrary(async ok => {
    ready = true;
    if (!ok || !CFG.url || !CFG.key) return;
    let base; try { base = new URL(String(CFG.url).trim()).origin; } catch (e) { base = String(CFG.url).trim(); }
    sb = window.supabase.createClient(base, String(CFG.key).trim(),
      { auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: false, storageKey: 'mn-auth' } });
    try { await loadMember(); } catch (e) { member = null; }
    if (member) ensureTicket();
    if ($('lbDlg').open) showBoard();
    sb.auth.onAuthStateChange(async () => { try { await loadMember(); } catch (e) { member = null; } });
  });
})();
