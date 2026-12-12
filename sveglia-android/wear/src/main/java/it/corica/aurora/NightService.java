package it.corica.aurora;

import android.app.AlarmManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;
import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.IBinder;
import android.os.PowerManager;

import org.json.JSONObject;

import java.util.Calendar;

/**
 * Servizio in primo piano attivo per tutta la notte: legge accelerometro e battito,
 * ogni minuto passa i dati al motore e, quando è il momento, fa suonare la sveglia.
 */
public final class NightService extends Service implements SensorEventListener {

    public static final String ACT_START = "start", ACT_STOP = "stop", ACT_FIRE_NOW = "fire";
    private static final String CH = "night";
    private static final int NOTIF = 1;

    static volatile NightService running;

    private SensorManager sm;
    private Sensor acc, hrS;
    private boolean hrOn = false;
    private PowerManager.WakeLock wl;
    private HandlerThread th;
    private Handler h;

    private Cfg cfg;
    private SleepEngine eng;
    private long epochStart;

    // accumulo del minuto corrente
    private double accSum, accSumSq; private int accN;
    private double hrSum, hrSumSq; private int hrN;
    private float lastHr = 0;

    public static Calendar cal() { return Calendar.getInstance(); }
    public static final SleepEngine.Clock CLOCK = t -> {
        Calendar c = Calendar.getInstance(); c.setTimeInMillis(t);
        return c.get(Calendar.HOUR_OF_DAY) * 60 + c.get(Calendar.MINUTE);
    };

    public static void start(Context c) {
        Intent i = new Intent(c, NightService.class).setAction(ACT_START);
        c.startForegroundService(i);
    }

    public static void stop(Context c) {
        c.startService(new Intent(c, NightService.class).setAction(ACT_STOP));
    }

    @Override public IBinder onBind(Intent i) { return null; }

    @Override public int onStartCommand(Intent i, int flags, int id) {
        String a = i == null ? ACT_START : i.getAction();
        if (ACT_STOP.equals(a)) { finishNight(false, null); return START_NOT_STICKY; }
        if (ACT_FIRE_NOW.equals(a)) return START_NOT_STICKY;
        if (eng != null) return START_STICKY; // già in corso
        startNight();
        return START_STICKY;
    }

    private void startNight() {
        NotificationManager nm = getSystemService(NotificationManager.class);
        nm.createNotificationChannel(new NotificationChannel(CH, "Notte in corso", NotificationManager.IMPORTANCE_LOW));
        Notification n = notif("Buonanotte: sto ascoltando il tuo sonno");
        if (Build.VERSION.SDK_INT >= 34) startForeground(NOTIF, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_HEALTH);
        else startForeground(NOTIF, n);

        cfg = Cfg.load(this);
        long now = System.currentTimeMillis();
        eng = new SleepEngine(cfg.params(), now, CLOCK);
        running = this;
        Night.markStarted(this, now, eng.maxAt);

        // Sveglia di sicurezza all'orario massimo, anche se il servizio venisse chiuso
        Alarms.schedule(this, eng.maxAt);
        if (cfg.phoneBackup) Link.send(this, Cfg.MSG_NIGHT_START, String.valueOf(eng.maxAt + cfg.backupDelay * 60_000L + 120_000L));

        PowerManager pm = getSystemService(PowerManager.class);
        wl = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "aurora:night");
        wl.acquire(Math.max(60_000L, eng.maxAt - now + 30 * 60_000L));

        th = new HandlerThread("aurora-sensors");
        th.start();
        h = new Handler(th.getLooper());

