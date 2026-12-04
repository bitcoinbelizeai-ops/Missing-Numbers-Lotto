/* ---------- "Get the app" button at the top (owner, 4 Dec 2026) ----------
   Puts Missing Numbers on the phone's Home Screen. Shown only on phones and tablets, and never
   inside the Home Screen app itself.
   - Android (Chrome, Samsung Internet, Edge): one tap opens the phone's own "Install app" box.
     If the browser doesn't offer that, a short guide shows the menu steps instead.
   - iPhone/iPad: Apple doesn't let a site install itself, so a 3-step guide shows
     Share › Add to Home Screen › Add.
   - Inside Facebook, WhatsApp, Instagram, TikTok: the guide says to open the page in the phone's
     browser first, with a Copy link button.
   Once installed, the button hides itself. */
(()=>{
  'use strict';
  const $=id=>document.getElementById(id);
  const btn=$('appBtn'),sheet=$('appSheet');
  if(!btn||!sheet)return;
  const ua=navigator.userAgent||'';
  const isIOS=/iPhone|iPad|iPod/.test(ua)||(navigator.platform==='MacIntel'&&navigator.maxTouchPoints>1);
  const isAndroid=/Android/i.test(ua);
  const inApp=/FBAN|FBAV|FB_IAB|Instagram|Line\/|WhatsApp|Snapchat|TikTok|musical_ly|; wv\)/.test(ua);
  const iosOther=isIOS&&/CriOS|FxiOS|EdgiOS/.test(ua);   // Chrome, Firefox or Edge on an iPhone
  const standalone=()=>navigator.standalone===true||(window.matchMedia&&matchMedia('(display-mode: standalone)').matches);
  const DONE='mn-app-installed';
  let evt=null,opener=null;

  function paint(){
    let done=false;try{done=localStorage.getItem(DONE)==='1'}catch(e){}
    btn.hidden=standalone()||!(isIOS||isAndroid||evt)||(done&&!evt)}
  window.addEventListener('beforeinstallprompt',e=>{e.preventDefault();evt=e;paint()});
  window.addEventListener('appinstalled',()=>{evt=null;try{localStorage.setItem(DONE,'1')}catch(e){}paint();close();
    const t=$('toast');if(t){t.textContent='Added! Find Missing Numbers on your Home Screen.';t.hidden=false;setTimeout(()=>{t.hidden=true},4000)}});

  /* ---- the guide ---- */
  const I={
    share:'<svg viewBox="0 0 24 24"><path d="M12 15V3.5M8 7.5l4-4 4 4"/><path d="M8 11H6.5A1.5 1.5 0 0 0 5 12.5v7A1.5 1.5 0 0 0 6.5 21h11a1.5 1.5 0 0 0 1.5-1.5v-7a1.5 1.5 0 0 0-1.5-1.5H16"/></svg>',
    add:'<svg viewBox="0 0 24 24"><rect x="4" y="4" width="16" height="16" rx="4"/><path d="M12 8.5v7M8.5 12h7"/></svg>',
    ok:'<svg viewBox="0 0 24 24"><path d="M5 12.5l4.5 4.5L19 7.5"/></svg>',
    dots:'<svg viewBox="0 0 24 24"><circle cx="12" cy="5.5" r="1.6"/><circle cx="12" cy="12" r="1.6"/><circle cx="12" cy="18.5" r="1.6"/></svg>',
    home:'<svg viewBox="0 0 24 24"><path d="M4 11.5 12 5l8 6.5"/><path d="M6.5 10v9.5h11V10"/></svg>',
    link:'<svg viewBox="0 0 24 24"><path d="M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1"/><path d="M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1"/></svg>'};
  const step=(ico,html)=>'<li><span class="ap-ico" aria-hidden="true">'+I[ico]+'</span><span>'+html+'</span></li>';
  function fill(){
    const body=$('apBody');let sub,html;
    if(inApp){
      sub='Open this page in your phone’s browser first';
      html='<ol class="ap-steps">'+
        step('dots','Tap the <b>•••</b> menu at the top of this screen<small>then <b>Open in '+(isIOS?'Safari':'Chrome')+'</b> or <b>Open in browser</b></small>')+
        step('home','Tap <b>Get the app</b> again there')+'</ol>'+
        '<p class="ap-note">No menu? Copy the link and paste it into '+(isIOS?'Safari':'Chrome')+'.</p>'+
        '<button type="button" class="btn ghost ap-copy" id="apCopy" aria-live="polite">Copy link</button>';
    }else if(isIOS){
      sub='It takes 3 taps. It opens like an app, full screen.';
      html='<ol class="ap-steps">'+
        step('share','Tap the <b>Share</b> button'+(iosOther?'<small>at the top right of this screen</small>':'<small>at the bottom of Safari. On newer iPhones, tap <b>•••</b> first</small>'))+
        step('add','Scroll down and tap <b>Add to Home Screen</b>')+
        step('ok','Tap <b>Add</b><small>The WEHPLAY? icon appears on your Home Screen</small>')+'</ol>';
    }else{
      sub='It opens like an app, full screen.';
      html='<ol class="ap-steps">'+
        step('dots','Tap the <b>⋮</b> menu<small>at the top right of Chrome (bottom in Samsung Internet)</small>')+
        step('add','Tap <b>Add to Home screen</b> or <b>Install app</b>')+
        step('ok','Tap <b>Install</b> or <b>Add</b>')+'</ol>';
    }
    $('apSub').textContent=sub;body.innerHTML=html;   // fixed text only, nothing from outside
    const c=$('apCopy');if(c)c.onclick=async()=>{const u='https://missingnumbers.bz/';
      try{await navigator.clipboard.writeText(u);c.textContent='Link copied'}catch(e){c.textContent=u}};
  }
  function open(){opener=document.activeElement&&document.activeElement!==document.body?document.activeElement:btn;fill();sheet.hidden=false;const inn=sheet.querySelector('.sheet-in');
    inn.classList.remove('up');void inn.offsetWidth;inn.classList.add('up');$('apClose').focus({preventScroll:true})}
  function close(){if(sheet.hidden)return;sheet.hidden=true;if(opener&&opener.focus)opener.focus({preventScroll:true})}
  btn.addEventListener('click',async()=>{
    if(evt&&!inApp){const e=evt;evt=null;try{await e.prompt();const r=await e.userChoice;
      if(r&&r.outcome==='accepted'){try{localStorage.setItem(DONE,'1')}catch(x){}}}catch(x){open()}paint();return}
    open()});
  $('apClose').addEventListener('click',close);
  sheet.addEventListener('click',e=>{if(e.target===sheet)close()});
  document.addEventListener('keydown',e=>{if(e.key==='Escape'&&!sheet.hidden){e.stopPropagation();close()}},true);
  paint();
})();
