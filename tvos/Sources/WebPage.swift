import Foundation

/// Strona w sieci domowej: ustawienia i konta z przeglądarki, kopia zapasowa, raport.
var webPage: String { """
<!doctype html><html lang="pl"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>WUJA TV – Apple TV</title>
<style>
body{font-family:system-ui,sans-serif;background:#090910;color:#f3f3f5;max-width:860px;margin:0 auto;padding:24px}
h1{font-size:26px}h2{font-size:19px;margin-top:28px;color:#ff8a3d}
.card{background:#151523;border:1px solid #2a2a3d;border-radius:14px;padding:18px;margin:12px 0}
label{display:block;margin:10px 0 4px;color:#a9adb8;font-size:14px}
input,select,textarea{width:100%;box-sizing:border-box;padding:10px;border-radius:9px;border:1px solid #33334a;background:#0e0e18;color:#fff;font-size:15px}
button{padding:11px 18px;border-radius:10px;border:0;background:linear-gradient(135deg,#ff1e38,#ff6b00);color:#fff;font-weight:700;font-size:15px;cursor:pointer;margin:8px 8px 0 0}
button.g{background:#26263a}a{color:#ff8a3d}.row{display:grid;grid-template-columns:1fr 1fr;gap:12px}#msg{margin:12px 0;font-weight:700}.acc{border-top:1px solid #2a2a3d;padding-top:10px;margin-top:10px}
small{color:#8a8e99}
</style>
<h1>WUJA TV na Apple TV \(appVersion) <small>(budowanie \(appBuild))</small></h1>
<div class="card"><label>Kod z telewizora (Ustawienia → Ustawienia z przeglądarki)</label>
<input id="k" inputmode="numeric" maxlength="4" placeholder="4 cyfry" style="max-width:160px">
<button onclick="load()">Wczytaj ustawienia</button><div id="msg"></div></div>
<div id="app" style="display:none">
<h2>Konta</h2><div class="card"><div id="accs"></div><button class="g" onclick="addAcc()">+ Dodaj konto</button></div>
<h2>Odtwarzanie</h2><div class="card">
<label>Opóźnienie / zapas na żywo</label><select id="latency"><option value="low">Minimalne – najbliżej nadawania</option><option value="balanced">Zrównoważone</option><option value="stable">Stabilne – największy zapas</option></select>
<label>Odtwarzacz kanałów na żywo</label><select id="engine"><option value="auto">Automatyczny (zalecane)</option><option value="apple">Zawsze systemowy Apple</option><option value="vlc">Zawsze VLC</option></select>
<label><input type="checkbox" id="autoAlt" style="width:auto"> Automatyczne zapasowe źródło, gdy kanał się zacina</label>
<label><input type="checkbox" id="deinterlace" style="width:auto"> Usuwanie przeplotu w VLC</label></div>
<button onclick="save()">Zapisz na Apple TV</button>
<h2>Kopia zapasowa</h2><div class="card"><small>Wszystko: konta, ustawienia, ulubione, przypięte kategorie, edycja list. Można zapisać do pliku i wgrać ponownie (także po reinstalacji).</small><br>
<button class="g" onclick="exp()">Pobierz kopię (plik JSON)</button> <input type="file" id="f" accept=".json" style="display:none" onchange="imp(this)"><button class="g" onclick="f.click()">Wgraj kopię z pliku</button></div>
</div>
<h2>Diagnostyka</h2><div class="card"><a href="/raport.txt">Pobierz raport</a> · <a href="/probka.ts">Pobierz próbkę ostatniego kanału</a><br><small>Loginy i hasła w raporcie są zamaskowane.</small></div>
<script>
let cfg=null;const $=i=>document.getElementById(i),msg=(t,ok)=>{$('msg').textContent=t;$('msg').style.color=ok?'#39d98a':'#ff5b6e'};
const esc=s=>String(s||'').replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
function draw(){ $('accs').innerHTML=cfg.profiles.map((p,i)=>`<div class="acc"><div class="row"><div><label>Nazwa</label><input data-i="${i}" data-f="name" value="${esc(p.name)}"></div><div><label>Adres serwera</label><input data-i="${i}" data-f="server" value="${esc(p.server)}"></div></div><div class="row"><div><label>Login</label><input data-i="${i}" data-f="user" value="${esc(p.user)}"></div><div><label>Hasło</label><input data-i="${i}" data-f="pass" value="${esc(p.pass)}"></div></div><label><input type="radio" name="cur" ${cfg.currentId===p.id?'checked':''} onchange="cfg.currentId='${p.id}'" style="width:auto"> aktywne</label><button class="g" onclick="cfg.profiles.splice(${i},1);draw()">Usuń</button></div>`).join('')||'<small>Brak kont</small>';
 document.querySelectorAll('#accs input[data-f]').forEach(e=>e.oninput=()=>cfg.profiles[e.dataset.i][e.dataset.f]=e.value);
 $('latency').value=cfg.settings.latency;$('engine').value=cfg.settings.engine||'auto';$('autoAlt').checked=cfg.settings.autoAlt;$('deinterlace').checked=cfg.settings.deinterlace}
function addAcc(){const id=crypto.randomUUID?crypto.randomUUID():String(Date.now());cfg.profiles.push({id,name:'',server:'http://',user:'',pass:''});if(!cfg.currentId)cfg.currentId=id;draw()}
async function load(){try{const r=await fetch('/api/config?k='+$('k').value);if(!r.ok){msg(await r.text());return}cfg=await r.json();$('app').style.display='';draw();msg('Wczytano',1)}catch(e){msg('Brak połączenia z Apple TV')}}
async function send(o){const r=await fetch('/api/config?k='+$('k').value,{method:'POST',body:JSON.stringify(o)});msg(await r.text(),r.ok);return r.ok}
function save(){cfg.settings.latency=$('latency').value;cfg.settings.engine=$('engine').value;cfg.settings.autoAlt=$('autoAlt').checked;cfg.settings.deinterlace=$('deinterlace').checked;send(cfg)}
function exp(){const a=document.createElement('a');a.href=URL.createObjectURL(new Blob([JSON.stringify(cfg,null,1)],{type:'application/json'}));a.download='wuja-tv-kopia.json';a.click()}
async function imp(i){try{const o=JSON.parse(await i.files[0].text());if(await send(o)){cfg=o;draw()}}catch(e){msg('To nie jest plik kopii WUJA TV')}}
</script></html>
""" }
