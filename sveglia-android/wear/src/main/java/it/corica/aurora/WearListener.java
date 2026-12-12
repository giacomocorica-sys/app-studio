package it.corica.aurora;

import com.google.android.gms.wearable.DataEvent;
import com.google.android.gms.wearable.DataEventBuffer;
import com.google.android.gms.wearable.DataMapItem;
import com.google.android.gms.wearable.WearableListenerService;

/** Riceve le impostazioni dal telefono. */
public final class WearListener extends WearableListenerService {
    @Override public void onDataChanged(DataEventBuffer events) {
        for (DataEvent e : events) {
            if (e.getType() != DataEvent.TYPE_CHANGED) continue;
            if (Cfg.PATH.equals(e.getDataItem().getUri().getPath())) {
                String json = DataMapItem.fromDataItem(e.getDataItem()).getDataMap().getString("json");
                Cfg c = Cfg.fromJson(json);
                if (c.stamp >= Cfg.load(this).stamp) c.save(this);
            }
        }
    }
}
