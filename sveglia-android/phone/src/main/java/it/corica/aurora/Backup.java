package it.corica.aurora;

import android.app.AlarmManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;

/** Sveglia di riserva sul telefono: suona solo se quella dell'orologio non viene spenta. */
public final class Backup {
    private Backup() { }

    private static PendingIntent pi(Context c) {
        Intent i = new Intent(c, BackupActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        return PendingIntent.getActivity(c, 43, i, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }

    public static void schedule(Context c, long at) {
        AlarmManager am = c.getSystemService(AlarmManager.class);
        PendingIntent show = PendingIntent.getActivity(c, 0, new Intent(c, MainActivity.class), PendingIntent.FLAG_IMMUTABLE);
        try { am.setAlarmClock(new AlarmManager.AlarmClockInfo(at, show), pi(c)); }
        catch (SecurityException e) { am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi(c)); }
        c.getSharedPreferences("aurora", 0).edit().putLong("backupAt", at).apply();
    }

    public static void cancel(Context c) {
        c.getSystemService(AlarmManager.class).cancel(pi(c));
        c.getSharedPreferences("aurora", 0).edit().putLong("backupAt", 0).apply();
    }

    public static long next(Context c) {
        long at = c.getSharedPreferences("aurora", 0).getLong("backupAt", 0);
        return at > System.currentTimeMillis() ? at : 0;
    }
}
