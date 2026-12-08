package it.corica.anestesia.wear;

import android.content.Context;
import android.content.SharedPreferences;

import androidx.core.content.ContextCompat;
import androidx.wear.tiles.TileService;

import org.json.JSONArray;
import org.json.JSONObject;

import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Date;
import java.util.List;
import java.util.Locale;

/**
 * Sessione dell'arresto cardiaco. Il formato JSON è lo stesso del cronometro dell'app del telefono
 * ({t0, on, tEnd, ev:[{n,t}]}), così il registro può essere caricato lì così com'è.
 */
final class Rcp {
    static final long CICLO = 120_000L;   // controllo del ritmo ogni 2 minuti
    static final long ADR = 180_000L;     // promemoria adrenalina dopo 3 minuti

    static final String INIZIO = "Inizio RCP", FINE = "Fine RCP", RITMO = "Controllo del ritmo",
            SHOCK = "Shock", ADRENALINA = "Adrenalina 1 mg", ROSC = "ROSC", RIPRESA = "Ripresa RCP",
            VIA_AEREA = "Via aerea avanzata";

    static final class Ev {
        final String n; final long t;
        Ev(String n, long t) { this.n = n; this.t = t; }
    }

    long t0, tEnd;
    boolean on;
    final List<Ev> ev = new ArrayList<>();

    private static Rcp cur;

    static synchronized Rcp get(Context c) {
        if (cur == null) {
            cur = new Rcp();
            try {
                String s = prefs(c).getString("cur", null);
                if (s != null) cur.read(new JSONObject(s));
            } catch (Exception ignored) { }
        }
        return cur;
    }

    static SharedPreferences prefs(Context c) {
        return c.getApplicationContext().getSharedPreferences("rcp", Context.MODE_PRIVATE);
    }

    void save(Context c) { prefs(c).edit().putString("cur", toJson().toString()).apply(); }

    // ---------- azioni ----------

    static synchronized void start(Context c) {
        Rcp r = get(c);
        if (r.on) return;
        long now = System.currentTimeMillis();
        r.t0 = now; r.tEnd = 0; r.on = true;
        r.ev.clear();
        r.ev.add(new Ev(INIZIO, now));
        r.save(c);
        ContextCompat.startForegroundService(c, new android.content.Intent(c, RcpService.class));
        updateTile(c);
    }

    static synchronized void add(Context c, String n) {
        Rcp r = get(c);
        if (!r.on) { start(c); r = get(c); }
        r.ev.add(new Ev(n, System.currentTimeMillis()));
        r.save(c);
        RcpService.refresh(c);
    }

    /** Annulla l'ultimo evento (mai l'inizio). */
    static synchronized String undo(Context c) {
        Rcp r = get(c);
        if (!r.on || r.ev.size() <= 1) return null;
        Ev e = r.ev.remove(r.ev.size() - 1);
        r.save(c);
        RcpService.refresh(c);
        return e.n;
    }

    /** Termina, archivia e invia il registro al telefono. */
    static synchronized JSONObject stop(Context c) {
        Rcp r = get(c);
        if (!r.on) return null;
        long now = System.currentTimeMillis();
        r.ev.add(new Ev(FINE, now));
        r.on = false; r.tEnd = now;
        JSONObject j = r.toJson();
        archive(c, j);
        r.save(c);
        c.stopService(new android.content.Intent(c, RcpService.class));
        updateTile(c);
        Sync.sendLog(c, j);
        return j;
    }

    static void updateTile(Context c) {
        try { TileService.getUpdater(c).requestUpdate(RcpTile.class); } catch (Exception ignored) { }
    }

    // ---------- letture ----------

    /** In ROSC se l'ultimo tra ROSC e Ripresa RCP è un ROSC: i promemoria sono in pausa. */
    boolean inRosc() {
        for (int i = ev.size() - 1; i >= 0; i--) {
            String n = ev.get(i).n;
            if (ROSC.equals(n)) return true;
            if (RIPRESA.equals(n)) return false;
        }
        return false;
    }

    /** Inizio del ciclo di 2 minuti in corso: inizio, ultimo controllo del ritmo, shock o ripresa. */
    long cycleStart() {
        for (int i = ev.size() - 1; i >= 0; i--) {
            String n = ev.get(i).n;
            if (INIZIO.equals(n) || RITMO.equals(n) || SHOCK.equals(n) || RIPRESA.equals(n)) return ev.get(i).t;
        }
        return t0;
    }

