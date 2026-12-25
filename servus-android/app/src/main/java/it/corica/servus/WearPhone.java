package it.corica.servus;

import android.content.Context;

import com.google.android.gms.wearable.PutDataMapRequest;
import com.google.android.gms.wearable.Wearable;

/**
 * Collegamento con l'app di ServusDeutsch sul Galaxy Watch.
 * Telefono → orologio: /deck (le carte da ripassare).
 * Orologio → telefono: messaggio /risultati (ricevuto da WearService).
 */
final class WearPhone {
    private WearPhone() { }

    static void sendDeck(Context c, String json) {
        try {
            PutDataMapRequest r = PutDataMapRequest.create("/deck");
            r.getDataMap().putString("json", json);
            r.getDataMap().putLong("ts", System.currentTimeMillis());
            Wearable.getDataClient(c.getApplicationContext()).putDataItem(r.asPutDataRequest().setUrgent());
        } catch (Throwable ignored) { } // senza Google Play services l'app funziona lo stesso
    }
}
