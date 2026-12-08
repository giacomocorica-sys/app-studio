package it.corica.anestesia.wear;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.media.AudioAttributes;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.PowerManager;
import android.os.SystemClock;
import android.os.VibrationAttributes;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.os.VibratorManager;

import androidx.core.app.NotificationCompat;
import androidx.wear.ongoing.OngoingActivity;
import androidx.wear.ongoing.Status;

/**
 * Servizio in primo piano che tiene vivo il cronometro anche a schermo spento:
 * vibra ogni 2 minuti per il controllo del ritmo e a 3 minuti dall'ultima adrenalina.
 */
public class RcpService extends Service {
    private static final int ID = 7;
    private static final String CH = "rcp";

    /** Vibrazioni: ritmo = 3 lunghe, adrenalina = 4 brevi, tocco = breve. */
    static final long[] VIB_RITMO = {0, 650, 250, 650, 250, 650};
    static final long[] VIB_ADR = {0, 160, 120, 160, 120, 160, 120, 160};
    static final long[] VIB_TOCCO = {0, 45};

    /** Ultimo avviso mostrato a schermo (letto dall'attività). */
    static volatile String alert = null;
    static volatile long alertAt = 0;

    private static RcpService self;
    private final Handler h = new Handler(Looper.getMainLooper());
    private PowerManager.WakeLock wl;
    private String firedCycle = "";
    private long firedAdr = -1;
    private boolean lastRosc = false;

    private final Runnable tick = new Runnable() {
        @Override public void run() {
            check();
            h.postDelayed(this, 500);
        }
    };

    static void refresh(Context c) {
        RcpService s = self;
        if (s != null) s.h.post(s::onChange);
        Rcp.updateTile(c);
    }

    @Override
    public void onCreate() {
        super.onCreate();
        self = this;
        Rcp r = Rcp.get(this);
        // Riavvio del servizio dopo che il sistema l'ha chiuso: non ripetere gli avvisi già passati.
        long now = System.currentTimeMillis();
        long cs = r.cycleStart();
        firedCycle = cs + ":" + ((now - cs) / Rcp.CICLO);
        Rcp.Ev ad = r.lastAdr();
        if (ad != null && now - ad.t >= Rcp.ADR) firedAdr = ad.t;
        lastRosc = r.inRosc();
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        Rcp r = Rcp.get(this);
        if (!r.on) { stopSelf(); return START_NOT_STICKY; }
        foreground();
        if (wl == null) {
            PowerManager pm = (PowerManager) getSystemService(POWER_SERVICE);
            wl = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "anestesia:rcp");
            wl.setReferenceCounted(false);
        }
        wl.acquire(4 * 3600_000L);
        h.removeCallbacks(tick);
        h.post(tick);
        return START_STICKY;
    }

    private void onChange() {
        Rcp r = Rcp.get(this);
        if (!r.on) return;
        boolean rosc = r.inRosc();
        if (rosc != lastRosc) { lastRosc = rosc; foreground(); }
        // Un nuovo controllo del ritmo o uno shock fa ripartire il ciclo: nessun avviso arretrato.
        long now = System.currentTimeMillis(), cs = r.cycleStart();
        String key = cs + ":" + ((now - cs) / Rcp.CICLO);
        if (!firedCycle.startsWith(cs + ":")) firedCycle = key;
        // Dopo un «Annulla» l'adrenalina precedente può essere già oltre i 3 minuti: niente avviso a sorpresa.
        Rcp.Ev ad = r.lastAdr();
        if (ad != null && now - ad.t >= Rcp.ADR) firedAdr = ad.t;
    }

    private void check() {
        Rcp r = Rcp.get(this);
        if (!r.on) { stopSelf(); return; }
        if (r.inRosc()) return;
        long now = System.currentTimeMillis();
        boolean ritmo = false, adr = false;

        long cs = r.cycleStart(), k = (now - cs) / Rcp.CICLO;
        String key = cs + ":" + k;
        if (k >= 1 && !key.equals(firedCycle)) { firedCycle = key; ritmo = true; }

        Rcp.Ev ad = r.lastAdr();
        if (ad != null && now - ad.t >= Rcp.ADR && firedAdr != ad.t) { firedAdr = ad.t; adr = true; }

        if (ritmo && adr) {
            show("CONTROLLO DEL RITMO\n+ ADRENALINA");
            vibrate(VIB_RITMO);
            h.postDelayed(() -> vibrate(VIB_ADR), 2600);
        } else if (ritmo) {
            show("CONTROLLO DEL RITMO");
            vibrate(VIB_RITMO);
        } else if (adr) {
            show("ADRENALINA: 3 MINUTI");
            vibrate(VIB_ADR);
        }
    }

    private static void show(String s) { alert = s; alertAt = System.currentTimeMillis(); }

    static void vibrate(Context c, long[] p) {
        try {
            Vibrator v = Build.VERSION.SDK_INT >= 31
                    ? ((VibratorManager) c.getSystemService(VIBRATOR_MANAGER_SERVICE)).getDefaultVibrator()
                    : (Vibrator) c.getSystemService(VIBRATOR_SERVICE);
            VibrationEffect e = VibrationEffect.createWaveform(p, -1);
            if (p.length <= 2) { v.vibrate(e); return; }
            if (Build.VERSION.SDK_INT >= 33) {
                // Uso «sveglia»: vibra anche con Non disturbare o modalità notte.
                v.vibrate(e, VibrationAttributes.createForUsage(VibrationAttributes.USAGE_ALARM));
            } else {
                v.vibrate(e, new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build());
            }
        } catch (Exception ignored) { }
    }

    private void vibrate(long[] p) { vibrate(this, p); }

    private void foreground() {
        NotificationManager nm = getSystemService(NotificationManager.class);
        if (nm.getNotificationChannel(CH) == null) {
            NotificationChannel ch = new NotificationChannel(CH, "Cronometro dell'arresto", NotificationManager.IMPORTANCE_LOW);
            ch.setVibrationPattern(null);
            ch.enableVibration(false);
            nm.createNotificationChannel(ch);
        }
        Rcp r = Rcp.get(this);
        PendingIntent pi = PendingIntent.getActivity(this, 0,
                new Intent(this, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        boolean rosc = r.inRosc();
        NotificationCompat.Builder b = new NotificationCompat.Builder(this, CH)
                .setSmallIcon(R.drawable.ic_cuore)
                .setContentTitle(rosc ? "ROSC" : "Arresto cardiaco")
                .setContentText(rosc ? "Promemoria in pausa" : "Cronometro RCP attivo")
                .setCategory(NotificationCompat.CATEGORY_STOPWATCH)
                .setOngoing(true)
                .setSilent(true)
                .setContentIntent(pi);
        long base = SystemClock.elapsedRealtime() - (System.currentTimeMillis() - r.t0);
        Status st = new Status.Builder()
                .addTemplate(rosc ? "ROSC · #t#" : "RCP · #t#")
                .addPart("t", new Status.StopwatchPart(base))
                .build();
        OngoingActivity oa = new OngoingActivity.Builder(getApplicationContext(), ID, b)
                .setStaticIcon(R.drawable.ic_cuore)
                .setTouchIntent(pi)
                .setStatus(st)
                .build();
        oa.apply(getApplicationContext());
        Notification n = b.build();
        if (Build.VERSION.SDK_INT >= 34) startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE);
        else startForeground(ID, n);
    }

    @Override
    public void onDestroy() {
        h.removeCallbacksAndMessages(null);
        try { if (wl != null && wl.isHeld()) wl.release(); } catch (Exception ignored) { }
        if (self == this) self = null;
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent intent) { return null; }
}
