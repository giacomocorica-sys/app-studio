package it.corica.servus;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.widget.Toast;

import org.json.JSONArray;
import org.json.JSONObject;

/** Riceve le parole salvate da Folio ("Salva in Servus") e le mette in coda per il ripasso. */
public class WordReceiver extends BroadcastReceiver {
    static final String ACT = "it.corica.servus.ADD_WORD";

    static String take(Context c) {
        android.content.SharedPreferences p = c.getSharedPreferences("servus_inbox", 0);
        String s = p.getString("q", "[]");
        p.edit().putString("q", "[]").apply();
        return s;
    }

    @Override
    public void onReceive(Context c, Intent in) {
        if (in == null || !ACT.equals(in.getAction())) return;
        String de = in.getStringExtra("de");
        if (de == null || de.trim().isEmpty() || de.length() > 120) return;
        try {
            android.content.SharedPreferences p = c.getSharedPreferences("servus_inbox", 0);
            JSONArray q = new JSONArray(p.getString("q", "[]"));
            if (q.length() >= 500) return;
            JSONObject o = new JSONObject();
            o.put("de", de.trim());
            o.put("it", trim(in.getStringExtra("it"), 200));
            o.put("ex", trim(in.getStringExtra("ex"), 400));
            q.put(o);
            p.edit().putString("q", q.toString()).apply();
            Toast.makeText(c, "«" + de.trim() + "» salvata in Servus Deutsch", Toast.LENGTH_SHORT).show();
        } catch (Exception ignored) { }
    }

    private static String trim(String s, int max) { if (s == null) return ""; s = s.trim(); return s.length() > max ? s.substring(0, max) : s; }
}
