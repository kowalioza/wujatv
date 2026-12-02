import Foundation

/// Strona w sieci domowej: ustawienia i konta z przeglądarki, kopia zapasowa, raport.
var webPage: String { """
<!doctype html><html lang="pl"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>BynioTV – Apple TV</title>
<style>
:root{--bg:#0c0c10;--card:rgba(255,255,255,.055);--line:rgba(255,255,255,.12);--gold:#c8a672;--gold2:#ddbe8a;--txt:#f5f5f7;--txt2:#a1a1a6}
*{box-sizing:border-box}
body{font-family:-apple-system,"SF Pro Text",system-ui,sans-serif;background:radial-gradient(1200px 600px at 80% -10%,#2a2318 0,transparent 60%),var(--bg);background-attachment:fixed;color:var(--txt);max-width:900px;margin:0 auto;padding:28px 22px 80px}
header{display:flex;align-items:center;gap:16px;margin-bottom:18px}
header img{width:72px;height:72px;object-fit:contain}
header .n{font-size:34px;font-weight:800;letter-spacing:-.5px}header .n b{color:var(--gold);font-weight:800}
header small{display:block;font-size:13px;margin-top:2px}
h2{font-size:14px;margin:30px 0 6px;color:var(--gold);text-transform:uppercase;letter-spacing:1.2px;font-weight:700}
.card{background:var(--card);border:1px solid var(--line);border-radius:20px;padding:20px;margin:10px 0;backdrop-filter:blur(18px);-webkit-backdrop-filter:blur(18px)}
label{display:block;margin:12px 0 5px;color:var(--txt2);font-size:14px}
input,select,textarea{width:100%;padding:11px 13px;border-radius:12px;border:1px solid var(--line);background:rgba(0,0,0,.35);color:var(--txt);font-size:15px;outline:none}
input:focus,select:focus,textarea:focus{border-color:var(--gold)}
input[type=checkbox],input[type=radio]{accent-color:var(--gold)}
button{padding:11px 20px;border-radius:999px;border:0;background:#f5f5f7;color:#0c0c10;font-weight:700;font-size:15px;cursor:pointer;margin:10px 8px 0 0}
button:hover{background:#fff}
button.g{background:rgba(255,255,255,.12);color:var(--txt);border:1px solid var(--line)}button.g:hover{background:rgba(255,255,255,.2)}
a{color:var(--gold2)}.row{display:grid;grid-template-columns:1fr 1fr;gap:12px}#msg{margin:12px 0;font-weight:700}.acc{border-top:1px solid var(--line);padding-top:10px;margin-top:10px}
small{color:#8e8e93}
@media(max-width:620px){.row{grid-template-columns:1fr}}
</style>
<header><img src="/logo.png" alt=""><div><div class="n">Bynio<b>TV</b></div><small>Ustawienia Apple TV · wersja \(appVersion) (budowanie \(appBuild))</small></div></header>
<div class="card"><label>Kod z telewizora (Ustawienia → Ustawienia z przeglądarki)</label>
<input id="k" inputmode="numeric" maxlength="4" placeholder="4 cyfry" style="max-width:160px">
<button onclick="load()">Wczytaj ustawienia</button><div id="msg"></div></div>
<div id="app" style="display:none">
<h2>Konta</h2><div class="card"><div id="accs"></div><button class="g" onclick="addAcc()">+ Dodaj konto</button> <button onclick="save()">Zapisz konta na Apple TV</button><br><small>Nowe konto pojawi się na telewizorze dopiero po kliknięciu „Zapisz”. Komunikat o zapisie pojawia się na dole strony.</small></div>
<h2>Odtwarzanie</h2><div class="card">
<label>Opóźnienie / zapas na żywo</label><select id="latency"><option value="low">Minimalne – najbliżej nadawania</option><option value="balanced">Zrównoważone</option><option value="stable">Stabilne – największy zapas</option></select>
<label>Odtwarzacz kanałów na żywo</label><select id="engine"><option value="auto">Automatyczny (zalecane)</option><option value="apple">Zawsze systemowy Apple</option><option value="vlc">Zawsze VLC</option></select>
<label><input type="checkbox" id="autoAlt" style="width:auto"> Automatyczne zapasowe źródło, gdy kanał się zacina</label>
<label><input type="checkbox" id="deinterlace" style="width:auto"> Usuwanie przeplotu w VLC</label>
<label><input type="checkbox" id="extEpg" style="width:auto"> Zewnętrzny program TV (epg.ovh), gdy dostawca go nie podaje</label></div>
<h2>Napisy i oceny</h2><div class="card">
<label><input type="checkbox" id="autoSubs" style="width:auto"> Polskie napisy automatycznie, gdy dźwięk filmu nie jest po polsku</label>
<div class="row"><div><label>Napisy – wielkość</label><select id="subSize"><option value="0">małe</option><option value="1">średnie</option><option value="2">duże</option><option value="3">bardzo duże</option></select></div><div><label>Napisy – tło</label><select id="subBg"><option value="0">bez tła (obrys)</option><option value="1">półprzezroczyste</option><option value="2">czarne</option></select></div></div>
<div class="row"><div><label>Napisy – kolor</label><select id="subColor"><option value="0">białe</option><option value="1">żółte</option></select></div><div><label>Napisy – położenie</label><select id="subPos"><option value="0">nisko</option><option value="1">wyżej</option></select></div></div>
<small>Napisy pobiera serwis OpenSubtitles.com. Załóż tam darmowe konto, a w profilu (API Consumers) utwórz klucz API. Bez klucza aplikacja używa tylko napisów wbudowanych w plik.</small>
<div class="row"><div><label>OpenSubtitles – klucz API</label><input id="osKey" autocomplete="off"></div><div><label>OpenSubtitles – nazwa użytkownika (nie e-mail)</label><input id="osUser" autocomplete="off" autocapitalize="none" spellcheck="false"></div></div>
<div class="row"><div><label>OpenSubtitles – hasło</label><input id="osPass" type="password" autocomplete="new-password"></div><div><label>OMDb – klucz API (8 znaków z e-maila; najpierw aktywuj go odnośnikiem z tego e-maila)</label><input id="omdbKey"></div></div>
<button onclick="ostest()">Sprawdź logowanie do OpenSubtitles</button> <button onclick="omtest()">Sprawdź klucz OMDb</button> <span id="osres" style="font-size:14px"></span><br>
<small>Polskie opisy i oceny Filmweb nie wymagają klucza. Ocena IMDb wymaga klucza OMDb (darmowy: 1000 zapytań dziennie; oceny są zapamiętywane na 14 dni).</small></div>
<button onclick="save()">Zapisz na Apple TV</button>
<h2>Centrum wydarzeń</h2><div class="card">
<small>Zakładka „Wydarzenia” łączy rozkład transmisji sportowych w polskich stacjach z terminarzami lig (NBA, NHL, NFL, Euroliga, Liga Mistrzów, Liga Europy, Premier League, La Liga, Serie A, Bundesliga, Ligue 1) i dopasowuje do meczów kanały z listy – polskie i anglojęzyczne. Własne słowa kluczowe (np. ulubione drużyny) oznaczają wydarzenia gwiazdką. Kategorie poniżej są używane tylko zapasowo, gdy rozkład jest niedostępny.</small>
<label>Słowa kluczowe – ligi, drużyny, dyscypliny (jedno w wierszu)</label><textarea id="evKw" rows="8"></textarea>
<label><input type="checkbox" id="evNoRep" style="width:auto"> Pomijaj powtórki, skróty i magazyny</label>
<label>Kategorie Live TV objęte Centrum wydarzeń (nic nie zaznaczone = dobór automatyczny: sportowe przypięte lub polskie)</label><input id="evf" oninput="drawEv()" placeholder="Szukaj kategorii, np. sport">
<div><button class="g" onclick="evAll(true)">Zaznacz widoczne</button><button class="g" onclick="evAll(false)">Odznacz wszystkie</button> <b id="evN"></b></div>
<div id="evcats" style="max-height:40vh;overflow:auto;margin-top:8px"></div>
<button onclick="save()">Zapisz na Apple TV</button></div>
<h2>Kategorie</h2><div class="card">
<div><button class="g" id="t_live" onclick="tab('live')">Live TV</button><button class="g" id="t_vod" onclick="tab('vod')">Filmy</button><button class="g" id="t_series" onclick="tab('series')">Seriale</button></div>
<label>Filtr (np. „PL”) – działa też na przyciski poniżej</label><input id="cf" oninput="drawCats()" placeholder="Szukaj kategorii…">
<div><button class="g" onclick="selAll(true)">Zaznacz wszystkie (z filtra)</button><button class="g" onclick="selAll(false)">Odznacz wszystkie</button> <b id="selN"></b></div>
<div><button class="g" onclick="bulk(true)">Pokaż zaznaczone</button><button class="g" onclick="bulk(false)">Ukryj zaznaczone</button><button class="g" onclick="pinSel(true)">Przypnij zaznaczone</button><button class="g" onclick="pinSel(false)">Odepnij zaznaczone</button><button class="g" onclick="toTop()">Zaznaczone na górę</button><button class="g" onclick="resetCats()">Przywróć domyślne</button></div>
<small>Pierwsze pole = zaznaczenie do działań zbiorczych · ☑ = widoczna na telewizorze · 📌 = przypięta na górze · nazwę można zmienić · kolejność: przeciągnij wiersz albo użyj ▲▼. Dotyczy aktywnego konta.</small>
<div id="cats" style="max-height:60vh;overflow:auto;margin-top:10px"></div>
<button onclick="save()">Zapisz na Apple TV</button></div>
<h2>Kopia zapasowa</h2><div class="card"><small>Wszystko: konta, ustawienia, ulubione, przypięte kategorie, edycja list. Można zapisać do pliku i wgrać ponownie (także po reinstalacji).</small><br>
<button class="g" onclick="exp()">Pobierz kopię (plik JSON)</button> <input type="file" id="f" accept=".json" style="display:none" onchange="imp(this)"><button class="g" onclick="f.click()">Wgraj kopię z pliku</button></div>
</div>
<h2>Diagnostyka</h2><div class="card"><button onclick="mark()" style="font-size:20px;padding:16px 22px">Teraz było przycięcie obrazu</button> <span id="mk" style="font-size:14px"></span><br><small>Naciśnij od razu, gdy zobaczysz przycięcie – w raporcie zaznaczy się dokładna chwila.</small><br><br><div id="live" style="margin-bottom:12px;font-variant-numeric:tabular-nums">Stan na żywo: wczytuję…</div><a href="/raport.txt" download="BynioTV-raport.txt"><button class="g">Pobierz raport</button></a> <a href="/probka.ts" download="probka.ts"><button class="g">Pobierz próbkę ostatniego kanału</button></a><br><small>Loginy i hasła w raporcie są zamaskowane. Stan odświeża się co 3 s.</small></div>
<script>
let cfg=null;const $=i=>document.getElementById(i),msg=(t,ok)=>{const m=$('msg');m.textContent=t;m.style.cssText='position:fixed;left:50%;bottom:18px;transform:translateX(-50%);z-index:9;margin:0;padding:12px 20px;border-radius:12px;background:#000;border:1px solid '+(ok?'#39d98a':'#ff5b6e')+';color:'+(ok?'#39d98a':'#ff5b6e')+';font-weight:700;max-width:90vw';clearTimeout(msg.t);msg.t=setTimeout(()=>{m.style.cssText='display:none'},ok?4000:12000)};
const esc=s=>String(s||'').replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
function draw(){ $('accs').innerHTML=cfg.profiles.map((p,i)=>`<div class="acc"><div class="row"><div><label>Nazwa</label><input data-i="${i}" data-f="name" value="${esc(p.name)}"></div><div><label>Adres serwera</label><input data-i="${i}" data-f="server" value="${esc(p.server)}"></div></div><div class="row"><div><label>Login</label><input data-i="${i}" data-f="user" value="${esc(p.user)}"></div><div><label>Hasło</label><input data-i="${i}" data-f="pass" value="${esc(p.pass)}"></div></div><label><input type="radio" name="cur" ${cfg.currentId===p.id?'checked':''} onchange="cfg.currentId='${p.id}'" style="width:auto"> aktywne</label><button class="g" onclick="cfg.profiles.splice(${i},1);draw()">Usuń</button></div>`).join('')||'<small>Brak kont</small>';
 document.querySelectorAll('#accs input[data-f]').forEach(e=>e.oninput=()=>cfg.profiles[e.dataset.i][e.dataset.f]=e.value);
 $('latency').value=cfg.settings.latency;$('engine').value=cfg.settings.engine||'auto';$('autoAlt').checked=cfg.settings.autoAlt;$('deinterlace').checked=cfg.settings.deinterlace;['osKey','osUser','osPass','omdbKey'].forEach(k=>$(k).value=cfg.settings[k]||'');$('autoSubs').checked=cfg.settings.autoSubs!==false;['subSize','subBg','subColor','subPos'].forEach(k=>$(k).value=(cfg.settings[k]!=null?cfg.settings[k]:(k=='subSize'?1:0)));$('extEpg').checked=cfg.settings.extEpg!==false;$('evKw').value=(cfg.settings.evKeywords||[]).join(NL);$('evNoRep').checked=cfg.settings.evNoRepeats!==false;drawEv()}
const NL=String.fromCharCode(10);
function evSel(){cfg.settings.evCats=cfg.settings.evCats||{};return cfg.settings.evCats[cfg.currentId]=cfg.settings.evCats[cfg.currentId]||[]}
function evVis(){const f=$('evf').value.toLowerCase();return (cats.live||[]).filter(c=>!f||c.name.toLowerCase().includes(f))}
function drawEv(){if(!cfg||!cfg.currentId)return;const s=evSel();$('evN').textContent=s.length?'Zaznaczono: '+s.length:'dobór automatyczny';$('evcats').innerHTML=evVis().map(c=>`<label style="display:block;margin:2px 0"><input type="checkbox" style="width:auto" ${s.includes(c.id)?'checked':''} onchange="evTog('${esc(c.id)}',this.checked)"> ${esc(c.name)} <small>(${c.n})</small></label>`).join('')}
function evTog(id,on){const s=evSel(),i=s.indexOf(id);if(on&&i<0)s.push(id);if(!on&&i>=0)s.splice(i,1);$('evN').textContent=s.length?'Zaznaczono: '+s.length:'dobór automatyczny'}
function evAll(on){if(on){const s=evSel();evVis().forEach(c=>{if(!s.includes(c.id))s.push(c.id)})}else cfg.settings.evCats[cfg.currentId]=[];drawEv()}
function addAcc(){const id=crypto.randomUUID?crypto.randomUUID():String(Date.now());cfg.profiles.push({id,name:'',server:'http://',user:'',pass:''});if(!cfg.currentId)cfg.currentId=id;draw();const n=document.querySelectorAll('#accs .acc');n[n.length-1].scrollIntoView({block:'center'})}
let cats={live:[],vod:[],series:[]},sec='live',drag=null,sel=new Set();
function pick(id,on){on?sel.add(id):sel.delete(id);$('selN').textContent=sel.size?'Zaznaczono: '+sel.size:''}
function selAll(on){sel=new Set(on?vis().map(c=>c.id):[]);drawCats()}
function pinSel(on){let p=(cfg.pins[pk()]||[]).filter(x=>!sel.has(x));if(on)p=p.concat([...sel]);cfg.pins[pk()]=p;drawCats()}
const ek=()=>cfg.currentId+':'+sec+':cats',pk=()=>cfg.currentId+':'+sec;
function ed(){cfg.edits=cfg.edits||{};return cfg.edits[ek()]=cfg.edits[ek()]||{hidden:[],names:{},order:[]}}
function ordered(){const e=ed(),pos={};e.order.forEach((id,i)=>pos[id]=i);return cats[sec].map((c,i)=>({c,i})).sort((a,b)=>{const x=pos[a.c.id],y=pos[b.c.id];return x!=null&&y!=null?x-y:x!=null?-1:y!=null?1:a.i-b.i}).map(x=>x.c)}
function setOrder(l){ed().order=l.map(c=>c.id)}
function vis(){const f=$('cf').value.toLowerCase(),e=ed();return ordered().filter(c=>!f||(e.names[c.id]||c.name).toLowerCase().includes(f))}
function tab(s){sec=s;sel=new Set();['live','vod','series'].forEach(x=>$('t_'+x).style.outline=x===s?'2px solid #c8a672':'');drawCats()}
function drawCats(){if(!cfg)return;$('selN').textContent=sel.size?'Zaznaczono: '+sel.size:'';const e=ed(),pins=(cfg.pins=cfg.pins||{})[pk()]||[],l=vis();
 $('cats').innerHTML=l.map(c=>`<div draggable="true" data-id="${esc(c.id)}" style="display:flex;gap:8px;align-items:center;padding:5px 2px;border-bottom:1px solid #22223a;${e.hidden.includes(c.id)?'opacity:.45':''}"><span style="cursor:grab">☰</span><input type="checkbox" style="width:auto;outline:2px solid #c8a672" title="zaznacz" ${sel.has(c.id)?'checked':''} onchange="pick('${esc(c.id)}',this.checked)"><input type="checkbox" style="width:auto" title="widoczna" ${e.hidden.includes(c.id)?'':'checked'} onchange="hid('${esc(c.id)}',!this.checked)"><label style="margin:0" title="przypięta"><input type="checkbox" style="width:auto" ${pins.includes(c.id)?'checked':''} onchange="pin('${esc(c.id)}',this.checked)">📌</label><input value="${esc(e.names[c.id]||c.name)}" title="${esc(c.name)}" onchange="ren('${esc(c.id)}',this.value,this.title)"><small style="width:60px;text-align:right">${c.n}</small><button class="g" style="margin:0;padding:6px 10px" onclick="mv('${esc(c.id)}',-1)">▲</button><button class="g" style="margin:0;padding:6px 10px" onclick="mv('${esc(c.id)}',1)">▼</button></div>`).join('')||'<small>Brak kategorii (listy na telewizorze jeszcze się wczytują?)</small>';
 document.querySelectorAll('#cats>div').forEach(d=>{d.ondragstart=()=>drag=d.dataset.id;d.ondragover=ev=>ev.preventDefault();d.ondrop=ev=>{ev.preventDefault();if(drag==null||drag===d.dataset.id)return;const o=ordered(),a=o.findIndex(c=>c.id===drag),it=o.splice(a,1)[0],b=o.findIndex(c=>c.id===d.dataset.id);o.splice(b,0,it);setOrder(o);drawCats()}})}
function hid(id,h){const e=ed();e.hidden=e.hidden.filter(x=>x!==id);if(h)e.hidden.push(id);drawCats()}
function pin(id,on){const p=cfg.pins[pk()]=(cfg.pins[pk()]||[]).filter(x=>x!==id);if(on)p.push(id)}
function ren(id,v,orig){const e=ed();if(!v||v===orig)delete e.names[id];else e.names[id]=v}
function mv(id,d){const o=ordered(),v=vis(),i=v.findIndex(c=>c.id===id),j=i+d;if(j<0||j>=v.length)return;const a=o.findIndex(c=>c.id===id),it=o.splice(a,1)[0],b=o.findIndex(c=>c.id===v[j].id);o.splice(d>0?b+1:b,0,it);setOrder(o);drawCats()}
function bulk(show){const e=ed(),ids=[...sel];e.hidden=e.hidden.filter(x=>!ids.includes(x));if(!show)e.hidden.push(...ids);drawCats()}
function toTop(){const o=ordered();setOrder(o.filter(c=>sel.has(c.id)).concat(o.filter(c=>!sel.has(c.id))));drawCats()}
function resetCats(){if(confirm('Przywrócić domyślne kategorie w tej sekcji?')){delete cfg.edits[ek()];drawCats()}}
async function mark(){try{await fetch('/api/mark');$('mk').textContent='zaznaczono '+new Date().toLocaleTimeString()}catch(e){$('mk').textContent='brak połączenia z Apple TV'}}
async function live(){try{const s=await(await fetch('/api/stats')).json();let t='Pamięć: <b>'+s.mem+' MB</b> (najwięcej '+s.peak+' MB'+(s.left>0?', do limitu '+s.left+' MB':'')+')';if(s.kind==='live')t+='<br>Kanał: <b>'+esc(s.ch)+'</b> – '+esc(s.engine)+', zapas '+(s.cushion||0).toFixed(1)+' s, zacięcia w tej sesji: <b>'+s.stalls+'</b>';else if(s.kind==='vod')t+='<br>Film/odcinek: <b>'+esc(s.ch)+'</b> – '+esc(s.engine);else t+='<br>Nic nie gra';$('live').innerHTML=t}catch(e){$('live').textContent='Stan na żywo: brak połączenia z Apple TV'}}
setInterval(live,3000);setTimeout(live,300);
async function load(){try{const r=await fetch('/api/config?k='+$('k').value);if(!r.ok){msg(await r.text());return}cfg=await r.json();cfg.edits=cfg.edits||{};cfg.pins=cfg.pins||{};try{cats=await(await fetch('/api/cats?k='+$('k').value)).json()}catch(e){}$('app').style.display='';draw();tab(sec);msg('Wczytano',1)}catch(e){msg('Brak połączenia z Apple TV')}}
async function omtest(){$('osres').textContent='Sprawdzam…';try{const r=await fetch('/api/ostest?k='+$('k').value,{method:'POST',body:JSON.stringify({omdb:$('omdbKey').value})});$('osres').textContent=await r.text()}catch(e){$('osres').textContent='Brak połączenia z Apple TV'}}
async function ostest(){$('osres').textContent='Sprawdzam…';try{const r=await fetch('/api/ostest?k='+$('k').value,{method:'POST',body:JSON.stringify({key:$('osKey').value.trim(),user:$('osUser').value.trim(),pass:$('osPass').value})});$('osres').textContent=await r.text()}catch(e){$('osres').textContent='Brak połączenia z Apple TV'}}
async function send(o){const r=await fetch('/api/config?k='+$('k').value,{method:'POST',body:JSON.stringify(o)});msg(await r.text(),r.ok);return r.ok}
function save(){document.querySelectorAll('#accs input[data-f]').forEach(e=>cfg.profiles[e.dataset.i][e.dataset.f]=e.value.trim());for(const p of cfg.profiles){if(!p.server.startsWith('http')||p.server.length<11){msg('Konto „'+(p.name||p.user||'nowe')+'”: wpisz adres serwera (np. http://serwer.pl:8080)');return}if(!p.user){msg('Konto „'+(p.name||'nowe')+'”: wpisz login');return}if(!p.name)p.name=p.user}cfg.settings.latency=$('latency').value;cfg.settings.engine=$('engine').value;cfg.settings.autoAlt=$('autoAlt').checked;cfg.settings.deinterlace=$('deinterlace').checked;['osKey','osUser','omdbKey'].forEach(k=>cfg.settings[k]=$(k).value.trim());cfg.settings.osPass=$('osPass').value;cfg.settings.autoSubs=$('autoSubs').checked;['subSize','subBg','subColor','subPos'].forEach(k=>cfg.settings[k]=parseInt($(k).value)||0);cfg.settings.extEpg=$('extEpg').checked;cfg.settings.evKeywords=$('evKw').value.split(NL).map(x=>x.trim()).filter(x=>x);cfg.settings.evNoRepeats=$('evNoRep').checked;send(cfg)}
function exp(){const a=document.createElement('a');a.href=URL.createObjectURL(new Blob([JSON.stringify(cfg,null,1)],{type:'application/json'}));a.download='byniotv-kopia.json';a.click()}
async function imp(i){try{const o=JSON.parse(await i.files[0].text());if(await send(o)){cfg=o;draw()}}catch(e){msg('To nie jest plik kopii BynioTV')}}
</script></html>
""" }
