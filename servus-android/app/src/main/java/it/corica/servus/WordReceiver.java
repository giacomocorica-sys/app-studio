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

    /** Mette una parola in coda per il ripasso (la pagina la prende con inboxTake). */
    static boolean store(Context c, String de, String it, String ex) {
        if (de == null || de.trim().isEmpty() || de.length() > 120) return false;
        try {
            android.content.SharedPreferences p = c.getSharedPreferences("servus_inbox", 0);
            JSONArray q = new JSONArray(p.getString("q", "[]"));
            if (q.length() >= 500) return false;
            JSONObject o = new JSONObject();
            o.put("de", de.trim());
            o.put("it", trim(it, 200));
            o.put("ex", trim(ex, 400));
            q.put(o);
            // commit (non apply): la parola è salvata prima di rispondere a Folio
            return p.edit().putString("q", q.toString()).commit();
        } catch (Exception e) {
            return false;
        }
    }

    /** Parole arrivate aprendo l'app (quando il messaggio in sottofondo non era passato). */
    static int storeList(Context c, String json) {
        int n = 0;
        try {
            JSONArray a = new JSONArray(json);
            for (int i = 0; i < a.length(); i++) {
                JSONObject o = a.getJSONObject(i);
                if (store(c, o.optString("de"), o.optString("it"), o.optString("ex"))) n++;
            }
        } catch (Exception ignored) { }
        return n;
    }

    @Override
    public void onReceive(Context c, Intent in) {
        if (in == null || !ACT.equals(in.getAction())) return;
        String de = in.getStringExtra("de");
        boolean ok = store(c, de, in.getStringExtra("it"), in.getStringExtra("ex"));
        if (ok) {
            if (isOrderedBroadcast()) setResultData("ok"); // ricevuta per Folio
            Toast.makeText(c, "«" + de.trim() + "» salvata in Servus Deutsch", Toast.LENGTH_SHORT).show();
        }
    }

    private static String trim(String s, int max) { if (s == null) return ""; s = s.trim(); return s.length() > max ? s.substring(0, max) : s; }
}
