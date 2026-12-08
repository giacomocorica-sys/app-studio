package it.corica.anestesia;

import android.app.AlertDialog;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.os.Build;

import com.google.android.gms.wearable.PutDataMapRequest;
import com.google.android.gms.wearable.Wearable;

import org.json.JSONArray;
import org.json.JSONObject;

import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;

/**
 * Collegamento con l'app dell'orologio.
 * Telefono → orologio: /paziente (paziente, pesi e dosi d'emergenza come li mostra la pagina).
 * Orologio → telefono: /registro/<t0> (registro dell'arresto), con conferma /ricevuto.
 */
final class WearPhone {
    private WearPhone() { }

    static SharedPreferences prefs(Context c) {
        return c.getApplicationContext().getSharedPreferences("wear", Context.MODE_PRIVATE);
    }

    // ---------- paziente verso l'orologio ----------

    static void sendPatient(Context c, String json) {
        SharedPreferences p = prefs(c);
        if (json == null || json.equals(p.getString("pazJson", ""))) return;
        try {
            JSONObject o = new JSONObject(json);
            long ts = System.currentTimeMillis();
            o.put("ts", ts);
            PutDataMapRequest r = PutDataMapRequest.create("/paziente");
            r.getDataMap().putString("json", o.toString());
            r.getDataMap().putLong("ts", ts);
            Wearable.getDataClient(c.getApplicationContext()).putDataItem(r.asPutDataRequest().setUrgent())
                    .addOnSuccessListener(x -> p.edit().putString("pazJson", json).apply());
        } catch (Throwable ignored) { } // senza Google Play services l'app funziona lo stesso
    }

    /** Chiave privata degli aggiornamenti anche all'orologio. */
    static void sendDist(Context c, String t) {
        try {
            PutDataMapRequest r = PutDataMapRequest.create("/dist");
            r.getDataMap().putString("t", t);
            Wearable.getDataClient(c.getApplicationContext()).putDataItem(r.asPutDataRequest().setUrgent());
        } catch (Throwable ignored) { }
    }

    // ---------- checklist delle emergenze ----------

    static void sendChecklist(Context c, String json) {
        try {
            PutDataMapRequest r = PutDataMapRequest.create("/checklist");
            r.getDataMap().putString("json", json);
            r.getDataMap().putLong("ts", System.currentTimeMillis());
            Wearable.getDataClient(c.getApplicationContext()).putDataItem(r.asPutDataRequest().setUrgent());
        } catch (Throwable ignored) { }
    }

    /** Spunta arrivata dall'orologio: subito nella pagina se aperta, altrimenti in coda. */
    static synchronized void onCheck(Context c, String json) {
        MainActivity a = MainActivity.live;
        try {
            JSONObject o = new JSONObject(json);
            if (a != null && a.web != null) {
                String js = "window.onWearCheck&&onWearCheck(" + JSONObject.quote(o.optString("k")) + "," + o.optInt("i") + "," + o.optBoolean("v") + ")";
                a.runOnUiThread(() -> a.web.evaluateJavascript(js, null));
                return;
            }
            JSONArray q = new JSONArray(prefs(c).getString("ckPending", "[]"));
            q.put(o);
            prefs(c).edit().putString("ckPending", q.toString()).apply();
        } catch (Exception ignored) { }
    }

    static synchronized String takePending(Context c) {
        String s = prefs(c).getString("ckPending", "[]");
        prefs(c).edit().remove("ckPending").apply();
        return s;
    }

    // ---------- registri dall'orologio ----------

    static JSONArray logs(Context c) {
        try { return new JSONArray(prefs(c).getString("logs", "[]")); } catch (Exception e) { return new JSONArray(); }
    }

    /** Salva (o aggiorna) un registro; true se è nuovo o diverso. */
    static synchronized boolean storeLog(Context c, String json) {
        try {
            JSONObject j = new JSONObject(json);
            long t0 = j.optLong("t0");
            if (t0 <= 0) return false;
            JSONArray a = logs(c), out = new JSONArray();
            boolean changed = true;
            out.put(j);
            for (int i = 0; i < a.length() && out.length() < 50; i++) {
                JSONObject o = a.optJSONObject(i);
                if (o == null) continue;
                if (o.optLong("t0") == t0) { changed = !o.toString().equals(j.toString()); continue; }
                out.put(o);
            }
            SharedPreferences.Editor e = prefs(c).edit().putString("logs", out.toString());
            if (changed) e.putLong("unseen", t0);
            e.apply();
            return changed;
        } catch (Exception e) { return false; }
    }

    static String mmss(long ms) {
        long s = Math.max(0, ms / 1000);
        return String.format(Locale.ITALY, "%02d:%02d", s / 60, s % 60);
    }

    static int count(JSONArray ev, String prefix) {
        int k = 0;
        for (int i = 0; i < ev.length(); i++) if (ev.optJSONObject(i) != null && ev.optJSONObject(i).optString("n").startsWith(prefix)) k++;
        return k;
    }

    static String title(JSONObject j) {
        long t0 = j.optLong("t0"), end = j.optLong("tEnd", t0);
        JSONArray ev = j.optJSONArray("ev");
        if (ev == null) ev = new JSONArray();
        return new SimpleDateFormat("dd/MM/yyyy HH:mm", Locale.ITALY).format(new Date(t0))
                + " · " + mmss(end - t0) + " · Shock " + count(ev, "Shock") + " · Adrenalina " + count(ev, "Adrenalina");
    }

