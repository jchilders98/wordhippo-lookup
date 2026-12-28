import Foundation

/// The local page that hosts the results. wordhippo.com's own page is never loaded in the panel:
/// we stream-parse it natively and append results to this template, so there are no ads, no
/// third-party scripts, and the first words show up while the download is still running.
enum ResultsHTML {
    static let page: String = #"""
<!doctype html>
<html><head><meta charset="utf-8">
<meta name="color-scheme" content="light dark">
<style>
:root{--fg:#1d1d1f;--dim:rgba(60,60,67,.62);--chip:rgba(0,0,0,.06);--chip-h:rgba(0,0,0,.12);--acc:#0a64d8;--sep:rgba(0,0,0,.10)}
@media (prefers-color-scheme:dark){:root{--fg:#f2f2f7;--dim:rgba(235,235,245,.58);--chip:rgba(255,255,255,.10);--chip-h:rgba(255,255,255,.19);--acc:#6cb2ff;--sep:rgba(255,255,255,.13)}}
*{box-sizing:border-box}
html,body{margin:0;height:100%;background:transparent;color:var(--fg);font:12.5px/1.4 -apple-system,BlinkMacSystemFont,"SF Pro Text",system-ui,sans-serif;-webkit-user-select:none;cursor:default;overflow:hidden;-webkit-font-smoothing:antialiased}
#wrap{display:flex;flex-direction:column;height:100%}
#tabs{display:flex;flex-direction:column;gap:2px;padding:4px 6px 5px;border-bottom:1px solid var(--sep);flex:0 0 auto;overflow:hidden;overflow-x:hidden}
.tabrow{display:flex;gap:2px;width:100%;overflow:hidden}
.tab{flex:1 1 0;min-width:0;text-align:center;padding:3px 2px;border-radius:6px;font-size:10.5px;line-height:1.25;color:var(--dim);cursor:pointer;white-space:nowrap}
.tabrow.ref .tab{font-size:10px;padding:3px 1px}
#tabs.who-on .tabrow.wh .tab{font-size:10px;padding:3px 1px}
.tab:hover{background:var(--chip)}
.tab.on{background:var(--chip-h);color:var(--fg);font-weight:600}
#scroll{flex:1 1 auto;overflow-y:auto;padding:2px 12px 30px}
#scroll::-webkit-scrollbar{width:8px}
#scroll::-webkit-scrollbar-thumb{background:var(--chip-h);border-radius:4px}
section{margin:0}
h3{font-size:10.5px;text-transform:uppercase;letter-spacing:.07em;color:var(--dim);margin:13px 0 3px;font-weight:600}
.desc{margin:1px 0 6px;color:var(--dim);font-size:11.5px}
.ex{margin:7px 0 0;color:var(--dim);font-size:11.5px;font-style:italic}
.words{display:flex;flex-wrap:wrap;gap:4px}
.wd,.more{padding:2px 8px;border-radius:11px;background:var(--chip);white-space:nowrap;cursor:pointer;transition:background .08s}
.wd:hover,.more:hover{background:var(--chip-h)}
.wd.fresh{animation:pop .16s ease-out}
.more{color:var(--acc)}
@keyframes pop{from{opacity:0;transform:translateY(2px)}to{opacity:1;transform:none}}
ol{margin:4px 0 2px;padding-left:19px}
li{margin:4px 0;-webkit-user-select:text}
.wl{color:var(--acc);cursor:pointer}
.wl:hover{text-decoration:underline}
.sent{margin:7px 0;padding-left:9px;border-left:2px solid var(--sep);-webkit-user-select:text}
.sent b{font-weight:650}
#skel{padding-top:12px}
.bar{height:20px;border-radius:11px;margin:0 4px 6px 0;display:inline-block;background:linear-gradient(90deg,var(--chip) 25%,var(--chip-h) 50%,var(--chip) 75%);background-size:200% 100%;animation:sh 1.1s linear infinite}
.bar.t{width:80px;height:10px;display:block;margin:0 0 9px;border-radius:5px}
@keyframes sh{from{background-position:200% 0}to{background-position:-200% 0}}
#empty{display:none;text-align:center;color:var(--dim);padding:40px 12px}
#empty a{color:var(--acc);cursor:pointer}
#hint{position:fixed;left:0;right:0;bottom:0;padding:5px 12px 7px;font-size:10.5px;color:var(--dim);text-align:center;pointer-events:none;background:linear-gradient(transparent,var(--bg-fade,transparent))}
#toast{position:fixed;left:50%;bottom:26px;transform:translateX(-50%) translateY(8px);background:rgba(30,30,32,.92);color:#fff;padding:5px 12px;border-radius:12px;font-size:11.5px;opacity:0;transition:opacity .15s,transform .15s;pointer-events:none;max-width:90%;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#toast.on{opacity:1;transform:translateX(-50%)}
#ax{display:none;flex:0 0 auto;margin:8px 10px 0;padding:8px 10px;border-radius:8px;background:rgba(255,196,0,.20);color:var(--fg);font-size:11.5px;line-height:1.35}
#ax.on{display:block}
#ax a{color:var(--acc);cursor:pointer;font-weight:600}
#gate{display:none;flex:0 0 auto;margin:8px 10px 0;padding:10px 12px;border-radius:8px;background:rgba(255,176,32,.28);border:1px solid rgba(196,120,0,.45);color:var(--fg);font-size:12.5px;line-height:1.4}
#gate.on{display:block}
#gate b{display:block;font-size:13px;margin:0 0 3px}
#gate a{display:inline-block;margin-top:6px;padding:4px 10px;border-radius:7px;background:var(--acc);color:#fff;cursor:pointer;font-weight:650;text-decoration:none}
#srcnote{display:none;color:var(--dim);font-size:10.5px;margin:8px 0 0}
#cm{position:fixed;z-index:50;display:none;min-width:150px;max-width:94%;padding:4px;border-radius:9px;background:rgba(246,246,248,.97);border:1px solid var(--sep);box-shadow:0 8px 28px rgba(0,0,0,.28);-webkit-backdrop-filter:blur(20px)}
@media (prefers-color-scheme:dark){#cm{background:rgba(44,44,48,.97)}}
#cm.on{display:block}
#cm .mi{padding:4px 10px;border-radius:5px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;cursor:default}
#cm .mi:hover{background:var(--acc);color:#fff}
#cm .mi.b{font-weight:650}
#cm .sp{height:1px;background:var(--sep);margin:4px 6px}
#scroll.slide{transition:transform .16s ease,opacity .16s ease}
.tab.whot{flex:0 0 auto;padding:3px 6px;color:var(--acc);font-weight:600}
.tab.whot.on{color:var(--fg)}
.tab.hide{display:none}
section.who{margin:0 0 4px}
section.who.hide{display:none}
section.who h3{display:flex;justify-content:space-between;align-items:baseline}
section.who h3 .st{font-weight:500;letter-spacing:0;text-transform:none;font-size:10.5px}
.wcard{display:flex;gap:10px;align-items:flex-start;margin:4px 0 2px}
.wcard img{width:64px;height:64px;object-fit:cover;object-position:50% 20%;border-radius:8px;flex:0 0 auto;background:var(--chip)}
.wct{font-size:14px;font-weight:650;color:var(--acc);cursor:pointer}
.wct:hover{text-decoration:underline}
.wdesc{color:var(--dim);font-size:11.5px;margin-top:1px}
.wx{margin:6px 0 2px;font-size:12px;line-height:1.42;-webkit-user-select:text}
.kv{display:flex;gap:8px;margin:5px 0;align-items:baseline}
.kl{flex:0 0 92px;color:var(--dim);font-size:11px;line-height:1.5}
.kvv{flex:1;display:flex;flex-wrap:wrap;gap:3px}
.kv.hl .kl{color:var(--fg);font-weight:600}
.ent{padding:1px 7px;border-radius:9px;background:var(--chip);font-size:11.5px;max-width:100%;overflow-wrap:anywhere;line-height:1.45}
.ent.go{cursor:pointer}
.ent.go:hover{background:var(--chip-h)}
.ent .ex{color:var(--acc);margin-left:4px;cursor:pointer;font-size:10px}
.choice{padding:5px 8px;margin:3px 0;border-radius:7px;background:var(--chip);cursor:pointer}
.choice:hover{background:var(--chip-h)}
.choice b{font-weight:600;display:block}
.choice span{color:var(--dim);font-size:11px}
.choice.sm{padding:3px 8px;margin:2px 0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font-size:11.5px}
.choice.sm b{display:inline;font-weight:500}
.choice.sm span{margin-left:6px}
.lnk{padding:4px 2px;border-bottom:1px solid var(--sep);cursor:pointer}
.lnk:last-child{border-bottom:0}
.lnk:hover .lt{text-decoration:underline;color:var(--acc)}
.lt{font-size:12px;line-height:1.35}
.ls{color:var(--dim);font-size:10.5px;margin-top:1px}
.hb{display:flex;align-items:center;gap:6px;margin:3px 0;font-size:11.5px}
.hb .bl{flex:0 0 150px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.hb .bt{flex:1;height:7px;border-radius:4px;background:var(--chip);overflow:hidden}
.hb .bt i{display:block;height:100%;border-radius:4px;background:#8e8e93}
.hb .bt i.d{background:#2f6fd6}.hb .bt i.r{background:#d23c3c}.hb .bt i.n{background:var(--acc)}
.hb .bv{flex:0 0 auto;color:var(--dim);font-variant-numeric:tabular-nums;font-size:11px}
.wn{color:var(--dim);font-size:11.5px;margin:4px 0}
.wn.err{color:#c77700}
.wsub{font-weight:600;font-size:11.5px;margin:9px 0 2px}
.wsub span{color:var(--dim);font-weight:400;margin-left:6px}
.wsrc{color:var(--dim);font-size:10.5px;margin:5px 0 0}
.wsrc a{color:var(--acc);cursor:pointer}
.wfoot{color:var(--dim);font-size:10.5px;margin:4px 0 0;font-style:italic}
.wload{display:block;height:9px;border-radius:5px;margin:7px 0;background:linear-gradient(90deg,var(--chip) 25%,var(--chip-h) 50%,var(--chip) 75%);background-size:200% 100%;animation:sh 1.1s linear infinite}
.refcard{margin:8px 0;padding:8px 10px;border-radius:8px;background:var(--chip);cursor:pointer}
.refcard:hover{background:var(--chip-h)}
.refcard .rt{font-size:12.5px;line-height:1.4;-webkit-user-select:text}
.refcard .rt mark{background:rgba(10,100,216,.22);color:inherit;border-radius:2px;padding:0 1px}
.refcard .ra{margin-top:4px;color:var(--dim);font-size:11px}
.refcard .rs{margin-top:2px;color:var(--dim);font-size:10.5px}
.refcard .rs a{color:var(--acc);cursor:pointer}
.refnote{color:var(--dim);font-size:11px;margin:8px 0 2px}
.reldiv{margin:14px 0 6px;padding-top:8px;border-top:1px solid var(--sep);color:var(--dim);font-size:10.5px;letter-spacing:.02em}
.qc{margin:8px 0;padding:10px;border-radius:8px;background:var(--chip)}
.qc .ql{display:block;height:9px;border-radius:5px;margin:0 0 7px;background:linear-gradient(90deg,var(--chip) 25%,var(--chip-h) 50%,var(--chip) 75%);background-size:200% 100%;animation:sh 1.1s linear infinite}
.qc .ql.s{width:42%;height:8px;margin:0}
.etym{margin:8px 0 10px;padding:9px 10px;border-radius:8px;background:var(--chip);cursor:pointer}
.etym:hover{background:var(--chip-h)}
.etym h3{margin:0 0 4px}
.etym .eo{color:var(--dim);font-size:11px;margin:0 0 6px}
.etym .et{font-size:12.5px;line-height:1.45;-webkit-user-select:text}
.etym .ea{margin-top:6px;color:var(--dim);font-size:11px}
.etymlinks{margin:8px 0 2px;color:var(--dim);font-size:11px}
.etymlinks a{color:var(--acc);cursor:pointer}
</style></head>
<body>
<div id="wrap">
  <div id="ax"><b>To replace a word in one click,</b> allow WordHippo Lookup under <span id="axpane">System Settings ▸ Privacy &amp; Security ▸ System &amp; App Protection Override</span>. If it isn’t listed, click + and add it from Applications. Lookups still work. <a id="axopen">Open Settings</a></div>
  <div id="gate"><b>WordHippo needs a browser check</b>Fallback results are shown below. Click the checkbox in the check window, or open it again here. <a id="gateopen">Complete the check</a></div>
  <div id="tabs"></div>
  <div id="scroll">
    <div id="skel"></div>
    <div id="srcnote"></div>
    <div id="content"></div>
    <div id="empty"></div>
  </div>
</div>
<div id="hint">Right-click a word to replace your selection</div>
<div id="toast"></div>
<div id="cm"></div>
<script>
(function(){
"use strict";
var post=function(m){try{window.webkit.messageHandlers.wh.postMessage(m)}catch(e){}};
var WH_TABS=[["synonyms","Synonyms"],["antonyms","Antonyms"],["meaning","Meaning"],["rhymes","Rhymes"],["sentences","Sentences"]];
var REF_TABS=[["etymology","Etymology"],["quotes","Quotes"],["lore","Phrase & Fable"],["wikiquote","Wikiquote"]];
var CAP=150, STEP=60;
var $=function(s){return document.querySelector(s)};
var cur=null, got=false, tabNow="synonyms", toastT=null;

var tabsEl=$("#tabs");
var rowWH=document.createElement("div"); rowWH.className="tabrow wh";
var rowRef=document.createElement("div"); rowRef.className="tabrow ref";
(function(){var d=document.createElement("div");d.className="tab whot hide";d.dataset.tab="who";d.textContent="Who?";d.title="Who is this? (sourced facts, no AI)";rowWH.appendChild(d)})();
WH_TABS.forEach(function(t){var d=document.createElement("div");d.className="tab";d.dataset.tab=t[0];d.textContent=t[1];rowWH.appendChild(d)});
REF_TABS.forEach(function(t){var d=document.createElement("div");d.className="tab";d.dataset.tab=t[0];d.textContent=t[1];rowRef.appendChild(d)});
tabsEl.appendChild(rowWH); tabsEl.appendChild(rowRef);

function skeleton(){
  var s=$("#skel"); s.innerHTML=""; s.style.display="block";
  var t=document.createElement("span"); t.className="bar t"; s.appendChild(t);
  var w=[54,70,48,82,60,44,76,58,66,50,72,46,64,80,52,68];
  w.forEach(function(x){var b=document.createElement("span");b.className="bar";b.style.width=x+"px";s.appendChild(b)});
}
function hideSkel(){var s=$("#skel"); s.style.display="none"; s.innerHTML=""}
function quoteSkeleton(){
  var s=$("#skel"); s.innerHTML=""; s.style.display="block";
  for(var i=0;i<3;i++){
    var c=document.createElement("div"); c.className="qc";
    [92,78,64].forEach(function(w){var l=document.createElement("span");l.className="ql";l.style.width=w+"%";c.appendChild(l)});
    var a=document.createElement("span"); a.className="ql s"; c.appendChild(a);
    s.appendChild(c);
  }
}

function newSec(title){
  var el=document.createElement("section");
  if(title){var h=document.createElement("h3");h.textContent=title;el.appendChild(h)}
  $("#content").appendChild(el);
  cur={el:el,words:null,hidden:[],more:null,ol:null,count:0};
  return cur;
}
function sec(){return cur||newSec(null)}
function chip(t,l,fresh){
  var d=document.createElement("span");d.className="wd"+(fresh?" fresh":"");d.textContent=t;d.dataset.t=t;d.dataset.l=l;return d;
}
function moreLabel(s){return "more \u276F ("+s.hidden.length+")"}
function addWord(t,l,m){
  var s=sec();
  if(!s.words){s.words=document.createElement("div");s.words.className="words";s.el.appendChild(s.words)}
  if(m||s.count>=CAP){
    s.hidden.push([t,l]);
    if(!s.more){s.more=document.createElement("span");s.more.className="more";s.more._s=s;s.words.appendChild(s.more)}
    s.more.textContent=moreLabel(s);
    return;
  }
  s.words.insertBefore(chip(t,l,true),s.more||null);
  s.count++;
}
function revealMore(s){
  var n=Math.min(STEP,s.hidden.length);
  for(var i=0;i<n;i++){var h=s.hidden.shift();s.words.insertBefore(chip(h[0],h[1],true),s.more);s.count++}
  if(s.hidden.length){s.more.textContent=moreLabel(s)}else{s.more.remove();s.more=null}
}
function para(cls,txt){var p=document.createElement("div");p.className=cls;p.textContent=txt;sec().el.appendChild(p)}
function addDef(h){var s=sec();if(!s.ol){s.ol=document.createElement("ol");s.el.appendChild(s.ol)}var li=document.createElement("li");li.innerHTML=h;s.ol.appendChild(li)}
function addSent(h){var p=document.createElement("div");p.className="sent";p.innerHTML=h;sec().el.appendChild(p)}

function apply(evs){
  if(!evs||!evs.length)return;
  if(!got){got=true;hideSkel();$("#empty").style.display="none"}
  for(var i=0;i<evs.length;i++){
    var e=evs[i];
    switch(e.t){
      case "sec":newSec(e.s);break;
      case "desc":para("desc",e.s);break;
      case "ex":para("ex",e.s);break;
      case "w":addWord(e.w,e.l,e.m===1);break;
      case "def":addDef(e.h);break;
      case "sent":addSent(e.h);break;
    }
  }
}
function pruneEmpty(){
  var secs=$("#content").children;
  for(var i=secs.length-1;i>=0;i--){var s=secs[i];if(s.children.length<=1&&s.querySelector("h3"))s.remove()}
}
function done(){
  hideSkel(); pruneEmpty();
  if(!$("#content").children.length){
    var e=$("#empty");e.textContent="No results for this word.";e.style.display="block";
  }
}
function fail(msg){
  hideSkel(); var e=$("#empty"); e.innerHTML="";
  e.appendChild(document.createTextNode((msg||"Couldn\u2019t reach WordHippo.")+" "));
  var a=document.createElement("a");a.id="retry";a.textContent="Retry";e.appendChild(a);e.style.display="block";
}
function reset(tab,slide){
  tabNow=tab; got=false; cur=null;
  $("#content").innerHTML=""; $("#empty").style.display="none"; $("#scroll").scrollTop=0;
  Array.prototype.forEach.call(document.querySelectorAll(".tab"),function(t){t.classList.toggle("on",t.dataset.tab===tab)});
  skeleton();
  if(slide) startSlide(slide);
}
function startSlide(dir){
  var s=$("#scroll");
  s.classList.remove("slide");
  s.style.transition="none";
  s.style.transform="translateX("+(dir*28)+"px)";
  s.style.opacity="0";
  s.offsetWidth;
  s.classList.add("slide");
  s.style.transition="";
  s.style.transform="translateX(0)";
  s.style.opacity="1";
  clearTimeout(s._t);
  s._t=setTimeout(function(){s.classList.remove("slide");s.style.transform="";s.style.opacity=""},200);
}
function setAccess(on,pane){
  if(pane){var p=$("#axpane"); if(p) p.textContent=pane}
  $("#ax").classList.toggle("on",!on);
}
function setGate(on){$("#gate").classList.toggle("on",!!on)}
function setSource(s){
  var n=$("#srcnote");
  if(s){n.textContent=s;n.style.display="block"} else {n.textContent="";n.style.display="none"}
}
function replaceAll(evs){
  var st=$("#scroll").scrollTop;
  got=false; cur=null; $("#content").innerHTML="";
  apply(evs); done();
  $("#scroll").scrollTop=st;
}
function toast(msg){
  var t=$("#toast"); t.textContent=msg; t.classList.add("on");
  clearTimeout(toastT); toastT=setTimeout(function(){t.classList.remove("on")},1800);
}
function setHint(s){$("#hint").textContent=s}

/* ---------- Who is this? ---------- */
var slots={};
function el(tag,cls,txt){var e=document.createElement(tag);if(cls)e.className=cls;if(txt!=null)e.textContent=txt;return e}
function safeURL(u){return (typeof u==="string"&&/^https?:\/\//i.test(u))?u:null}
function setWho(avail){var t=document.querySelector('.tab[data-tab="who"]');if(t)t.classList.toggle("hide",!avail);tabsEl.classList.toggle("who-on",!!avail)}
function setEtymology(avail){var t=document.querySelector('.tab[data-tab="etymology"]');if(t)t.classList.toggle("hide",!avail)}
function whoReset(layout,slide){
  tabNow="who"; got=true; cur=null; slots={};
  hideSkel(); $("#content").innerHTML=""; $("#empty").style.display="none"; $("#scroll").scrollTop=0;
  setWho(true);
  Array.prototype.forEach.call(document.querySelectorAll(".tab"),function(t){t.classList.toggle("on",t.dataset.tab==="who")});
  whoLayout(layout);
  if(slide) startSlide(slide);
}
function loadingBody(note){
  var b=el("div","wb"); if(note)b.appendChild(el("div","wn",note));
  [92,74,84].forEach(function(w){var x=el("span","wload");x.style.width=w+"%";b.appendChild(x)}); return b;
}
function whoLayout(layout){
  if(tabNow!=="who")return;
  var c=$("#content"), want={};
  layout.forEach(function(L){
    want[L.id]=1;
    var s=slots[L.id];
    if(!s){s=el("section","who");s.dataset.id=L.id;var h=el("h3");h.appendChild(el("span",null,L.title));s.appendChild(h);s.appendChild(loadingBody());slots[L.id]=s}
    s.classList.remove("hide"); c.appendChild(s);
  });
  for(var k in slots){ if(!want[k]) slots[k].classList.add("hide") }
}
function whoSection(S){
  if(tabNow!=="who")return;
  var s=slots[S.id]; if(!s){whoLayout([{id:S.id,title:S.title||S.id}]);s=slots[S.id]}
  if(S.state==="hidden"){s.classList.add("hide");return}
  s.innerHTML="";
  var h=el("h3"); h.appendChild(el("span",null,S.title||""));
  if(S.state==="loading")h.appendChild(el("span","st","loading…"));
  s.appendChild(h);
  if(S.state==="loading"&&!(S.rows&&S.rows.length)){s.appendChild(loadingBody(S.note));return}
  if(S.note)s.appendChild(el("div","wn"+(S.state==="error"?" err":""),S.note));
  (S.rows||[]).forEach(function(r){var n=row(r);if(n)s.appendChild(n)});
  if(S.src&&S.src.length){
    var f=el("div","wsrc","Source: ");
    S.src.forEach(function(x,i){if(i)f.appendChild(document.createTextNode(" · "));var a=el("a",null,x.t);if(safeURL(x.u))a.dataset.u=x.u;f.appendChild(a)});
    s.appendChild(f);
  }
  if(S.foot)s.appendChild(el("div","wfoot",S.foot));
}
function row(r){
  switch(r.k){
    case "card":{
      var w=el("div"),c=el("div","wcard");
      if(safeURL(r.img)){var im=el("img");im.src=r.img;im.alt="";im.onerror=function(){im.remove()};c.appendChild(im)}
      var t=el("div"),a=el("div","wct",r.title);if(safeURL(r.u))a.dataset.u=r.u;t.appendChild(a);
      if(r.desc)t.appendChild(el("div","wdesc",r.desc)); c.appendChild(t); w.appendChild(c);
      if(r.text)w.appendChild(el("div","wx",r.text)); return w}
    case "kv":{
      var d=el("div","kv"+(r.hl?" hl":"")); d.appendChild(el("span","kl",r.label)); var v=el("span","kvv");
      (r.items||[]).forEach(function(it){
        var e=el("span","ent"+(it.who?" go":""),it.t); if(it.who){e.dataset.who=it.who;e.title="Who is "+it.who+"?"}
        if(safeURL(it.u)){var x=el("span","ex","\u2197");x.dataset.u=it.u;x.title="Open source";e.appendChild(x)}
        v.appendChild(e)});
      if(r.more){v.appendChild(el("span","ent","+"+r.more))}
      d.appendChild(v); return d}
    case "choice":{var d=el("div","choice"+(r.sm?" sm":""));d.dataset.wiki=r.wiki||"";d.appendChild(el("b",null,r.t));if(r.sub)d.appendChild(el("span",null,r.sub));return d}
    case "link":{var d=el("div","lnk");if(safeURL(r.u))d.dataset.u=r.u;d.appendChild(el("div","lt",r.t));if(r.sub)d.appendChild(el("div","ls",r.sub));return d}
    case "bar":{var d=el("div","hb");d.appendChild(el("span","bl",r.label));d.title=r.label;var t=el("span","bt"),i=el("i",r.tone||"");i.style.width=Math.max(2,Math.round((r.frac||0)*100))+"%";t.appendChild(i);d.appendChild(t);d.appendChild(el("span","bv",r.val));return d}
    case "text":return el("div","wn",r.t);
    case "sub":{var d=el("div","wsub",r.t);if(r.meta)d.appendChild(el("span",null,r.meta));return d}
  }
  return null;
}
function closeMenu(){$("#cm").classList.remove("on")}
function showMenu(x,y,items){
  var m=$("#cm"); m.innerHTML="";
  items.forEach(function(it){
    if(it.sep){var s=document.createElement("div");s.className="sp";m.appendChild(s);return}
    var d=document.createElement("div"); d.className="mi"+(it.bold?" b":"");
    d.textContent=it.label; d._a=it.action; d._g=it.arg; m.appendChild(d);
  });
  m.classList.add("on"); m.style.left="0px"; m.style.top="0px";
  var w=m.offsetWidth,h=m.offsetHeight,W=window.innerWidth,Hh=window.innerHeight;
  m.style.left=Math.max(4,Math.min(x,W-w-4))+"px";
  m.style.top=Math.max(4,Math.min(y,Hh-h-4))+"px";
}
document.addEventListener("click",function(e){
  var el=e.target; if(!el||!el.closest)return;
  var mi=el.closest(".mi"); if(mi){closeMenu();post({type:"menuAction",action:mi._a,arg:mi._g});return}
  if($("#cm").classList.contains("on")){closeMenu();return}
  var t=el.closest(".tab"); if(t){post({type:"tab",tab:t.dataset.tab});return}
  var u=el.closest("[data-u]"); if(u){post({type:"openURL",url:u.dataset.u});return}
  var rc=el.closest(".refcard"); if(rc){post({type:"copyRef",text:rc.dataset.copy||""});return}
  var et=el.closest(".etym"); if(et){post({type:"copyRef",text:et.dataset.copy||""});return}
  var w=el.closest(".wd");
  if(w){ if(e.altKey){post({type:"replace",text:w.dataset.t});return}
         post({type:"lookup",word:w.dataset.l});return}
  var l=el.closest(".wl");
  if(l){ if(e.altKey){post({type:"replace",text:l.textContent});return}
         post({type:"lookup",word:l.dataset.w});return}
  var m=el.closest(".more"); if(m){revealMore(m._s);return}
  var wh=el.closest("[data-who]"); if(wh){post({type:"whoLookup",name:wh.dataset.who});return}
  var ch=el.closest("[data-wiki]"); if(ch&&ch.dataset.wiki){post({type:"whoPick",wiki:ch.dataset.wiki});return}
  if(el.closest("#retry")){post({type:"retry"});return}
  if(el.closest("#gateopen")){post({type:"challenge"});return}
  if(el.closest("#axopen")){post({type:"access"});return}
});
document.addEventListener("contextmenu",function(e){e.preventDefault()});
function wordAt(el){
  if(!el||!el.closest)return null;
  var w=el.closest(".wd"); if(w)return [w.dataset.t,w.dataset.l];
  var l=el.closest(".wl"); if(l)return [l.textContent,l.dataset.w];
  return null;
}
function hit(x,y){
  var el=document.elementFromPoint(x,y);
  if(el&&el.closest){
    var card=el.closest(".refcard");
    if(card)return [card.dataset.copy||"", card.dataset.lookup||"", "ref"];
    var etym=el.closest(".etym");
    if(etym)return [etym.dataset.copy||"", "", "ref"];
  }
  return wordAt(el);
}
var hov="";
document.addEventListener("mouseover",function(e){
  var k=wordAt(e.target), s=k?k.join("|"):"";
  if(s===hov)return; hov=s;
  if(k)post({type:"hover",text:k[0],lookup:k[1]}); else post({type:"hover"});
});
document.addEventListener("mouseleave",function(){hov="";post({type:"hover"})});
function firstChip(){
  var c=document.querySelector(".wd"); if(!c)return null;
  var r=c.getBoundingClientRect(); return [r.left+r.width/2,r.top+r.height/2,c.dataset.t];
}

var accX=0,accY=0,navLock=false,navT=null;
window.addEventListener("wheel",function(e){
  closeMenu();
  accX+=e.deltaX; accY+=e.deltaY;
  if(Math.abs(accX)+Math.abs(accY)>120){
    var horiz=Math.abs(accX)>Math.abs(accY)*1.4 && Math.abs(accX)>40;
    if(horiz&&!navLock){
      navLock=true;
      post({type:"nav",dir:accX>0?-1:1});
      clearTimeout(navT);
      navT=setTimeout(function(){navLock=false;accX=0;accY=0},450);
    }
    if(!horiz){accX=0;accY=0}
  }
}, {passive:true});

function refReset(tab,slide){
  tabNow=tab; got=true; cur=null;
  hideSkel(); $("#content").innerHTML=""; $("#empty").style.display="none"; $("#scroll").scrollTop=0;
  Array.prototype.forEach.call(document.querySelectorAll(".tab"),function(t){t.classList.toggle("on",t.dataset.tab===tab)});
  if(tab==="wikiquote"||tab==="etymology") quoteSkeleton(); else skeleton();
  if(slide) startSlide(slide);
}
function headingDup(heading, text){
  var h=String(heading||"").replace(/\s+/g," ").trim().toLowerCase();
  var t=String(text||"").replace(/<[^>]+>/g,"").replace(/\s+/g," ").trim().toLowerCase();
  if(!h||!t)return false;
  return t.indexOf(h)===0 || h.indexOf(t)===0;
}
function refShow(payload){
  hideSkel();
  var c=$("#content"); c.innerHTML="";
  $("#empty").style.display="none";
  if(payload.note){c.appendChild(el("div","refnote",payload.note))}
  var hits=payload.hits||[];
  var related=payload.related||[];
  if(!hits.length && !related.length){
    var e=$("#empty"); e.textContent=payload.empty||"No results for this word."; e.style.display="block";
    return;
  }
  hits.forEach(function(h){c.appendChild(refCard(h))});
  if(related.length) appendRelated(c, payload.relatedHeader, related);
}
function refCard(h){
  var card=el("div","refcard");
  card.dataset.copy=h.copy||h.body||"";
  card.dataset.lookup=h.lookup||"";
  var t=el("div","rt"); t.innerHTML=h.snippet||h.body||h.title||""; card.appendChild(t);
  var meta=[]; if(h.author)meta.push(h.author);
  if(h.heading && !headingDup(h.heading, h.body||h.snippet||""))meta.unshift(h.heading);
  if(meta.length)card.appendChild(el("div","ra",meta.join(" · ")));
  var src=el("div","rs");
  src.appendChild(document.createTextNode(h.source||""));
  if(h.url){src.appendChild(document.createTextNode(" · ")); var a=el("a",null,"Source"); a.dataset.u=h.url; src.appendChild(a)}
  card.appendChild(src);
  return card;
}
function appendRelated(c, header, related){
  if(document.getElementById("related")) document.getElementById("related").remove();
  var box=el("div"); box.id="related";
  if(header) box.appendChild(el("div","reldiv",header));
  related.forEach(function(h){box.appendChild(refCard(h))});
  c.appendChild(box);
}
function etymShow(payload){
  hideSkel();
  var c=$("#content"); c.innerHTML="";
  $("#empty").style.display="none";
  var senses=payload.senses||[];
  if(!senses.length){
    var e=$("#empty"); e.textContent=payload.empty||"No etymology found"; e.style.display="block";
    return;
  }
  senses.forEach(function(s){
    var box=el("div","etym");
    box.dataset.copy=payload.copy||"";
    if(senses.length>1 && s.heading){var h=el("h3",null,s.heading); box.appendChild(h)}
    if(s.origin) box.appendChild(el("div","eo",s.origin));
    box.appendChild(el("div","et",s.text||""));
    if(s.firstAttested) box.appendChild(el("div","ea",s.firstAttested));
    c.appendChild(box);
  });
  var links=el("div","etymlinks");
  links.appendChild(document.createTextNode(payload.note||"Wiktionary · CC BY-SA"));
  if(payload.wiktionary){links.appendChild(document.createTextNode(" · ")); var a=el("a",null,"Wiktionary"); a.dataset.u=payload.wiktionary; links.appendChild(a)}
  if(payload.etymonline){links.appendChild(document.createTextNode(" · ")); var b=el("a",null,"Etymonline"); b.dataset.u=payload.etymonline; links.appendChild(b)}
  c.appendChild(links);
}
function refAppendRelated(payload){
  var st=$("#scroll").scrollTop;
  var c=$("#content");
  $("#empty").style.display="none";
  hideSkel();
  appendRelated(c, payload.header, payload.hits||[]);
  $("#scroll").scrollTop=st;
}
window.WH={setWho:setWho,setEtymology:setEtymology,setGate:setGate,setSource:setSource,whoReset:whoReset,whoLayout:whoLayout,whoSection:whoSection,showMenu:showMenu,closeMenu:closeMenu,apply:apply,done:done,fail:fail,reset:reset,replaceAll:replaceAll,toast:toast,setHint:setHint,setAccess:setAccess,hit:hit,firstChip:firstChip,refReset:refReset,refShow:refShow,etymShow:etymShow,refAppendRelated:refAppendRelated};
post({type:"ready"});
})();
</script></body></html>
"""#
}
