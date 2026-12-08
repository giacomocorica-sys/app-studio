package it.corica.anestesia;

import android.app.PendingIntent;
import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProvider;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.widget.RemoteViews;

/** Widget della schermata Home: quattro pulsanti verso le sezioni principali. */
public class AnestWidget extends AppWidgetProvider {
    private static PendingIntent go(Context c, String tab, int rq) {
        Intent i = new Intent(Intent.ACTION_VIEW, Uri.parse("anestesia://tab/" + tab), c, MainActivity.class);
        return PendingIntent.getActivity(c, rq, i, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }

    @Override
    public void onUpdate(Context c, AppWidgetManager m, int[] ids) {
        for (int id : ids) {
            RemoteViews v = new RemoteViews(c.getPackageName(), R.layout.widget);
            v.setOnClickPendingIntent(R.id.w_em, go(c, "em", 101));
            v.setOnClickPendingIntent(R.id.w_fa, go(c, "fa", 102));
            v.setOnClickPendingIntent(R.id.w_ce, go(c, "ce", 103));
            v.setOnClickPendingIntent(R.id.w_ai, go(c, "ai", 104));
            m.updateAppWidget(id, v);
        }
    }
}
