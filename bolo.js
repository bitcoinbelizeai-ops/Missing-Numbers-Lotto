/* "Merry Christmas from Bolo" strip on the home page (12 Dec 2026, owner picked sample B).
   Shows Dec 15-26 (Belize time, UTC-6) under the Weh Play? panel, in English or Spanish.
   Only a small picture loads; the 10 s video (media/bolo-christmas.mp4, ~1-2 MB) loads when tapped
   and plays in a full-screen sheet. The x hides it on this device for the rest of the season.
   Preview any day with ?bolo=1. Seasonal: safe to delete bolo.js + bolo.css + media/bolo-* after Christmas. */
(function () {
  'use strict';
  var FROM = '12-15', UNTIL = '12-26', HIDE_KEY = 'mn-bolo-hide';
  var last = document.getElementById('secLast');
  if (!last) return;

  var now = new Date(Date.now() - 6 * 3600 * 1000);          // Belize time, no daylight saving
  var md = ('0' + (now.getUTCMonth() + 1)).slice(-2) + '-' + ('0' + now.getUTCDate()).slice(-2);
  var year = String(now.getUTCFullYear());
  var forced = /[?&]bolo=1\b/.test(location.search);
  if (!forced && (md < FROM || md > UNTIL)) return;
  try { if (!forced && localStorage.getItem(HIDE_KEY) === year) return; } catch (e) {}

  var es = (document.documentElement.lang || '').slice(0, 2) === 'es';
  var T = es ? {
    title: '¡Feliz Navidad', from: 'de Bolo!', hint: 'Toca para verlo bailar · 10 s', cta: 'Ver',
    open: '¡Feliz Navidad de Bolo! Ver el video de 10 segundos', hide: 'Ocultar este saludo', close: 'Cerrar',
    video: 'Bolo, la bola dorada 00 con gorro de Santa, baila. Música: Coolie Rebels, Good Morning Miss Lady.'
  } : {
    title: 'Merry Christmas', from: 'from Bolo!', hint: 'Tap to watch him dance · 10 s', cta: 'Watch',
    open: 'Merry Christmas from Bolo! Watch the 10 second video', hide: 'Hide this greeting', close: 'Close',
    video: 'Bolo, the gold 00 ball in a Santa hat, dances. Music: Coolie Rebels, Good Morning Miss Lady.'
  };

  function el(tag, cls, attrs) {
    var n = document.createElement(tag);
    if (cls) n.className = cls;
    for (var k in attrs || {}) n.setAttribute(k, attrs[k]);
    return n;
  }

  var box = el('section', 'bolo', { 'aria-label': T.open });
  var btn = el('button', 'bolo-open', { type: 'button', 'aria-label': T.open, 'aria-haspopup': 'dialog' });
  var thumb = el('span', 'bolo-thumb', { 'aria-hidden': 'true' });
  thumb.appendChild(el('img', '', { src: '/media/bolo-thumb.jpg?v=1', alt: '', width: '92', height: '115', decoding: 'async' }));
  thumb.appendChild(el('span', 'bolo-play'));
  var txt = el('span', 'bolo-txt', { 'aria-hidden': 'true' });
  var h = el('span', 'bolo-h'); h.textContent = T.title;
  var em = el('span', 'bolo-from'); em.textContent = T.from;
  var p = el('span', 'bolo-hint'); p.textContent = T.hint;
  txt.appendChild(h); txt.appendChild(em); txt.appendChild(p);
  var cta = el('span', 'bolo-cta', { 'aria-hidden': 'true' }); cta.textContent = T.cta;   // wide screens only (bolo.css)
  btn.appendChild(thumb); btn.appendChild(txt); btn.appendChild(cta);
  var x = el('button', 'bolo-x', { type: 'button', 'aria-label': T.hide });
  x.textContent = '×';
  box.appendChild(btn); box.appendChild(x);
  last.insertAdjacentElement('afterend', box);

  x.addEventListener('click', function () {
    try { localStorage.setItem(HIDE_KEY, year); } catch (e) {}
    box.remove();
  });

  var dlg = null, vid = null;
  function build() {
    dlg = el('dialog', 'bolo-dlg', { 'aria-label': T.open });
    var wrap = el('div', 'bolo-frame');
    vid = el('video', '', { controls: '', playsinline: '', preload: 'none', poster: '/media/bolo-poster.jpg?v=1', 'aria-label': T.video });
    vid.src = '/media/bolo-christmas.mp4?v=1';
    var c = el('button', 'bolo-close', { type: 'button' });
    c.textContent = T.close;
    wrap.appendChild(vid);
    dlg.appendChild(wrap); dlg.appendChild(c);
    document.body.appendChild(dlg);
    c.addEventListener('click', function () { dlg.close(); });
    dlg.addEventListener('click', function (e) { if (e.target === dlg) dlg.close(); });   // tap outside
    dlg.addEventListener('close', function () { vid.pause(); vid.currentTime = 0; btn.focus(); });
  }

  btn.addEventListener('click', function () {
    if (!dlg) build();
    if (typeof dlg.showModal === 'function') dlg.showModal(); else dlg.setAttribute('open', '');
    var snd = document.getElementById('sndBtn');                   // respect the site's mute button
    vid.muted = !!(snd && snd.getAttribute('aria-pressed') === 'true');
    var pr = vid.play();
    if (pr && pr.catch) pr.catch(function () {});                  // the controls are there if autoplay is refused
  });
})();
