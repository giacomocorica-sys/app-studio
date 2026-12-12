package it.corica.aurora;

import android.content.Context;

import com.google.android.gms.wearable.DataEvent;
import com.google.android.gms.wearable.DataEventBuffer;
import com.google.android.gms.wearable.DataMapItem;
import com.google.android.gms.wearable.MessageEvent;
import com.google.android.gms.wearable.WearableListenerService;

import org.json.JSONArray;
import org.json.JSONObject;

/** Riceve dall'orologio: inizio notte, sveglia partita/spenta, statistiche. */
public final class PhoneListener extends WearableListenerService {

    @Override public void onMessageReceived(MessageEvent m) {
        String p = m.getPath();
        Cfg c = Cfg.load(this);
        long at = 0;
        try { at = Long.parseLong(Link.text(m.getData())); } catch (Exception ignored) { }
        if (Cfg.MSG_NIGHT_START.equals(p) || Cfg.MSG_FIRED.equals(p)) {
            if (c.phoneBackup && at > System.currentTimeMillis()) Backup.schedule(this, at);
        } else if (Cfg.MSG_STOPPED.equals(p) || Cfg.MSG_NIGHT_CANCEL.equals(p)) {
            Backup.cancel(this);
        }
    }

    @Override public void onDataChanged(DataEventBuffer events) {
        for (DataEvent e : events) {
            if (e.getType() != DataEvent.TYPE_CHANGED) continue;
            String path = e.getDataItem().getUri().getPath();
            if (path != null && path.startsWith(Cfg.NIGHT_PREFIX)) {
                store(this, DataMapItem.fromDataItem(e.getDataItem()).getDataMap().getString("json"));
            }
        }
    }

    /** Aggiunge (o sostituisce) una notte nello storico del telefono, ordinato dalla più recente. */
    static synchronized void store(Context c, String json) {
        try {
            JSONObject n = new JSONObject(json);
            long bed = n.optLong("bed");
            JSONArray old = nights(c);
            JSONArray out = new JSONArray();
            boolean added = false;
            for (int i = 0; i < old.length(); i++) {
                JSONObject o = old.getJSONObject(i);
                if (o.optLong("bed") == bed) continue;
                if (!added && o.optLong("bed") < bed) { out.put(n); added = true; }
                if (out.length() < 90) out.put(o);
            }
            if (!added && out.length() < 90) out.put(n);
            c.getSharedPreferences("aurora", 0).edit().putString("nights", out.toString()).apply();
        } catch (Exception ignored) { }
    }

    static JSONArray nights(Context c) {
        try { return new JSONArray(c.getSharedPreferences("aurora", 0).getString("nights", "[]")); }
        catch (Exception e) { return new JSONArray(); }
    }
}
