package it.corica.servus;

import android.app.AlarmManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.Build;

import java.util.Calendar;

/** Promemoria del mattino e della sera (dalla scheda Oggi). */
public class Notif extends BroadcastReceiver {
    static final String ACT = "it.corica.servus.NOTIF";
    static final String CH = "oggi";
    static final int IMM = Build.VERSION.SDK_INT >= 23 ? PendingIntent.FLAG_IMMUTABLE : 0;

    static SharedPreferences prefs(Context c) { return c.getSharedPreferences("servus_notif", 0); }

    static String key(Calendar c) {
        int y = c.get(Calendar.YEAR), m = c.get(Calendar.MONTH) + 1, d = c.get(Calendar.DAY_OF_MONTH);
        return y + "-" + (m < 10 ? "0" : "") + m + "-" + (d < 10 ? "0" : "") + d;
    }

    static void channel(Context c) {
        if (Build.VERSION.SDK_INT < 26) return;
        try {
            NotificationChannel ch = new NotificationChannel(CH, "Attività di oggi", NotificationManager.IMPORTANCE_DEFAULT);
            ch.setDescription("Promemoria del mattino e della sera dalla scheda Oggi");
            ((NotificationManager) c.getSystemService(Context.NOTIFICATION_SERVICE)).createNotificationChannel(ch);
        } catch (Exception ignored) { }
    }

    static boolean enabled(Context c) {
        try {
            if (Build.VERSION.SDK_INT < 24) return true;
            return ((NotificationManager) c.getSystemService(Context.NOTIFICATION_SERVICE)).areNotificationsEnabled();
        } catch (Exception e) { return true; }
    }

    /** [mattinaOn, ora, min, seraOn, ora, min] */
    static int[] config(Context c) {
        int[] def = {0, 6, 45, 0, 20, 30};
        try {
            String s = prefs(c).getString("cfg", null);
            if (s == null) return def;
            String[] p = s.split(",");
            if (p.length != 6) return def;
            int[] r = new int[6];
            for (int i = 0; i < 6; i++) r[i] = Integer.parseInt(p[i].trim());
            return r;
        } catch (Exception e) { return def; }
    }

    static PendingIntent alarmIntent(Context c, String k) {
        Intent i = new Intent(c, Notif.class);
        i.setAction(ACT);
        i.putExtra("k", k);
        return PendingIntent.getBroadcast(c, "m".equals(k) ? 101 : 102, i, IMM | PendingIntent.FLAG_UPDATE_CURRENT);
    }

    static void one(Context c, AlarmManager am, String k, boolean on, int h, int m) {
        PendingIntent pi = alarmIntent(c, k);
        am.cancel(pi);
        if (!on) return;
        Calendar t = Calendar.getInstance();
        t.set(Calendar.HOUR_OF_DAY, h);
        t.set(Calendar.MINUTE, m);
        t.set(Calendar.SECOND, 0);
        t.set(Calendar.MILLISECOND, 0);
        if (t.getTimeInMillis() <= System.currentTimeMillis() + 1000) t.add(Calendar.DAY_OF_MONTH, 1);
        if (Build.VERSION.SDK_INT >= 23) am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, t.getTimeInMillis(), pi);
        else am.setExact(AlarmManager.RTC_WAKEUP, t.getTimeInMillis(), pi);
    }

    static void schedule(Context c) {
        try {
            int[] cf = config(c);
            AlarmManager am = (AlarmManager) c.getSystemService(Context.ALARM_SERVICE);
            one(c, am, "m", cf[0] == 1, cf[1], cf[2]);
            one(c, am, "e", cf[3] == 1, cf[4], cf[5]);
        } catch (Exception ignored) { }
    }

    /** Riga del piano per il giorno: chiave \t titolo \t mattino \t sera \t fatto */
    static String[] planFor(Context c, String day) {
        try {
            for (String line : prefs(c).getString("plan", "").split("\n")) {
                if (line.startsWith(day + "\t")) {
                    String[] p = line.split("\t", -1);
                    if (p.length >= 5) return p;
                }
            }
        } catch (Exception ignored) { }
        return null;
    }

    static void fire(Context c, String k) {
        String[] p = planFor(c, key(Calendar.getInstance()));
        if ("e".equals(k)) {
            if (p != null && "1".equals(p[4])) return; // attività della sera già fatta
            String body = p != null && p[3].length() > 0 ? p[3].replace("\\n", "\n")
                    : "Non hai ancora spuntato l'attività della sera: apri la scheda Oggi.";
            show(c, 2, "Servus Deutsch · stasera", body);
        } else {
            String title = p != null && p[1].length() > 0 ? p[1] : "Servus Deutsch · oggi";
            String body = p != null && p[2].length() > 0 ? p[2].replace("\\n", "\n") : "Apri la scheda Oggi per vedere cosa fare.";
            show(c, 1, title, body);
        }
    }

    @SuppressWarnings("deprecation")
    static void show(Context c, int id, String title, String body) {
        try {
            channel(c);
            NotificationManager nm = (NotificationManager) c.getSystemService(Context.NOTIFICATION_SERVICE);
            Intent i = new Intent(c, MainActivity.class);
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
            PendingIntent pi = PendingIntent.getActivity(c, id + 10, i, PendingIntent.FLAG_UPDATE_CURRENT | IMM);
            Notification.Builder b = Build.VERSION.SDK_INT >= 26 ? new Notification.Builder(c, CH) : new Notification.Builder(c);
            String first = body.indexOf('\n') >= 0 ? body.substring(0, body.indexOf('\n')) : body;
            b.setSmallIcon(R.drawable.ic_notif).setContentTitle(title).setContentText(first)
                    .setStyle(new Notification.BigTextStyle().bigText(body)).setAutoCancel(true)
                    .setContentIntent(pi).setColor(0xFFC8102E);
            nm.notify(id, b.build());
        } catch (Exception ignored) { }
    }

    @Override
    public void onReceive(Context c, Intent in) {
        try {
            if (in != null && ACT.equals(in.getAction())) {
                String k = in.getStringExtra("k");
                if ("m".equals(k) || "e".equals(k)) fire(c, k);
            }
            schedule(c); // ripianifica il giorno dopo (e dopo riavvio/aggiornamento)
            NkWatch.schedule(c);
            Quiz.schedule(c);
        } catch (Exception ignored) { }
        try { Widgets.refreshAll(c); } catch (Exception ignored) { }
    }
}
