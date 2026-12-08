package it.corica.anestesia;

import android.app.AlarmManager;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.os.Build;

import org.json.JSONArray;
import org.json.JSONObject;

/** Promemoria locali: salvati, programmati con AlarmManager e ripristinati dopo il riavvio. */
public class Reminders extends BroadcastReceiver {
    static final String CH = "promemoria";

    private static SharedPreferences prefs(Context c) { return c.getSharedPreferences("anest_rem", Context.MODE_PRIVATE); }

    private static JSONArray load(Context c) {
        try { return new JSONArray(prefs(c).getString("list", "[]")); } catch (Exception e) { return new JSONArray(); }
    }

    private static void store(Context c, JSONArray a) { prefs(c).edit().putString("list", a.toString()).apply(); }

    private static PendingIntent pi(Context c, int id, String title, String text) {
        Intent i = new Intent(c, Reminders.class).setAction("it.corica.anestesia.REMIND")
                .putExtra("id", id).putExtra("title", title).putExtra("text", text);
        return PendingIntent.getBroadcast(c, id, i, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }

    private static void arm(Context c, int id, long at, String title, String text) {
        AlarmManager am = (AlarmManager) c.getSystemService(Context.ALARM_SERVICE);
        if (am == null) return;
        PendingIntent p = pi(c, id, title, text);
        if (Build.VERSION.SDK_INT >= 23) am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, p);
        else am.setExact(AlarmManager.RTC_WAKEUP, at, p);
    }

    static void add(Context c, int id, long at, String title, String text) {
        JSONArray a = load(c), out = new JSONArray();
        try {
            for (int k = 0; k < a.length(); k++) if (a.getJSONObject(k).getInt("id") != id) out.put(a.getJSONObject(k));
            out.put(new JSONObject().put("id", id).put("at", at).put("title", title).put("text", text));
        } catch (Exception ignored) { }
        store(c, out);
        arm(c, id, at, title, text);
    }

    static void cancel(Context c, int id) {
        JSONArray a = load(c), out = new JSONArray();
        try { for (int k = 0; k < a.length(); k++) if (a.getJSONObject(k).getInt("id") != id) out.put(a.getJSONObject(k)); } catch (Exception ignored) { }
        store(c, out);
        AlarmManager am = (AlarmManager) c.getSystemService(Context.ALARM_SERVICE);
        if (am != null) am.cancel(pi(c, id, "", ""));
    }

    static void channel(Context c) {
        if (Build.VERSION.SDK_INT >= 26) {
            NotificationManager nm = c.getSystemService(NotificationManager.class);
            if (nm != null && nm.getNotificationChannel(CH) == null)
                nm.createNotificationChannel(new NotificationChannel(CH, "Promemoria", NotificationManager.IMPORTANCE_HIGH));
        }
    }

    @Override
    public void onReceive(Context c, Intent in) {
        String act = in.getAction();
        if (Intent.ACTION_BOOT_COMPLETED.equals(act) || "android.intent.action.MY_PACKAGE_REPLACED".equals(act)) {
            JSONArray a = load(c), out = new JSONArray();
            long now = System.currentTimeMillis();
            try {
                for (int k = 0; k < a.length(); k++) {
                    JSONObject o = a.getJSONObject(k);
                    if (o.getLong("at") > now) { out.put(o); arm(c, o.getInt("id"), o.getLong("at"), o.optString("title"), o.optString("text")); }
                }
            } catch (Exception ignored) { }
            store(c, out);
            return;
        }
        int id = in.getIntExtra("id", 0);
        channel(c);
        Intent open = new Intent(Intent.ACTION_VIEW, Uri.parse("anestesia://tab/ut"), c, MainActivity.class);
        PendingIntent po = PendingIntent.getActivity(c, id, open, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
        android.app.Notification.Builder b = Build.VERSION.SDK_INT >= 26 ? new android.app.Notification.Builder(c, CH) : new android.app.Notification.Builder(c);
        b.setSmallIcon(R.drawable.ic_stat).setContentTitle(in.getStringExtra("title")).setContentText(in.getStringExtra("text"))
                .setStyle(new android.app.Notification.BigTextStyle().bigText(in.getStringExtra("text")))
                .setAutoCancel(true).setContentIntent(po);
        if (Build.VERSION.SDK_INT < 26) b.setPriority(android.app.Notification.PRIORITY_HIGH).setDefaults(android.app.Notification.DEFAULT_ALL);
        NotificationManager nm = (NotificationManager) c.getSystemService(Context.NOTIFICATION_SERVICE);
        if (nm != null) nm.notify(id, b.build());
        cancel(c, id);
    }
}
