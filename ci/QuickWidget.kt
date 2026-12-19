package it.corica.app_studio

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews

/// Widget nella schermata Home: nota rapida, ultimo quaderno, libreria.
class QuickWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        for (id in ids) {
            val v = RemoteViews(context.packageName, R.layout.widget_quick)
            val note = Intent(context, QuickNoteActivity::class.java).apply {
                action = "android.intent.action.CREATE_NOTE"
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            v.setOnClickPendingIntent(R.id.w_note, PendingIntent.getActivity(context, 1, note, flags))
            val last = Intent(context, MainActivity::class.java).apply {
                putExtra("app_studio_action", "open_last")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            v.setOnClickPendingIntent(R.id.w_last, PendingIntent.getActivity(context, 2, last, flags))
            val rec = Intent(context, MainActivity::class.java).apply {
                putExtra("app_studio_action", "record_last")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            v.setOnClickPendingIntent(R.id.w_rec, PendingIntent.getActivity(context, 4, rec, flags))
            val lib = Intent(context, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            v.setOnClickPendingIntent(R.id.w_lib, PendingIntent.getActivity(context, 3, lib, flags))
            val info = context.getSharedPreferences("folio_widget", Context.MODE_PRIVATE).getString("info", "") ?: ""
            if (info.isNotEmpty()) v.setTextViewText(R.id.w_lib, info)
            manager.updateAppWidget(id, v)
        }
    }
}
