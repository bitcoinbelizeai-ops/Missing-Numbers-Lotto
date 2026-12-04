/* EN | ES pill: remembers the visitor's language on this device.
   On an English page it offers the Spanish page in one line (never a forced redirect)
   when the visitor chose Spanish before, or their phone is set to Spanish. */
(function(){
  var nav=document.getElementById('langNav');if(!nav)return;
  var KEY='mn-lang',get=function(){try{return localStorage.getItem(KEY)}catch(e){return null}},
      set=function(v){try{localStorage.setItem(KEY,v)}catch(e){}};
  nav.addEventListener('click',function(e){var a=e.target.closest('a[data-lang]');if(a)set(a.dataset.lang)});
  if(document.documentElement.lang==='es'){set('es');return}
  var es=nav.querySelector('a[data-lang="es"]');if(!es)return;
  var saved=get(),phone=(navigator.languages&&navigator.languages[0]||navigator.language||'').slice(0,2).toLowerCase();
  if(!(saved==='es'||(!saved&&phone==='es')))return;
  var p=document.createElement('p');p.className='lang-offer';p.lang='es';
  var a=document.createElement('a');a.href=es.getAttribute('href');a.hreflang='es';a.textContent='¿Prefieres español? Ver en español';
  a.addEventListener('click',function(){set('es')});
  var x=document.createElement('button');x.type='button';x.setAttribute('aria-label','Cerrar');x.textContent='×';
  x.addEventListener('click',function(){set('en');p.remove()});
  p.appendChild(a);p.appendChild(x);nav.insertAdjacentElement('afterend',p);
})();