    Ev lastAdr() {
        for (int i = ev.size() - 1; i >= 0; i--) if (ev.get(i).n.startsWith("Adrenalina")) return ev.get(i);
        return null;
    }

    int count(String prefix) {
        int k = 0;
        for (Ev e : ev) if (e.n.startsWith(prefix)) k++;
        return k;
    }

    /** Nome dell'amiodarone secondo ERC: 300 mg la prima volta, poi 150 mg. */
    String nextAmio() {
        int k = count("Amiodarone");
        return k == 0 ? "Amiodarone 300 mg" : k == 1 ? "Amiodarone 150 mg" : "Amiodarone";
    }

    // ---------- JSON ----------

    JSONObject toJson() {
        JSONObject o = new JSONObject();
        try {
            o.put("t0", t0); o.put("on", on);
            if (tEnd > 0) o.put("tEnd", tEnd);
            JSONArray a = new JSONArray();
            for (Ev e : ev) a.put(new JSONObject().put("n", e.n).put("t", e.t));
            o.put("ev", a);
            o.put("fonte", "orologio");
        } catch (Exception ignored) { }
        return o;
    }

    void read(JSONObject o) {
        t0 = o.optLong("t0"); tEnd = o.optLong("tEnd"); on = o.optBoolean("on");
        ev.clear();
        JSONArray a = o.optJSONArray("ev");
        if (a != null) for (int i = 0; i < a.length(); i++) {
            JSONObject e = a.optJSONObject(i);
            if (e != null) ev.add(new Ev(e.optString("n"), e.optLong("t")));
        }
    }

    static Rcp from(JSONObject o) { Rcp r = new Rcp(); r.read(o); return r; }

    // ---------- archivio dei registri ----------

    static synchronized JSONArray archive(Context c) {
        try { return new JSONArray(prefs(c).getString("archivio", "[]")); } catch (Exception e) { return new JSONArray(); }
    }

    private static void archive(Context c, JSONObject j) {
        JSONArray a = archive(c), out = new JSONArray();
        try {
            JSONObject x = new JSONObject(j.toString());
            x.put("stato", "da inviare");
            out.put(x);
        } catch (Exception ignored) { }
        for (int i = 0; i < a.length() && out.length() < 30; i++) {
            JSONObject o = a.optJSONObject(i);
            if (o != null && o.optLong("t0") != j.optLong("t0")) out.put(o);
        }
        prefs(c).edit().putString("archivio", out.toString()).apply();
    }

    static synchronized void setStato(Context c, long t0, String stato) {
        JSONArray a = archive(c);
        for (int i = 0; i < a.length(); i++) {
            JSONObject o = a.optJSONObject(i);
            if (o != null && o.optLong("t0") == t0) {
                // «ricevuto» non torna mai indietro a «inviato»
                if (!("ricevuto".equals(o.optString("stato")) && !"ricevuto".equals(stato)))
                    try { o.put("stato", stato); } catch (Exception ignored) { }
            }
        }
        prefs(c).edit().putString("archivio", a.toString()).apply();
    }

    static synchronized void remove(Context c, long t0) {
        JSONArray a = archive(c), out = new JSONArray();
        for (int i = 0; i < a.length(); i++) {
            JSONObject o = a.optJSONObject(i);
            if (o != null && o.optLong("t0") != t0) out.put(o);
        }
        prefs(c).edit().putString("archivio", out.toString()).apply();
    }

    // ---------- testo ----------

    static String mmss(long ms) {
        long s = Math.max(0, ms / 1000);
        return String.format(Locale.ITALY, "%02d:%02d", s / 60, s % 60);
    }

    static String ora(long t) { return new SimpleDateFormat("HH:mm:ss", Locale.ITALY).format(new Date(t)); }

    static String data(long t) { return new SimpleDateFormat("dd/MM HH:mm", Locale.ITALY).format(new Date(t)); }

    String riepilogo() {
        long end = tEnd > 0 ? tEnd : System.currentTimeMillis();
        return mmss(end - t0) + " · Shock " + count(SHOCK) + " · Adr " + count("Adrenalina");
    }
}
