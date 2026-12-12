package it.corica.aurora;

import android.content.Context;
import android.content.SharedPreferences;

import org.json.JSONArray;
import org.json.JSONObject;

/** Salvataggio della notte in corso e dello storico (ultime 30 notti). */
public final class Night {
    private Night() { }

    private static SharedPreferences sp(Context c) { return c.getSharedPreferences("aurora_night", 0); }

    static void markStarted(Context c, long bed, long maxAt) {
        sp(c).edit().putLong("bed", bed).putLong("maxAt", maxAt).putBoolean("active", true)
                .putLong("fired", 0).putString("progress", "").apply();
    }

    static boolean active(Context c) { return sp(c).getBoolean("active", false); }

    static long maxAt(Context c) { return sp(c).getLong("maxAt", 0); }

    static void saveProgress(Context c, SleepEngine e) {
        // ogni 10 minuti basta, per non consumare memoria flash
        if (e.epochCount() % 10 != 0) return;
        sp(c).edit().putString("progress", toJson(e).toString()).apply();
    }

    static void markFired(Context c, SleepEngine e) {
        sp(c).edit().putLong("fired", e.firedAt).putString("progress", toJson(e).toString()).apply();
    }

    static JSONObject toJson(SleepEngine e) {
        JSONObject j = new JSONObject();
        try {
            j.put("bed", e.bedTime).put("onset", e.onset).put("fallback", e.onsetFallback)
                    .put("target", e.target()).put("winStart", e.winStart()).put("winEnd", e.winEnd())
                    .put("maxAt", e.maxAt).put("fired", e.firedAt).put("reason", e.reason == null ? "" : e.reason)
                    .put("longWakes", e.longWakes).put("awakeMin", e.awakeTotal)
                    .put("hr", Math.round(e.avgSleepHr())).put("stages", e.stages());
        } catch (Exception ignored) { }
        return j;
    }

    /** Chiude la notte: salva nello storico e la invia al telefono. */
    static void finish(Context c, SleepEngine e, boolean woke) {
        JSONObject j = toJson(e);
        try {
            j.put("woke", System.currentTimeMillis());
            if (!woke && e.firedAt == 0) j.put("reason", "notte annullata");
        } catch (Exception ignored) { }
        sp(c).edit().putBoolean("active", false).putString("progress", "").apply();
        if (e.epochCount() < 5) return; // annullata subito: non la registro
        addHistory(c, j);
        Link.put(c, Cfg.NIGHT_PREFIX + e.bedTime, j.toString());
    }

    /** Se il servizio è stato chiuso dal sistema, salvo quello che c'era. */
    static void finishOrphan(Context c) {
        SharedPreferences s = sp(c);
        if (!s.getBoolean("active", false)) return;
        String p = s.getString("progress", "");
        s.edit().putBoolean("active", false).putString("progress", "").apply();
        if (p.isEmpty()) return;
        try {
            JSONObject j = new JSONObject(p);
            j.put("woke", System.currentTimeMillis());
            if (j.optString("reason").isEmpty()) j.put("reason", "orario massimo (servizio interrotto)");
            addHistory(c, j);
            Link.put(c, Cfg.NIGHT_PREFIX + j.optLong("bed"), j.toString());
        } catch (Exception ignored) { }
    }

    static void addHistory(Context c, JSONObject j) {
        try {
            JSONArray a = history(c);
            JSONArray out = new JSONArray();
            out.put(j);
            for (int i = 0; i < a.length() && i < 29; i++) out.put(a.get(i));
            sp(c).edit().putString("history", out.toString()).apply();
        } catch (Exception ignored) { }
    }

    static JSONArray history(Context c) {
        try { return new JSONArray(sp(c).getString("history", "[]")); } catch (Exception e) { return new JSONArray(); }
    }
}
