package it.corica.servus;

import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProvider;
import android.content.Context;
import android.content.Intent;
import android.os.Bundle;

public class WidgetWord extends AppWidgetProvider {
    @Override public void onUpdate(Context c, AppWidgetManager m, int[] ids) { Widgets.update(c, m, WidgetWord.class, ids); }
    @Override public void onAppWidgetOptionsChanged(Context c, AppWidgetManager m, int id, Bundle o) { Widgets.update(c, m, WidgetWord.class, new int[]{id}); }
    @Override public void onReceive(Context c, Intent i) { if (!Widgets.handle(this, c, i)) super.onReceive(c, i); }
}
