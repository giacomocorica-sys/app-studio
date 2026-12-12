package it.corica.aurora;

import android.app.AlarmManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;

/** Programmazione della sveglia vera e propria (AlarmManager, come un'app Sveglia). */
public final class Alarms {
    private Alarms() { }

    private static PendingIntent pi(Context c) {
        Intent i = new Intent(c, AlarmActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        return PendingIntent.getActivity(c, 42, i, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }

    public static void schedule(Context c, long at) {
        AlarmManager am = c.getSystemService(AlarmManager.class);
        PendingIntent show = PendingIntent.getActivity(c, 0, new Intent(c, MainActivity.class), PendingIntent.FLAG_IMMUTABLE);
        try {
            am.setAlarmClock(new AlarmManager.AlarmClockInfo(at, show), pi(c));
        } catch (SecurityException e) {
            am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi(c));
        }
    }

    /** Suona adesso. */
    public static void ring(Context c) { schedule(c, System.currentTimeMillis() + 300); }

    public static void cancel(Context c) {
        c.getSystemService(AlarmManager.class).cancel(pi(c));
    }
}
