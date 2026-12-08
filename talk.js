/* ---------- Like + Comments on the draw shown in "Weh Play?" ----------
   Anyone can see the counts and read comments; only signed-in members can post.
   Likes (8 Dec 2026): anyone can like, no account needed: once per phone, using a random id saved on this
   device (supabase/guest-likes-2026-12-08.sql). Members' likes count with their account as before.
   Everything goes through the checked database functions in supabase/talk.sql (talk_*).
   Comment text is always shown with textContent, never as HTML. */
(function(){
'use strict';
const $=id=>document.getElementById(id);
const row=$('talkRow'),sheet=$('talkSheet');
if(!row||!sheet)return;
const CFG=window.MN_SUPABASE||{};
// no accounts on this copy of the site: no row (decided before results draw, so nothing jumps)
if(!CFG.url||/PASTE/.test(CFG.url)||!CFG.key||/PASTE/.test(CFG.key)){row.hidden=true;return}

const likeBtn=$('talkLike'),openBtn=$('talkOpen'),likeN=$('talkLikeN'),comN=$('talkComN');
const list=$('tkList'),empty=$('tkEmpty'),more=$('tkMore'),form=$('tkForm'),text=$('tkText'),postBtn=$('tkPost'),msgEl=$('tkMsg'),countEl=$('tkCount');
const EMOJI=['🍀','🙌','🔥','😭','🎉','🙏','🤞','💰'];
const MAX=280;
// same drawn heart as the Like button on the card (fixed markup, no user text)
const HEART='<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 20.5s-7.5-4.6-9.3-9.2C1.4 7.9 3.6 4.5 7 4.5c2 0 3.6 1.1 5 3 1.4-1.9 3-3 5-3 3.4 0 5.6 3.4 4.3 6.8-1.8 4.6-9.3 9.2-9.3 9.2z"/></svg>';
const acct=()=>window.bzAcct;
const client=()=>acct()&&acct().client();
const member=()=>acct()&&acct().member();
const toast=t=>window.bzToast?window.bzToast(t):0;
const msg=(t,k)=>{msgEl.textContent=t||'';msgEl.className='ac-msg'+(k?' '+k:'')};
function explain(e){const m=(e&&(e.message||String(e)))||'Something went wrong';
  if(/fetch|network|failed to load|load failed/i.test(m))return 'No connection. Check your internet and try again.';
  if(/JWT|token/i.test(m))return 'Please sign in again.';
  if(/schema cache|does not exist/i.test(m))return 'Comments aren\'t switched on yet.';
  return m.replace(/^.*?ERROR:\s*/,'')}

let draw=null,sheetDraw=null,counts={},pendingLike=null,opener=null,oldest=null,busyLike=false,loadSeq=0,isAdmin=false;
// guest likes: off until the database part is installed (then turned on by the first counts answer)
let guestOK=true;
const missingFn=e=>!!e&&(e.code==='PGRST202'||/schema cache|does not exist|Could not find the function/i.test(e.message||''));
function guestId(){
  const K='mn-guest-id';let v='';try{v=localStorage.getItem(K)||''}catch(e){}
  if(!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(v)){
    v=(crypto.randomUUID?crypto.randomUUID():'10000000-1000-4000-8000-100000000000'.replace(/[018]/g,c=>(c^crypto.getRandomValues(new Uint8Array(1))[0]&15>>c/4).toString(16)));
    try{localStorage.setItem(K,v)}catch(e){}}
  return v}

/* ---------- the row on the card ---------- */
function showCounts(){
  const c=draw&&counts[draw.id];
  const likes=c?c.likes:0,coms=c?c.comments:0,liked=!!(c&&c.liked&&(member()||guestOK));
  likeN.textContent=likes>0?String(likes):'';comN.textContent=coms>0?String(coms):'';
  likeBtn.setAttribute('aria-pressed',liked);likeBtn.classList.toggle('on',liked);
  likeBtn.setAttribute('aria-label',(liked?'You like this draw':'Like this draw')+(likes?', '+likes+(likes===1?' like':' likes'):''));
  openBtn.setAttribute('aria-label','Comments on this draw'+(coms?', '+coms:''));
}
function setDraw(){
  const d=window.bzDraw;
  const usable=!!(d&&!d.nodraw);
  row.classList.toggle('off',!usable);              // keeps its space so the page doesn't jump
  likeBtn.disabled=openBtn.disabled=!usable;
  const changed=(d&&d.id)!==(draw&&draw.id);
  draw=usable?d:null;
  showCounts();
  if(changed&&draw)loadCounts();
  // a new result while the sheet is open: keep the sheet (and anything being typed) on the draw it opened for
  if(changed&&!sheet.hidden&&sheetDraw&&draw&&draw.id!==sheetDraw.id)$('tkSub').textContent='A newer draw is in. Close this to see it.';
}
let countTimer=0;
function loadCounts(){clearTimeout(countTimer);countTimer=setTimeout(fetchCounts,120)}
async function fetchCounts(){
  const sb=client();if(!sb||!draw)return;const id=draw.id;
  // a guest sends this phone's guest id so their own like shows; a member's like comes with their account
  let {data,error}=await sb.rpc('talk_counts',member()||!guestOK?{p_ids:[id]}:{p_ids:[id],p_device:guestId()});
  // guest likes aren't installed in the database yet: ask the old way, and likes stay members-only
  if(missingFn(error)&&guestOK&&!member()){guestOK=false;({data,error}=await sb.rpc('talk_counts',{p_ids:[id]}))}
  // the database part (supabase/talk.sql) isn't installed yet: hide the row instead of showing an error
  if(missingFn(error)){row.hidden=true;closeSheet();return}
  if(error||!Array.isArray(data))return;
  data.forEach(r=>{counts[r.draw_id]={likes:r.likes|0,comments:r.comments|0,liked:!!r.liked}});
  if(!data.length)counts[id]={likes:0,comments:0,liked:false};
  if(draw&&draw.id===id)showCounts();
}

async function doLike(){
  if(!draw||busyLike)return;
  const sb=client();
  if(!sb){toast(acct()&&acct().offline()?'Likes need an internet connection.':'One moment, still connecting…');return}
  const guest=!member();
  if(guest&&!guestOK){pendingLike={id:draw.id,at:Date.now()};acct().open();return}
  busyLike=true;const id=draw.id,c=counts[id]||{likes:0,comments:0,liked:false};
  // show it at once, then confirm with the server
  const was={...c};c.liked=!c.liked;c.likes=Math.max(0,c.likes+(c.liked?1:-1));counts[id]=c;showCounts();
  likeBtn.classList.remove('pop');if(c.liked){void likeBtn.offsetWidth;likeBtn.classList.add('pop')}
  const {data,error}=await sb.rpc(guest?'talk_guest_like':'talk_like',guest?{p_draw:id,p_device:guestId()}:{p_draw:id});busyLike=false;
  // guest likes aren't installed yet: undo, and ask them to sign in like before
  if(guest&&missingFn(error)){guestOK=false;counts[id]=was;showCounts();pendingLike={id,at:Date.now()};acct().open();return}
  // signed in but the account isn't finished yet: finish it, then the like goes through with the account
  if(guest&&/with your account/i.test((error&&error.message)||'')){counts[id]=was;showCounts();pendingLike={id,at:Date.now()};acct().open();return}
  if(error){counts[id]=was;showCounts();toast(explain(error));return}
  const r=Array.isArray(data)?data[0]:data;if(r){c.liked=!!r.liked;c.likes=r.likes|0;showCounts()}
}
likeBtn.addEventListener('click',doLike);
openBtn.addEventListener('click',openSheet);

/* ---------- the sheet ---------- */
const fmtDay=iso=>{const [y,m,d]=iso.split('-').map(Number);return new Date(y,m-1,d).toLocaleDateString(undefined,{weekday:'short',day:'numeric',month:'short'})};
function ago(ts){const s=Math.max(0,(Date.now()-new Date(ts).getTime())/1000);
  if(s<60)return 'now';if(s<3600)return Math.floor(s/60)+' min';if(s<86400)return Math.floor(s/3600)+' h';
  return new Date(ts).toLocaleDateString(undefined,{day:'numeric',month:'short'})}

function openSheet(){
  if(!draw)return;
  sheetDraw=draw;
  opener=document.activeElement;sheet.hidden=false;
  const inn=sheet.querySelector('.sheet-in');inn.classList.remove('up');void inn.offsetWidth;inn.classList.add('up');
  $('tkTitle').textContent=sheetDraw.label+' · '+fmtDay(sheetDraw.date);
  $('tkSub').textContent='Talk about this draw';
  msg('');drawCompose();loadList(false);
  setTimeout(()=>$('tkClose').focus({preventScroll:true}),60);
}
function closeSheet(){if(sheet.hidden)return;sheet.hidden=true;if(opener&&opener.focus)opener.focus({preventScroll:true})}
$('tkClose').addEventListener('click',closeSheet);
sheet.addEventListener('click',e=>{if(e.target===sheet)closeSheet()});
document.addEventListener('keydown',e=>{
  if(e.key!=='Escape'||sheet.hidden)return;
  const ac=$('acctSheet');if(ac&&!ac.hidden)return;   // the account sheet on top closes first
  closeSheet()},true);   // capture: runs before app.js hides the account sheet

function drawCompose(){const m=!!member();$('tkCompose').hidden=!m;$('tkJoin').hidden=m}
$('tkJoinUp').addEventListener('click',()=>acct()&&acct().open('up'));
$('tkJoinIn').addEventListener('click',()=>acct()&&acct().open('in'));

async function loadList(older){
  const sb=client();
  if(!sb){list.textContent='';empty.hidden=false;empty.textContent=acct()&&acct().offline()?'Comments need an internet connection.':'Connecting…';more.hidden=true;return}
  if(!older){oldest=null;list.setAttribute('aria-busy','true');if(!list.children.length){empty.hidden=false;empty.textContent='Loading comments…'}}
  if(!sheetDraw)return;const seq=++loadSeq,id=sheetDraw.id;
  let {data,error}=await sb.rpc('talk_list',{p_draw:id,p_before:older?oldest:null});
  // the site owner also sees hidden and reported comments for this draw, with Hide / Show / Suspend
  if(!error&&isAdmin&&!older){const a=await sb.rpc('admin_comments',{p_flagged_only:true,p_draw:id});
    if(!a.error&&a.data){const flag=new Map(a.data.map(r=>[r.id,r]));
      data=(data||[]).map(c=>Object.assign(c,{admin:flag.get(c.id)||{id:c.id,hidden:false,report_count:0}}));
      a.data.filter(r=>r.hidden).forEach(r=>data.push({id:r.id,nickname:r.nickname,body:r.body,created_at:r.created_at,likes:0,admin:r}));
      const uids=new Map(a.data.map(r=>[r.id,r.user_id]));data.forEach(c=>{if(c.admin&&!c.admin.user_id)c.admin.user_id=uids.get(c.id)})}}
  if(seq!==loadSeq||!sheetDraw||sheetDraw.id!==id)return;
  list.removeAttribute('aria-busy');
  if(error){empty.hidden=false;empty.textContent=explain(error);return}
  if(!older)list.textContent='';
  (data||[]).forEach(c=>list.appendChild(item(c)));
  const shown=(data||[]).filter(c=>!(c.admin&&c.admin.hidden));
  if(shown.length)oldest=shown[shown.length-1].id;
  more.hidden=!(shown.length>=30);
  empty.hidden=list.children.length>0;empty.textContent='No comments yet. Be the first!';
  if(!older){const c=counts[id]||(counts[id]={likes:0,comments:0,liked:false});if(!more.hidden)return;c.comments=list.querySelectorAll('.tk-item:not(.hid)').length;showCounts()}
}
more.addEventListener('click',()=>loadList(true));

// two taps to confirm (Report, Delete): the first tap arms the button for 4 seconds
function arm(btn,label,armed,fn){let t=0;btn.textContent=label;
  btn.addEventListener('click',()=>{if(btn.dataset.armed){clearTimeout(t);delete btn.dataset.armed;fn();return}
    btn.dataset.armed='1';btn.textContent=armed;t=setTimeout(()=>{delete btn.dataset.armed;btn.textContent=label},4000)})}

function item(c){
  const li=document.createElement('li');li.className='tk-item';li.dataset.id=c.id;
  const av=document.createElement('span');av.className='tk-av';av.setAttribute('aria-hidden','true');av.textContent=String(c.nickname||'?').charAt(0).toUpperCase();
  const box=document.createElement('div');box.className='tk-box';
  const meta=document.createElement('p');meta.className='tk-meta';
  const nick=document.createElement('b');nick.textContent=c.nickname||'member';
  const when=document.createElement('time');when.dateTime=c.created_at;when.textContent=ago(c.created_at);
  meta.append(nick,when);
  const body=document.createElement('p');body.className='tk-text';body.textContent=c.body;
  const acts=document.createElement('div');acts.className='tk-acts';
  const lk=document.createElement('button');lk.type='button';lk.className='tk-act tk-lk';
  const paint=(on,n)=>{lk.classList.toggle('on',on);lk.setAttribute('aria-pressed',on);lk.textContent='';lk.insertAdjacentHTML('afterbegin',HEART);lk.append(n>0?String(n):'Like');lk.setAttribute('aria-label',(on?'Unlike':'Like')+' comment by '+(c.nickname||'member')+(n?', '+n+' likes':''))};
  let on=!!c.liked,n=c.likes|0;paint(on,n);
  lk.addEventListener('click',async()=>{
    if(!member()){acct().open();return}
    const prev=[on,n];on=!on;n=Math.max(0,n+(on?1:-1));paint(on,n);
    const {data,error}=await client().rpc('talk_like_comment',{p_id:c.id});
    if(error){[on,n]=prev;paint(on,n);toast(explain(error));return}
    const r=Array.isArray(data)?data[0]:data;if(r){on=!!r.liked;n=r.likes|0;paint(on,n)}});
  acts.appendChild(lk);
  const side=document.createElement('button');side.type='button';side.className='tk-act';
  if(c.mine){
    arm(side,'Delete','Tap to delete',async()=>{side.disabled=true;
      const {error}=await client().rpc('talk_delete',{p_id:c.id});
      if(error){side.disabled=false;toast(explain(error));return}
      li.remove();bump(-1);empty.hidden=list.children.length>0});
  }else if(c.reported){side.textContent='Reported';side.disabled=true}
  else{
    arm(side,'Report','Tap to report',async()=>{
      if(!member()){acct().open();side.textContent='Report';return}
      side.disabled=true;const {error}=await client().rpc('talk_report',{p_id:c.id});
      if(error){side.disabled=false;side.textContent='Report';toast(explain(error));return}
      side.textContent='Reported';toast('Thanks. We\'ll take a look.')});
  }
  side.setAttribute('aria-label',side.textContent+' comment by '+(c.nickname||'member'));
  acts.appendChild(side);
  if(c.admin)adminTools(c,li,meta,acts);
  box.append(meta,body,acts);li.append(av,box);return li;
}
function adminTools(c,li,meta,acts){
  const a=c.admin;
  const tag=document.createElement('span');tag.className='tk-flag';meta.appendChild(tag);
  const paint=()=>{li.classList.toggle('hid',!!a.hidden);
    tag.textContent=a.hidden?(a.hidden_by==='author'?'Deleted by author':'Hidden'+(a.hidden_by==='reports'?' by reports':'')):(a.report_count?a.report_count+' report'+(a.report_count>1?'s':''):'');
    tag.hidden=!tag.textContent;hide.textContent=a.hidden?'Show again':'Hide'};
  const hide=document.createElement('button');hide.type='button';hide.className='tk-act tk-admin';
  hide.addEventListener('click',async()=>{hide.disabled=true;const want=!a.hidden;
    const {error}=await client().rpc('admin_comment_hide',{p_id:c.id,p_hide:want});hide.disabled=false;
    if(error){toast(explain(error));return}a.hidden=want;a.hidden_by=want?'admin':null;if(!want)a.report_count=0;paint();bump(want?-1:1)});
  acts.appendChild(hide);
  if(a.user_id&&!c.mine){const sus=document.createElement('button');sus.type='button';sus.className='tk-act tk-admin';
    arm(sus,'Suspend','Tap to suspend',async()=>{sus.disabled=true;
      const {error}=await client().rpc('admin_suspend',{target:a.user_id,suspend:true});
      if(error){sus.disabled=false;sus.textContent='Suspend';toast(explain(error));return}
      sus.textContent='Suspended';toast(c.nickname+' is suspended. Undo on the members list in Supabase.')});
    acts.appendChild(sus)}
  paint();
}
function bump(d){const sd=sheetDraw||draw;if(!sd)return;const c=counts[sd.id]||(counts[sd.id]={likes:0,comments:0,liked:false});c.comments=Math.max(0,c.comments+d);showCounts()}

/* ---------- writing ---------- */
const emo=$('tkEmoji');
EMOJI.forEach(e=>{const b=document.createElement('button');b.type='button';b.className='tk-emo';b.textContent=e;b.setAttribute('aria-label','Add '+e);
  b.addEventListener('click',()=>{const s=text.selectionStart??text.value.length,en=text.selectionEnd??s;
    if([...text.value].length+[...e].length>MAX)return;
    text.value=text.value.slice(0,s)+e+text.value.slice(en);const p=s+e.length;
    text.focus({preventScroll:true});text.setSelectionRange(p,p);onInput()});
  emo.appendChild(b)});
// local checks match the server's, so people get the message straight away
function localProblem(v){
  if(!v.trim())return 'Write something first.';
  if([...v].length>MAX)return 'Please keep it to 280 characters.';
  if(/https?:|www\.|\b(wa|t)\.me\b|\bbit\.ly\b/i.test(v)||/\b[a-z0-9-]+\.(com|net|org|bz|io|co|me|ly|info|xyz|link)\b/.test(v))return 'Links aren\'t allowed in comments.';
  if(/[a-z0-9._%+-]+@[a-z0-9-]+\./i.test(v))return 'Email addresses aren\'t allowed in comments.';
  if(/\d{7,}/.test(v)||/(^|[^\d])\d{3}[ .-]?\d{4}(?!\d)/.test(v)||/\+\s?501/.test(v))return 'Phone numbers aren\'t allowed in comments.';
  return '';
}
function onInput(){const n=[...text.value].length;countEl.textContent=n+' / '+MAX;countEl.classList.toggle('near',n>250);
  text.style.height='auto';text.style.height=Math.min(text.scrollHeight,120)+'px';if(msgEl.classList.contains('bad'))msg('')}
text.addEventListener('input',onInput);
text.addEventListener('keydown',e=>{if(e.key==='Enter'&&!e.shiftKey&&!e.isComposing&&matchMedia('(hover:hover)').matches){e.preventDefault();form.requestSubmit()}});
form.addEventListener('submit',async e=>{e.preventDefault();
  if(!sheetDraw)return;if(!member()){drawCompose();return}
  const v=text.value.trim(),bad=localProblem(v);if(bad){msg(bad,'bad');text.focus();return}
  postBtn.disabled=true;postBtn.textContent='Posting…';msg('');
  const {error}=await client().rpc('talk_post',{p_draw:sheetDraw.id,p_body:v});
  postBtn.disabled=false;postBtn.textContent='Post';
  if(error){msg(explain(error),'bad');return}
  text.value='';onInput();bump(1);loadList(false);
});

/* ---------- keep in step with the page and the account ---------- */
document.addEventListener('bz:draw',setDraw);
document.addEventListener('bz:acct',async()=>{
  drawCompose();showCounts();if(draw)loadCounts();
  isAdmin=false;if(member()&&client()){const {data}=await client().rpc('is_admin');isAdmin=data===true}
  if(!sheet.hidden)loadList(false);
  // they tapped Like before signing in: like it now, unless they already liked it on another device
  const pl=pendingLike;pendingLike=null;
  if(pl&&member()&&draw&&draw.id===pl.id&&Date.now()-pl.at<600000){
    await fetchCounts();
    const ac=$('acctSheet');setTimeout(()=>{if(ac&&!ac.hidden)$('acClose').click();
      if(!(counts[pl.id]&&counts[pl.id].liked))doLike()},400)}
  else if(pl&&!member()&&Date.now()-pl.at<600000)pendingLike=pl;   // still signing up (e.g. finishing their details)
});
document.addEventListener('visibilitychange',()=>{if(!document.hidden&&draw)loadCounts()});
setDraw();
})();
