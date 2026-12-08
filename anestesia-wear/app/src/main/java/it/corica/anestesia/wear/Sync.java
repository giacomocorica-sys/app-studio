package it.corica.anestesia.wear;

import android.content.Context;

import com.google.android.gms.wearable.DataItem;
import com.google.android.gms.wearable.DataMapItem;
import com.google.android.gms.wearable.PutDataMapRequest;
import com.google.android.gms.wearable.PutDataRequest;
import com.google.android.gms.wearable.Wearable;

import org.json.JSONArray;
import org.json.JSONObject;

/**
 * Collegamento con l'app Anestesia del telefono (Wearable Data Layer).
 * /paziente   telefono → orologio: paziente, pesi e dosi d'emergenza già calcolate dal telefono
 * /registro/… orologio → telefono: registro dell'arresto (resta in coda finché il telefono non è raggiungibile)
 * /ricevuto   telefono → orologio: conferma di ricezione del registro
 * /checklist  telefono → orologio: checklist delle emergenze con le spunte
 * /check      orologio → telefono: una spunta fatta sull'orologio
 */
final class Sync {
    static void sendLog(Context c, JSONObject j) {
        long t0 = j.optLong("t0");
        try {
            PutDataMapRequest r = PutDataMapRequest.create("/registro/" + t0);
            r.getDataMap().putString("json", j.toString());
            r.getDataMap().putLong("ts", System.currentTimeMillis());
            PutDataRequest p = r.asPutDataRequest().setUrgent();
            Context app = c.getApplicationContext();
            Wearable.getDataClient(app).putDataItem(p)
                    .addOnSuccessListener(x -> Rcp.setStato(app, t0, "inviato"));
        } catch (Exception ignored) { }
    }

    /** Legge l'ultimo paziente arrivato dal telefono (i dati restano anche senza connessione). */
    static void refreshPaziente(Context c, Runnable done) {
        Context app = c.getApplicationContext();
        try {
            Wearable.getDataClient(app).getDataItems().addOnCompleteListener(t -> {
                try {
                    if (t.isSuccessful() && t.getResult() != null) {
                        for (DataItem it : t.getResult()) {
                            if ("/paziente".equals(it.getUri().getPath())) savePaziente(app, it);
                            else if ("/checklist".equals(it.getUri().getPath())) saveChecklist(app, it);
                        }
                        t.getResult().release();
                    }
                } catch (Exception ignored) { }
                if (done != null) done.run();
            });
        } catch (Exception e) { if (done != null) done.run(); }
    }

    static void savePaziente(Context c, DataItem it) {
        String json = DataMapItem.fromDataItem(it).getDataMap().getString("json");
        if (json != null) Rcp.prefs(c).edit().putString("paziente", json).apply();
    }

    static void saveChecklist(Context c, DataItem it) {
        String json = DataMapItem.fromDataItem(it).getDataMap().getString("json");
        if (json != null) Rcp.prefs(c).edit().putString("checklist", json).apply();
    }

    static JSONObject checklist(Context c) {
        try { return new JSONObject(Rcp.prefs(c).getString("checklist", "")); } catch (Exception e) { return null; }
    }

    /** Spunta fatta sull'orologio → telefono (/check). */
    static void sendCheck(Context c, String k, int i, boolean v) {
        Context app = c.getApplicationContext();
        try {
            byte[] b = new JSONObject().put("k", k).put("i", i).put("v", v).toString().getBytes(java.nio.charset.StandardCharsets.UTF_8);
            Wearable.getNodeClient(app).getConnectedNodes().addOnSuccessListener(ns -> {
                for (com.google.android.gms.wearable.Node n : ns) Wearable.getMessageClient(app).sendMessage(n.getId(), "/check", b);
            });
        } catch (Exception ignored) { }
    }

    static JSONObject paziente(Context c) {
        try { return new JSONObject(Rcp.prefs(c).getString("paziente", "")); } catch (Exception e) { return null; }
    }

    static String sesso(String s) { return "f".equals(s) ? "Donna" : "Uomo"; }

    static String pazienteBreve(Context c) {
        JSONObject p = paziente(c);
        if (p == null) return "Paziente: aprilo nell'app del telefono";
        JSONObject pt = p.optJSONObject("pt");
        if (pt == null) return "";
        return "Paziente: " + sesso(pt.optString("s")) + " · " + pt.optString("h") + " cm · " + pt.optString("w") + " kg";
    }

    static void phoneConnected(Context c, java.util.function.Consumer<Boolean> cb) {
        try {
            Wearable.getNodeClient(c.getApplicationContext()).getConnectedNodes()
                    .addOnCompleteListener(t -> cb.accept(t.isSuccessful() && t.getResult() != null && !t.getResult().isEmpty()));
        } catch (Exception e) { cb.accept(false); }
    }

    static JSONArray arr(JSONObject o, String k) {
        JSONArray a = o == null ? null : o.optJSONArray(k);
        return a == null ? new JSONArray() : a;
    }
}
