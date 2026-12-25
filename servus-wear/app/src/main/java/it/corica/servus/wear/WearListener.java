package it.corica.servus.wear;

import com.google.android.gms.wearable.DataEvent;
import com.google.android.gms.wearable.DataEventBuffer;
import com.google.android.gms.wearable.DataMapItem;
import com.google.android.gms.wearable.WearableListenerService;

/** Riceve dal telefono le carte da ripassare. */
public class WearListener extends WearableListenerService {
    @Override
    public void onDataChanged(DataEventBuffer events) {
        for (DataEvent e : events) {
            if (e.getType() != DataEvent.TYPE_CHANGED) continue;
            if ("/deck".equals(e.getDataItem().getUri().getPath())) {
                String j = DataMapItem.fromDataItem(e.getDataItem()).getDataMap().getString("json", "[]");
                Store.setDeck(this, j);
                MainActivity a = MainActivity.live;
                if (a != null) a.runOnUiThread(a::deckChanged);
            }
        }
    }
}
