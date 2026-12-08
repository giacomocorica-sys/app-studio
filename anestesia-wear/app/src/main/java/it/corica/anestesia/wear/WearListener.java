package it.corica.anestesia.wear;

import com.google.android.gms.wearable.DataEvent;
import com.google.android.gms.wearable.DataEventBuffer;
import com.google.android.gms.wearable.MessageEvent;
import com.google.android.gms.wearable.WearableListenerService;

import java.nio.charset.StandardCharsets;

/** Riceve il paziente dal telefono e la conferma che il registro è arrivato. */
public class WearListener extends WearableListenerService {
    @Override
    public void onDataChanged(DataEventBuffer events) {
        for (DataEvent e : events) {
            if (e.getType() != DataEvent.TYPE_CHANGED) continue;
            String p = e.getDataItem().getUri().getPath();
            if ("/paziente".equals(p)) Sync.savePaziente(this, e.getDataItem());
            else if ("/checklist".equals(p)) Sync.saveChecklist(this, e.getDataItem());
            else if ("/dist".equals(p)) Rcp.prefs(this).edit().putString("dist", com.google.android.gms.wearable.DataMapItem.fromDataItem(e.getDataItem()).getDataMap().getString("t", "")).apply();
        }
    }

    @Override
    public void onMessageReceived(MessageEvent m) {
        if ("/ricevuto".equals(m.getPath())) {
            try {
                long t0 = Long.parseLong(new String(m.getData(), StandardCharsets.UTF_8).trim());
                Rcp.setStato(this, t0, "ricevuto");
            } catch (Exception ignored) { }
        }
    }
}
