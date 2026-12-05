/* ---------- Special games and limited-time offers (owner, 4 Dec 2026) ----------
   data/specials.json (edited from the Admin page) lists one-off games such as the Million Dalla Jackpot.
   While one is on (from showFrom until removeAt, Belize time) a round badge sits where the four game buttons
   meet; tapping it opens a pop-up with the prize, draw time, how to play, where to buy and how to claim.
   At removeAt the badge goes away on its own, so the site is back to normal even before the daily
   "Remove expired specials" job deletes the entry from the file. Text from the file is shown with
   textContent only, and links must start with https://. */
(()=>{
  const URL_='data/specials.json',CACHE='bz-specials-v1';
  const seg=document.getElementById('gameSeg'),sheet=document.getElementById('specSheet');
  if(!seg||!sheet)return;
  const $=id=>document.getElementById(id);
  const COLORS=['magenta','teal','orange','silver'];   // none of these is a game's colour (gold, red, green, purple)
  const MON=(window.MN_ES&&MN_ES.dates.months_short)||['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
  const DAY=(window.MN_ES&&MN_ES.dates.days)||['Sunday','Monday','Tuesday','Wednesday','Thursday','Friday','Saturday'];
  // "2026-12-19T12:00" or "2026-12-19" in Belize time (UTC-6 all year) -> ms
  function bzMs(s,endOfDay){const m=/^(\d{4})-(\d{2})-(\d{2})(?:T(\d{2}):(\d{2}))?$/.exec(String(s||''));if(!m)return NaN;
    const h=m[4]!=null?+m[4]:(endOfDay?23:0),mi=m[5]!=null?+m[5]:(endOfDay?59:0);
    return Date.UTC(+m[1],+m[2]-1,+m[3],h+6,mi)}
  const bzDate=ms=>new Date(ms-6*3600e3);
  const isoOf=ms=>bzDate(ms).toISOString().slice(0,10);
  function niceTime(d){const h=d.getUTCHours(),m=d.getUTCMinutes();if(h===12&&m===0)return ES?'12:00 del mediodía':'12:00 noon';
    return ((h%12)||12)+':'+String(m).padStart(2,'0')+' '+(h<12?'am':'pm')}
  const niceDay=ms=>{const d=bzDate(ms);return DAY[d.getUTCDay()]+' '+d.getUTCDate()+' '+MON[d.getUTCMonth()]};
  // Spanish pages use the Spanish text from the file when it is there (prize_es, play_es, ...), else the English (5 Dec 2026)
  const ES=document.documentElement.lang==='es';
  const tx=(s,k)=>{const v=ES&&String(s[k+'_es']||'').trim();return v||s[k]};
  const safeLink=u=>/^https:\/\/[^\s"'<>]+$/i.test(String(u||''))?String(u):'';

  let list=[];
  try{const c=JSON.parse(localStorage.getItem(CACHE)||'null');if(c&&Array.isArray(c.specials))list=c.specials}catch(e){}

  function active(now){
    return list.filter(s=>{if(!s||!s.name)return false;
      const from=s.showFrom?bzMs(s.showFrom):-Infinity,until=bzMs(s.removeAt,true);
      return now>=from&&(isNaN(until)||now<until)})
      .sort((a,b)=>(bzMs(a.drawAt)||0)-(bzMs(b.drawAt)||0))}
  // where the special is at: before draw day, draw day, or drawn (with or without the winning number)
  function phase(s,now){const at=bzMs(s.drawAt);if(isNaN(at))return 'on';
    if(now>=at)return String(s.result||'').trim()?'result':'drawn';
    return isoOf(now)===isoOf(at)?'today':'soon'}
  function tag(s,now){const p=phase(s,now),at=bzMs(s.drawAt);
    if(p==='result')return 'Result';if(p==='drawn')return 'Drawn';if(p==='today')return 'Today';
    if(isNaN(at))return 'Special';const d=bzDate(at);return MON[d.getUTCMonth()]+' '+d.getUTCDate()}

  /* ---- the badge ---- */
  const badge=document.createElement('button');badge.type='button';badge.className='spec-badge';badge.hidden=true;
  badge.setAttribute('aria-haspopup','dialog');badge.setAttribute('aria-controls','specSheet');
  badge.innerHTML='<span class="spec-coin" aria-hidden="true"><span class="spec-face"><b class="spec-amt"></b></span></span><span class="spec-tag" aria-hidden="true"></span>';
  seg.appendChild(badge);

  let shown=[],timer=0;
  function paint(){
    clearTimeout(timer);const now=Date.now();shown=active(now);
    const s=shown[0];seg.classList.toggle('has-spec',!!s);
    if(!s){badge.hidden=true;if(!sheet.hidden)$('spClose').click();return}
    badge.hidden=false;badge.dataset.color=COLORS.includes(s.color)?s.color:'magenta';
    const amt=String(s.badge||'★').slice(0,5);badge.querySelector('.spec-amt').textContent=amt;
    badge.querySelector('.spec-amt').classList.toggle('long',amt.length>3);
    badge.querySelector('.spec-tag').textContent=tag(s,now);
    const at=bzMs(s.drawAt);
    badge.setAttribute('aria-label','Special game: '+s.name+(isNaN(at)?'':(now<at?', draw '+niceDay(at):', drawn '+niceDay(at)))+'. Tap for details.');
    if(!sheet.hidden)fill();
    // repaint at the next change: midnight, the draw, or the removal time (and at least every 10 minutes)
    const marks=[at,bzMs(s.removeAt,true),...shown.map(x=>x.showFrom?bzMs(x.showFrom):NaN)].filter(t=>t>now);
    const nextMid=bzMs(isoOf(now+864e5));marks.push(nextMid,now+6e5);
    timer=setTimeout(paint,Math.max(1000,Math.min(...marks)-now+500));
  }

  /* ---- the pop-up ---- */
  const el=(tag,cls,text)=>{const n=document.createElement(tag);if(cls)n.className=cls;if(text!=null)n.textContent=text;return n};
  function block(title,text){if(!String(text||'').trim())return null;const w=el('div','sp-sec');w.appendChild(el('h3',null,title));w.appendChild(el('p',null,String(text).trim()));return w}
  function card(s,now){
    const box=el('article','sp-card');box.dataset.color=COLORS.includes(s.color)?s.color:'magenta';
    const head=el('div','sp-top');
    const coin=el('span','spec-coin sp-coin');coin.setAttribute('aria-hidden','true');const face=el('span','spec-face');const b=el('b','spec-amt',String(s.badge||'★').slice(0,5));
    if(b.textContent.length>3)b.classList.add('long');face.appendChild(b);coin.appendChild(face);head.appendChild(coin);
    const txt=el('div','sp-head');txt.appendChild(el('h2','sp-name',s.name));
    const meta=[tx(s,'prize'),tx(s,'price')].filter(Boolean).join(' · ');if(meta)txt.appendChild(el('p','sp-meta',meta));
    head.appendChild(txt);box.appendChild(head);
    const at=bzMs(s.drawAt),p=phase(s,now);
    if(!isNaN(at)){
      const when=el('div','sp-when');
      if(p==='result'){
        when.appendChild(el('span','sp-when-lbl','Winning number · '+niceDay(at)));
        const balls=el('div','sp-balls');String(s.result).trim().split('').forEach(ch=>{if(/\s|-/.test(ch))return;const t=el('span','tile');t.appendChild(el('span',null,ch));balls.appendChild(t)});
        balls.setAttribute('role','img');balls.setAttribute('aria-label','Winning number '+String(s.result).trim());when.appendChild(balls);
      }else if(p==='drawn'){
        when.appendChild(el('span','sp-when-lbl','Drawn '+niceDay(at)+' · '+niceTime(bzDate(at))));
        when.appendChild(el('b','sp-when-big','Winning number coming soon'));
      }else{
        const days=Math.round((bzMs(isoOf(at))-bzMs(isoOf(now)))/864e5);
        when.appendChild(el('span','sp-when-lbl','Draw'));
        when.appendChild(el('b','sp-when-big',p==='today'?'Today · '+niceTime(bzDate(at)):niceDay(at)+' · '+niceTime(bzDate(at))));
        when.appendChild(el('span','sp-when-sub',p==='today'?'Last chance to buy a ticket':(days===1?'Tomorrow':'In '+days+' days')));
      }
      box.appendChild(when)}
    [['How to play',tx(s,'play')],['Where to buy',tx(s,'where')],['How to claim',tx(s,'claim')],['Good to know',tx(s,'extra')]].forEach(([t,v])=>{const n=block(t,v);if(n)box.appendChild(n)});
    const href=safeLink(s.link);
    if(href&&p!=='result'&&p!=='drawn'){const a=el('a','sp-go',tx(s,'linkText')||'More details');a.href=href;a.target='_blank';a.rel='noopener noreferrer';
      a.insertAdjacentHTML('beforeend','<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 17 17 7M9 7h8v8"/></svg>');box.appendChild(a)}
    return box}
  function fill(){const list=$('spList'),now=Date.now();list.textContent='';
    if(!shown.length){list.appendChild(el('p','sheet-none','No special games right now.'));return}
    shown.forEach(s=>list.appendChild(card(s,now)))}
  let opener=null;
  function open(){opener=document.activeElement;fill();sheet.hidden=false;const inn=sheet.querySelector('.sheet-in');inn.scrollTop=0;
    inn.classList.remove('up');void inn.offsetWidth;inn.classList.add('up');$('spClose').focus({preventScroll:true})}
  function close(){if(sheet.hidden)return;sheet.hidden=true;if(opener&&opener.focus)opener.focus({preventScroll:true})}
  badge.addEventListener('click',e=>{e.stopPropagation();open()});
  $('spClose').addEventListener('click',close);
  sheet.addEventListener('click',e=>{if(e.target===sheet)close()});
  document.addEventListener('keydown',e=>{if(e.key==='Escape'&&!sheet.hidden){e.stopPropagation();close()}},true);

  /* ---- load ---- */
  async function refresh(){try{const r=await fetch(URL_,{cache:'no-cache'});if(!r.ok)return;const j=await r.json();
    if(j&&Array.isArray(j.specials)){list=j.specials;try{localStorage.setItem(CACHE,JSON.stringify({specials:list}))}catch(e){}paint()}}catch(e){}}
  paint();refresh();
  document.addEventListener('visibilitychange',()=>{if(document.visibilityState==='visible'){paint();refresh()}});
})();