        sm = getSystemService(SensorManager.class);
        acc = sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER);
        hrS = sm.getDefaultSensor(Sensor.TYPE_HEART_RATE);
        int accPeriod = cfg.saver ? 200_000 : 100_000; // 5 Hz o 10 Hz
        if (acc != null) sm.registerListener(this, acc, accPeriod, 0, h);
        setHr(true);

        epochStart = now;
        h.postDelayed(this::tick, 60_000);
    }

    private void setHr(boolean on) {
        if (hrS == null || on == hrOn) return;
        if (on) sm.registerListener(this, hrS, SensorManager.SENSOR_DELAY_NORMAL, 0, h);
        else sm.unregisterListener(this, hrS);
        hrOn = on;
        if (!on) lastHr = 0;
    }

    private void tick() {
        if (eng == null) return;
        float act = 0, hr = 0, sd = 0;
        if (accN > 1) {
            double mean = accSum / accN;
            act = (float) Math.sqrt(Math.max(0, accSumSq / accN - mean * mean));
        }
        if (hrN > 0) {
            double mean = hrSum / hrN;
            hr = (float) mean;
            sd = hrN > 1 ? (float) Math.sqrt(Math.max(0, hrSumSq / hrN - mean * mean)) : 0;
        }
        accSum = accSumSq = 0; accN = 0;
        hrSum = hrSumSq = 0; hrN = 0;

        boolean fire = eng.add(new SleepEngine.Epoch(epochStart, act, hr, sd));
        epochStart += 60_000;
        Night.saveProgress(this, eng);

        if (fire) {
            Night.markFired(this, eng);
            Alarms.ring(this);
            if (cfg.phoneBackup) Link.send(this, Cfg.MSG_FIRED, String.valueOf(System.currentTimeMillis() + cfg.backupDelay * 60_000L));
            setHr(false);
            // continuo solo ad aspettare lo spegnimento, senza sensori
            if (acc != null) sm.unregisterListener(this, acc);
            updateNotif("Sveglia! (" + eng.reason + ")");
            return;
        }

        // Risparmio batteria: battito solo nella prima ora e vicino alla finestra
        if (cfg.saver) {
            long now = System.currentTimeMillis();
            long ws = eng.winStart();
            boolean near = !eng.asleep() || (ws > 0 && now >= ws - 20 * 60_000L) || now >= eng.maxAt - 40 * 60_000L;
            setHr(near);
        }
        updateNotif(status());
        h.postDelayed(this::tick, Math.max(1000, epochStart + 60_000 - System.currentTimeMillis()));
    }

    String status() {
        if (eng == null) return "";
        if (!eng.asleep()) return "In attesa che ti addormenti · massimo " + Cfg.hm(cfg.maxTime);
        Calendar c = Calendar.getInstance(); c.setTimeInMillis(eng.winStart());
        Calendar e = Calendar.getInstance(); e.setTimeInMillis(eng.winEnd());
        Calendar o = Calendar.getInstance(); o.setTimeInMillis(eng.onset);
        return "Addormentato alle " + fmt(o) + (eng.onsetFallback ? " (stima)" : "") + " · finestra " + fmt(c) + "–" + fmt(e);
    }

    static String fmt(Calendar c) { return Cfg.hm(c.get(Calendar.HOUR_OF_DAY) * 60 + c.get(Calendar.MINUTE)); }

    @Override public void onSensorChanged(SensorEvent e) {
        if (e.sensor.getType() == Sensor.TYPE_ACCELEROMETER) {
            double m = Math.sqrt(e.values[0] * e.values[0] + e.values[1] * e.values[1] + e.values[2] * e.values[2]);
            accSum += m; accSumSq += m * m; accN++;
        } else if (e.sensor.getType() == Sensor.TYPE_HEART_RATE) {
            float v = e.values[0];
            if (v > 30 && v < 200 && e.accuracy >= SensorManager.SENSOR_STATUS_ACCURACY_LOW) {
                hrSum += v; hrSumSq += v * v; hrN++; lastHr = v;
            }
        }
    }

    @Override public void onAccuracyChanged(Sensor s, int a) { }

    /** Chiamato quando la sveglia viene spenta (o la notte annullata). */
    void finishNight(boolean woke, String reason) {
        if (eng != null) {
            Night.finish(this, eng, woke);
            if (cfg != null && cfg.phoneBackup) Link.send(this, woke ? Cfg.MSG_STOPPED : Cfg.MSG_NIGHT_CANCEL, "");
        }
        cleanup();
        stopForeground(STOP_FOREGROUND_REMOVE);
        stopSelf();
    }

    private void cleanup() {
        if (sm != null) sm.unregisterListener(this);
        hrOn = false;
        if (h != null) h.removeCallbacksAndMessages(null);
        if (th != null) th.quitSafely();
        if (wl != null && wl.isHeld()) wl.release();
        eng = null;
        running = null;
    }

    @Override public void onDestroy() { cleanup(); super.onDestroy(); }

    SleepEngine engine() { return eng; }

    private Notification notif(String text) {
        PendingIntent open = PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class), PendingIntent.FLAG_IMMUTABLE);
        return new Notification.Builder(this, CH)
                .setSmallIcon(R.drawable.ic_moon)
                .setContentTitle("Aurora")
                .setContentText(text)
                .setOngoing(true)
                .setContentIntent(open)
                .setCategory(Notification.CATEGORY_ALARM)
                .build();
    }

    private void updateNotif(String text) {
        getSystemService(NotificationManager.class).notify(NOTIF, notif(text));
    }

    static JSONObject summary(SleepEngine e) { return Night.toJson(e); }
}
