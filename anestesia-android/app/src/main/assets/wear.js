// Invia all'orologio paziente, pesi e dosi d'emergenza così come li mostra la pagina.
// Iniettato dall'app Android a ogni caricamento: la pagina non ha bisogno di saperne nulla.
(function () {
  if (window.__wear || !window.AndroidApp || !('wearData' in AndroidApp)) return;
  window.__wear = 1;
  var last = '', tm = 0;
  function txt(e) { return e ? (e.innerText || e.textContent || '').replace(/\s+/g, ' ').trim() : ''; }
  function snd() {
    try {
      var q = document.getElementById('q');
      if (q && q.value.trim()) return; // ricerca attiva: l'elenco dei farmaci è filtrato
      var st = JSON.parse(localStorage.getItem('anestesia_v1') || '{}');
      var o = { pt: st.pt || {}, ws: [], bmi: txt(document.getElementById('bm')), em: [], dr: [] };
      document.querySelectorAll('#ws > div').forEach(function (d) {
        o.ws.push({ v: txt(d.querySelector('b')), l: txt(d.querySelector('span')) });
      });
      document.querySelectorAll('#el .ec').forEach(function (e) {
        var l = [];
        e.querySelectorAll('li').forEach(function (li) { l.push(txt(li)); });
        o.em.push({ t: txt(e.querySelector('h3')), l: l });
      });
      var g = '', dl = document.getElementById('dl');
      if (dl) for (var i = 0; i < dl.children.length; i++) {
        var c = dl.children[i];
        if (c.classList.contains('grp')) { g = txt(c); continue; }
        if (!c.classList.contains('dr')) continue;
        var lb = c.querySelector('.lb');
        if (!lb || !/\bc-(ind|nmb|rev|vas|ach)\b/.test(lb.className)) continue;
        var sp = lb.querySelector('span');
        var n = sp ? (sp.firstChild ? sp.firstChild.textContent : txt(sp)) : '';
        var ml = c.querySelector('.ml');
        o.dr.push({ g: g, n: (n || '').trim(), d: txt(c.querySelector('.dd .d')),
          ml: txt(ml && ml.querySelector('b')), c: txt(ml && ml.querySelector('.m')) });
      }
      if (!o.em.length) return;
      var j = JSON.stringify(o);
      if (j === last) return;
      last = j;
      AndroidApp.wearData(j);
    } catch (e) { }
  }
  function later() { clearTimeout(tm); tm = setTimeout(snd, 1200); }
  ['input', 'change', 'click'].forEach(function (t) { document.addEventListener(t, later, true); });
  setTimeout(snd, 800);
})();