    static String text(JSONObject j) {
        StringBuilder sb = new StringBuilder("Arresto cardiaco · registro dell'orologio\n").append(title(j)).append("\n\n");
        long t0 = j.optLong("t0");
        JSONArray ev = j.optJSONArray("ev");
        SimpleDateFormat f = new SimpleDateFormat("HH:mm:ss", Locale.ITALY);
        if (ev != null) for (int i = 0; i < ev.length(); i++) {
            JSONObject e = ev.optJSONObject(i);
            if (e == null) continue;
            sb.append(mmss(e.optLong("t") - t0)).append(" (").append(f.format(new Date(e.optLong("t")))).append(") ")
                    .append(e.optString("n")).append('\n');
        }
        return sb.toString().trim();
    }

    static void notifyLog(Context c, JSONObject j) {
        try {
            NotificationManager nm = c.getSystemService(NotificationManager.class);
            if (nm == null) return;
            if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel("orologio") == null)
                nm.createNotificationChannel(new NotificationChannel("orologio", "Registri dall'orologio", NotificationManager.IMPORTANCE_DEFAULT));
            PendingIntent pi = PendingIntent.getActivity(c, 3,
                    new Intent(Intent.ACTION_VIEW, Uri.parse("anestesia://orologio"), c, MainActivity.class)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                    PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
            android.app.Notification.Builder b = Build.VERSION.SDK_INT >= 26
                    ? new android.app.Notification.Builder(c, "orologio") : new android.app.Notification.Builder(c);
            b.setSmallIcon(R.drawable.ic_cuore)
                    .setContentTitle("Registro dell'arresto dall'orologio")
                    .setContentText(title(j))
                    .setStyle(new android.app.Notification.BigTextStyle().bigText(text(j)))
                    .setContentIntent(pi)
                    .setAutoCancel(true);
            nm.notify(9, b.build());
        } catch (Exception ignored) { }
    }

    // ---------- interfaccia nel telefono ----------

    /** Mostra il registro non ancora visto, altrimenti (se richiesto) l'elenco di tutti. */
    static void show(MainActivity a, boolean listIfNone) {
        SharedPreferences p = prefs(a);
        long un = p.getLong("unseen", 0);
        JSONArray all = logs(a);
        if (un > 0) {
            p.edit().putLong("unseen", 0).apply();
            for (int i = 0; i < all.length(); i++) {
                JSONObject o = all.optJSONObject(i);
                if (o != null && o.optLong("t0") == un) { detail(a, o); return; }
            }
        }
        if (!listIfNone) return;
        if (all.length() == 0) {
            new AlertDialog.Builder(a).setTitle("Registri dall'orologio")
                    .setMessage("Nessun registro ancora. Quando termini il cronometro sull'orologio, il registro arriva qui da solo.")
                    .setPositiveButton("OK", null).show();
            return;
        }
        String[] items = new String[all.length()];
        for (int i = 0; i < all.length(); i++) items[i] = title(all.optJSONObject(i));
        final JSONArray fa = all;
        new AlertDialog.Builder(a).setTitle("Registri dall'orologio")
                .setItems(items, (d, w) -> detail(a, fa.optJSONObject(w)))
                .setNegativeButton("Chiudi", null).show();
    }

    static void detail(MainActivity a, JSONObject j) {
        String t = text(j);
        new AlertDialog.Builder(a)
                .setTitle("Registro dall'orologio")
                .setMessage(t)
                .setPositiveButton("Carica nel cronometro", (d, w) -> loadIntoPage(a, j))
                .setNeutralButton("Condividi", (d, w) -> {
                    Intent s = new Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, t);
                    try { a.startActivity(Intent.createChooser(s, "Condividi il registro")); } catch (Exception ignored) { }
                })
                .setNegativeButton("Chiudi", null)
                .show();
    }

    /** Mette il registro nel cronometro delle Emergenze dell'app (solo se lì non ce n'è uno in corso). */
    static void loadIntoPage(MainActivity a, JSONObject j) {
        try {
            JSONObject cp = new JSONObject();
            cp.put("t0", j.optLong("t0")).put("on", false).put("tEnd", j.optLong("tEnd")).put("ev", j.optJSONArray("ev"));
            String js = "(function(s){try{var v=JSON.parse(localStorage.getItem('anest_cpr')||'null');"
                    + "if(v&&v.on)return 'busy';localStorage.setItem('anest_cpr',s);return 'ok'}catch(e){return 'err'}})("
                    + JSONObject.quote(cp.toString()) + ")";
            a.web.evaluateJavascript(js, r -> {
                if (r != null && r.contains("ok")) {
                    a.web.clearCache(false);
                    a.web.loadUrl("https://appassets.androidplatform.net/app/index.html?v=" + System.currentTimeMillis() + "#em");
                    android.widget.Toast.makeText(a, "Registro caricato nel cronometro delle Emergenze", android.widget.Toast.LENGTH_LONG).show();
                } else if (r != null && r.contains("busy")) {
                    android.widget.Toast.makeText(a, "Il cronometro del telefono è in corso: terminalo e riprova", android.widget.Toast.LENGTH_LONG).show();
                }
            });
        } catch (Exception ignored) { }
    }
}
