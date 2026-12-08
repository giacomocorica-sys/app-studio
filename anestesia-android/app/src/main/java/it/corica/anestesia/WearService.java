package it.corica.anestesia;

import com.google.android.gms.wearable.DataEvent;
import com.google.android.gms.wearable.DataEventBuffer;
import com.google.android.gms.wearable.DataItem;
import com.google.android.gms.wearable.DataMapItem;
import com.google.android.gms.wearable.Wearable;
import com.google.android.gms.wearable.WearableListenerService;

import org.json.JSONObject;

import java.nio.charset.StandardCharsets;

/** Riceve i registri dell'arresto e le spunte delle checklist dall'orologio anche ad app chiusa. */
public class WearService extends WearableListenerService {
    @Override
    public void onMessageReceived(com.google.android.gms.wearable.MessageEvent m) {
        if ("/check".equals(m.getPath())) WearPhone.onCheck(this, new String(m.getData(), StandardCharsets.UTF_8));
    }

    @Override
    public void onDataChanged(DataEventBuffer events) {
        for (DataEvent e : events) {
            if (e.getType() != DataEvent.TYPE_CHANGED) continue;
            DataItem it = e.getDataItem();
            String path = it.getUri().getPath();
            if (path == null || !path.startsWith("/registro/")) continue;
            String json = DataMapItem.fromDataItem(it).getDataMap().getString("json");
            if (json == null) continue;
            try {
                JSONObject j = new JSONObject(json);
                if (WearPhone.storeLog(this, json)) WearPhone.notifyLog(this, j);
                // Conferma all'orologio che il registro è arrivato.
                String node = it.getUri().getHost();
                if (node != null)
                    Wearable.getMessageClient(this).sendMessage(node, "/ricevuto",
                            String.valueOf(j.optLong("t0")).getBytes(StandardCharsets.UTF_8));
            } catch (Exception ignored) { }
        }
    }
}
