package it.corica.servus.wear;

import android.content.Context;
import android.content.SharedPreferences;

import com.google.android.gms.wearable.Node;
import com.google.android.gms.wearable.Wearable;

import org.json.JSONArray;
import org.json.JSONObject;

import java.nio.charset.StandardCharsets;
import java.util.List;

/** Carte ricevute dal telefono e risultati da rimandargli. */
final class Store {
    private Store() { }

    static SharedPreferences prefs(Context c) { return c.getApplicationContext().getSharedPreferences("servus_wear", Context.MODE_PRIVATE); }

    static JSONArray deck(Context c) {
        try { return new JSONArray(prefs(c).getString("deck", "[]")); } catch (Exception e) { return new JSONArray(); }
    }

    static void setDeck(Context c, String json) {
        try { new JSONArray(json); prefs(c).edit().putString("deck", json).putLong("deckTs", System.currentTimeMillis()).apply(); } catch (Exception ignored) { }
    }

    static synchronized void addResult(Context c, String k, boolean ok) {
        try {
            JSONArray r = new JSONArray(prefs(c).getString("res", "[]"));
            JSONObject o = new JSONObject();
            o.put("k", k); o.put("ok", ok); o.put("t", System.currentTimeMillis());
            r.put(o);
            while (r.length() > 500) r.remove(0);
            String day = new java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.ROOT).format(new java.util.Date());
            SharedPreferences p = prefs(c);
            int g = day.equals(p.getString("day", "")) ? p.getInt("good", 0) : 0;
            int b = day.equals(p.getString("day", "")) ? p.getInt("bad", 0) : 0;
            if (ok) g++; else b++;
            p.edit().putString("res", r.toString()).putString("day", day).putInt("good", g).putInt("bad", b).apply();
        } catch (Exception ignored) { }
        send(c);
    }

    static int[] today(Context c) {
        SharedPreferences p = prefs(c);
        String day = new java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.ROOT).format(new java.util.Date());
        if (!day.equals(p.getString("day", ""))) return new int[]{0, 0};
        return new int[]{p.getInt("good", 0), p.getInt("bad", 0)};
    }

    /** Manda i risultati al telefono; se non è raggiungibile restano in coda per la prossima volta. */
    static void send(Context ctx) {
        Context c = ctx.getApplicationContext();
        final String res = prefs(c).getString("res", "[]");
        if ("[]".equals(res)) return;
        try {
            Wearable.getNodeClient(c).getConnectedNodes().addOnSuccessListener((List<Node> nodes) -> {
                if (nodes == null || nodes.isEmpty()) return;
                byte[] data = res.getBytes(StandardCharsets.UTF_8);
                for (Node n : nodes) {
                    Wearable.getMessageClient(c).sendMessage(n.getId(), "/risultati", data).addOnSuccessListener(x -> {
                        synchronized (Store.class) {
                            if (res.equals(prefs(c).getString("res", "[]"))) prefs(c).edit().putString("res", "[]").apply();
                        }
                    });
                }
            });
        } catch (Throwable ignored) { }
    }
}
