package it.corica.aurora;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

/** Dopo un riavvio dell'orologio ripristina almeno la sveglia all'orario massimo. */
public final class BootReceiver extends BroadcastReceiver {
    @Override public void onReceive(Context c, Intent i) {
        long max = Night.maxAt(c);
        if (Night.active(c) && max > System.currentTimeMillis()) Alarms.schedule(c, max);
    }
}
