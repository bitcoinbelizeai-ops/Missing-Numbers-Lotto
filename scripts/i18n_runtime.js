/* Spanish layer for the /es/ pages (built into es/i18n.js by scripts/build_game_pages.py).
   Loaded ONLY on /es/ pages, before app.js. The English pages never load it.
   It swaps English text for Spanish as the page draws it: exact lines first, then
   lines with fill-in parts like "Last {n} draws". Words people type (comments,
   nicknames) are never touched. Translations are inserted as plain text only. */
(function(){
  'use strict';
  var ES=window.MN_ES;if(!ES||document.documentElement.lang!=='es')return;
  var D=ES.dict,EXACT=new Map(),TPL=[];
  var SHORT={n:1,n2:1,n3:1,d:1,total:1,letter:1,a:1,b:1};   // numbers: one word, so "{n} draws" can't swallow a sentence
  var ONE='(\\S+)',MANY='((?:[^.!?]|[.!?](?=\\S))+?)';      // a fill-in part never runs past the end of a sentence
  // game pages: the "Latest result" line (same wording as latest_sentence_es in scripts/build_game_pages.py)
  ES.latestSentence=function(d,esc){
    var p=d.date.split('-').map(Number),t=new Date(Date.UTC(p[0],p[1]-1,p[2])),dt=ES.dates;
    var day=dt.days[t.getUTCDay()]+' '+p[2]+' de '+dt.months[p[1]-1]+' de '+p[0];
    var z=function(x,w){return String(x).padStart(w,'0')},n=d.nums.map(String);
    // Fantasy 5 in BBN's draw order when known (same as shownNums() in app.js, Dec 6, 2026)
    if(d.game==='fantasy5'&&Array.isArray(d.order)&&d.order.length===n.length){var o=d.order.map(function(x){return z(x,2)});
      if(o.slice().sort().join()===n.map(function(x){return z(x,2)}).sort().join())n=o}
    var val=d.game==='boledo'?z(n[0],2):d.game==='pick3'?n.join('-'):d.game==='fantasy5'?n.map(function(x){return z(x,2)}).join(' ')+(d.letter?', letra '+d.letter:'')
      :'1er premio '+z(n[0],4)+(n[1]?', 2do '+z(n[1],4):'')+(n[2]?', 3er '+z(n[2],4):'');
    return 'Último resultado: <b>'+esc(val)+'</b>, sorteado el '+day+'.';
  };
  // "Último sorteo 3 de diciembre" on the game buttons (Belizean reviewer, 7 Dec 2026): text only
  var LONGDATE={'Last draw {date}':1};
  function longDate(x){var m=/^(\d{1,2}) ([a-zé]{3})[a-zé]*\.?$/i.exec(x),i=m?ES.dates.months_short.indexOf(m[2].toLowerCase()):-1;return i<0?x:m[1]+' de '+ES.dates.months[i]}
  var esc=function(s){return s.replace(/[.*+?^${}()|[\]\\]/g,'\\$&')};
  Object.keys(D).forEach(function(k){
    var en=k.trim(),es=D[k].trim();if(!en||!es)return;
    if(en.indexOf('{')<0){EXACT.set(en,es);return}
    var names=[],re='^'+en.split(/(\{\w+\})/).map(function(p){var m=/^\{(\w+)\}$/.exec(p);if(m){names.push(m[1]);return SHORT[m[1]]?ONE:MANY}return esc(p)}).join('')+'$';
    TPL.push({re:new RegExp(re),names:names,es:es,lit:en.replace(/\{\w+\}/g,'').length,long:!!LONGDATE[en]});
  });
  TPL.sort(function(a,b){return b.lit-a.lit});
  var LETTERS=/[A-Za-z]/,cache=new Map();
  var SPOT={'1st':'1ra','2nd':'2da','3rd':'3ra'};   // Pick 3 spot = posición (feminine)
  function tr(s,depth){
    depth=depth||0;
    if(!s||!LETTERS.test(s))return null;
    var hit=EXACT.get(s);if(hit!=null)return hit;
    if(depth>3)return null;
    if(cache.has(s))return cache.get(s);
    var out=null;
    for(var i=0;i<TPL.length;i++){var t=TPL[i],m=t.re.exec(s);if(!m)continue;
      var v={};for(var j=0;j<t.names.length;j++){var c=m[j+1],nm=t.names[j],x=nm==='spot'&&SPOT[c.trim()]||piece(c.trim(),depth);if(x&&nm==='when')x=x.charAt(0).toLowerCase()+x.slice(1);if(t.long&&nm==='date')x=longDate(c.trim());v[nm]=x!=null?x:c}
      out=t.es.replace(/\{(\w+)\}/g,function(_,n){return v[n]!=null?v[n]:'{'+n+'}'});break}
    // no whole match: try each piece ("a · b · c", or one sentence at a time)
    if(out==null)out=pieces(s,depth);
    if(cache.size>2000)cache.clear();
    cache.set(s,out);return out;
  }
  function piece(p,depth){
    var m=/^([\s\S]*?)([.!?])$/.exec(p),r;   // without the full stop first, so "Digit {n}" can't swallow it
    if(m){r=tr(m[1],depth+1);if(r!=null)return r+m[2]}
    return tr(p,depth+1);
  }
  function pieces(s,depth){
    var dot=s.indexOf(' · ')>=0,parts=dot?s.split(' · '):s.replace(/([.!?])\s+/g,'$1\n').split('\n');
    if(parts.length<2){var m=/^([\s\S]*?)([.!?])$/.exec(s),r=m&&tr(m[1],depth+1);return r!=null&&m?r+m[2]:null}   // "... to {to}."
    var any=false;
    var outp=parts.map(function(p){var t=p.trim();if(!t)return t;var r=piece(t,depth);if(r!=null){any=true;return r}return t});
    return any?outp.filter(function(x){return x!==''}).join(dot?' · ':' '):null;
  }
  // keep the spaces around a line exactly as they were
  function trLine(s){var m=/^(\s*)([\s\S]*?)(\s*)$/.exec(s),r=tr(m[2]);return r==null?null:m[1]+r+m[3]}
  window.MN_t=function(s){var r=trLine(String(s));return r==null?String(s):r};

  var SKIP='script,style,textarea,input,[data-no-i18n],.tk-text,.tk-nick,.ac-nick';
  var SKIP_ATTR='input,textarea,.tk-text,.tk-nick,.ac-nick';
  var ATTRS=['aria-label','title','placeholder','alt','data-label'];
  var INLINE={B:1,I:1,A:1,SPAN:1,STRONG:1,EM:1,TIME:1,U:1};
  function skipped(el){return el&&el.closest&&el.closest(SKIP)}
  function doText(n){var r=trLine(n.data);if(r!=null&&r!==n.data)n.data=r}
  function doAttrs(el){if(el.closest(SKIP_ATTR))return;for(var i=0;i<ATTRS.length;i++){var a=el.getAttribute(ATTRS[i]);if(a){var r=trLine(a);if(r!=null&&r!==a)el.setAttribute(ATTRS[i],r)}}}
  // a sentence split by bold parts: "Busiest week: <b>Dec 3</b> (2 of 5 draws)..."
  // a sentence split by bold parts: "Busiest week: <b>Dec 3</b> (2 of 5 draws)...". Other tags
  // (like a <small> second line) split the element into separate sentences.
  function doMixed(el){
    var kids=[].slice.call(el.childNodes);if(kids.length<2||kids.length>12)return;
    var runs=[],cur=[];
    kids.forEach(function(k){if(k.nodeType===3||(k.nodeType===1&&INLINE[k.tagName]&&!k.children.length))cur.push(k);else{runs.push(cur);cur=[]}});
    runs.push(cur);
    runs.forEach(function(run){if(run.length>1&&run.some(function(k){return k.nodeType===1}))doRun(el,run)});
  }
  function doRun(el,run){
    var full=run.map(function(k){return k.textContent}).join(''),m=/^(\s*)([\s\S]*?)(\s*)$/.exec(full),r=tr(m[2]);
    if(r==null||r===m[2])return;
    // put each bold part back where its text now sits (plain text if it can't be found)
    var out=[],rest=r;
    run.forEach(function(k){if(k.nodeType!==1)return;var t=k.textContent.trim();if(!t)return;var at=rest.indexOf(t);
      if(at<0){var tt=tr(t);if(tt==null||(at=rest.indexOf(tt))<0)return;k.textContent=tt;t=tt}
      out.push(rest.slice(0,at),k);rest=rest.slice(at+t.length)});
    out.push(rest);
    var frag=document.createDocumentFragment();frag.appendChild(document.createTextNode(m[1]));
    out.forEach(function(p){frag.appendChild(typeof p==='string'?document.createTextNode(p):p)});
    frag.appendChild(document.createTextNode(m[3]));
    var after=run[run.length-1].nextSibling;
    run.forEach(function(k){if(k.parentNode===el)el.removeChild(k)});
    el.insertBefore(frag,after&&after.parentNode===el?after:null);
  }
  function walk(root){
    if(root.nodeType===3){if(!skipped(root.parentElement))doText(root);return}
    if(root.nodeType!==1)return;
    doAttrs(root);if(skipped(root))return;
    var w=document.createTreeWalker(root,1,{acceptNode:function(n){return n.matches(SKIP)?2:1}}),n,els=[root];
    while((n=w.nextNode())){doAttrs(n);els.push(n)}
    // whole sentences first ("Tap the <b>⋮</b> menu"), then any single lines left
    for(var i=els.length-1;i>=0;i--)if(els[i].firstChild)doMixed(els[i]);
    var t=document.createTreeWalker(root,5,{acceptNode:function(n){return n.nodeType===1&&n.matches(SKIP)?2:1}});
    while((n=t.nextNode()))if(n.nodeType===3)doText(n);
  }
  walk(document.body);
  var busy=false;
  new MutationObserver(function(recs){if(busy)return;busy=true;try{
    for(var i=0;i<recs.length;i++){var r=recs[i];
      if(r.type==='childList'){if(r.target.nodeType===1&&!skipped(r.target))doMixed(r.target);for(var j=0;j<r.addedNodes.length;j++)if(r.addedNodes[j].isConnected)walk(r.addedNodes[j])}
      else if(r.type==='characterData'){if(!skipped(r.target.parentElement)){doText(r.target);if(r.target.parentElement)doMixed(r.target.parentElement)}}
      else if(r.type==='attributes')doAttrs(r.target)}
  }finally{busy=false}}).observe(document.body,{childList:true,subtree:true,characterData:true,attributes:true,attributeFilter:ATTRS});

  // share pictures are drawn on a canvas
  var ft=CanvasRenderingContext2D.prototype.fillText;
  CanvasRenderingContext2D.prototype.fillText=function(s){var a=[].slice.call(arguments);a[0]=window.MN_t(s);return ft.apply(this,a)};
  // dates written by the browser come out in Spanish
  ['toLocaleDateString','toLocaleTimeString'].forEach(function(f){var o=Date.prototype[f];
    Date.prototype[f]=function(loc,opt){return o.call(this,loc===undefined?'es-MX':loc,opt)}});
})();
