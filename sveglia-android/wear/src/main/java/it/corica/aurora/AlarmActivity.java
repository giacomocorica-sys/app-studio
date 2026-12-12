package it.corica.aurora;

import android.app.Activity;
import android.content.Context;
import android.graphics.Color;
import android.graphics.Typeface;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.os.VibratorManager;
import android.view.Gravity;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

import java.util.Calendar;

/** Schermata della sveglia: vibrazione crescente, «Sono sveglio» o «Ancora N min». */
public final class AlarmActivity extends Activity {
    private Vibrator vib;
    private final Handler h = new Handler(Looper.getMainLooper());
    private int step = 0;
    private Cfg cfg;
    private boolean done = false;
    private static final int STEPS = 5;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        setShowWhenLocked(true);
        setTurnScreenOn(true);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        cfg = Cfg.load(this);

        // Se la sveglia di sicurezza è arrivata mentre il servizio era ancora attivo
        // (orario massimo), il servizio registra il motivo
        NightService s = NightService.running;
        if (s != null && s.engine() != null && s.engine().reason == null) {
            s.engine().reason = "orario massimo";
            s.engine().firedAt = System.currentTimeMillis();
        }

        LinearLayout l = new LinearLayout(this);
        l.setOrientation(LinearLayout.VERTICAL);
        l.setGravity(Gravity.CENTER);
        l.setBackgroundColor(Color.parseColor("#1B1035"));
        l.setPadding(24, 24, 24, 24);

        TextView t = new TextView(this);
        Calendar c = Calendar.getInstance();
        t.setText(NightService.fmt(c));
        t.setTextSize(34);
        t.setTypeface(Typeface.DEFAULT_BOLD);
        t.setTextColor(Color.parseColor("#FFD58A"));
        t.setGravity(Gravity.CENTER);
        l.addView(t);

        TextView w = new TextView(this);
        String why = s != null && s.engine() != null && s.engine().reason != null ? s.engine().reason : "Buongiorno";
        w.setText(why.substring(0, 1).toUpperCase() + why.substring(1));
        w.setTextSize(13);
        w.setTextColor(Color.parseColor("#C9C2E8"));
        w.setGravity(Gravity.CENTER);
        l.addView(w);

        Button stop = btn("Sono sveglio", "#FFB347", "#1B1035");
        stop.setOnClickListener(v -> stop());
        l.addView(stop);

        Button snooze = btn("Ancora " + cfg.snoozeMin + " min", "#3A2C66", "#FFFFFF");
        snooze.setOnClickListener(v -> snooze());
        l.addView(snooze);

        setContentView(l);

        if (android.os.Build.VERSION.SDK_INT >= 31) vib = ((VibratorManager) getSystemService(Context.VIBRATOR_MANAGER_SERVICE)).getDefaultVibrator();
        else vib = (Vibrator) getSystemService(Context.VIBRATOR_SERVICE);
        step = cfg.ramp ? 0 : STEPS - 1;
        buzz();
        // dopo 10 minuti senza risposta rimando (il telefono di riserva sarà già partito)
        h.postDelayed(() -> { if (!done) snooze(); }, 10 * 60_000L);
    }

    private Button btn(String text, String bg, String fg) {
        Button b = new Button(this);
        b.setText(text);
        b.setAllCaps(false);
        b.setTextSize(14);
        b.setTextColor(Color.parseColor(fg));
        b.setBackgroundColor(Color.parseColor(bg));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.topMargin = 10;
        b.setLayoutParams(lp);
        return b;
    }

    private void buzz() {
        if (done || vib == null) return;
        int amp = Math.min(255, 50 + step * (205 / (STEPS - 1)));
        VibrationEffect e;
        if (vib.hasAmplitudeControl()) {
            e = VibrationEffect.createWaveform(new long[]{0, 600, 400}, new int[]{0, amp, 0}, 1);
        } else {
            long on = 200 + step * 150L;
            e = VibrationEffect.createWaveform(new long[]{0, on, 1000 - Math.min(on, 800)}, 1);
        }
        vib.cancel();
        vib.vibrate(e);
        if (step < STEPS - 1) {
            step++;
            h.postDelayed(this::buzz, Math.max(5, cfg.rampSec / (STEPS - 1)) * 1000L);
        }
    }

    private void silence() {
        done = true;
        h.removeCallbacksAndMessages(null);
        if (vib != null) vib.cancel();
    }

    private void stop() {
        silence();
        Alarms.cancel(this);
        NightService s = NightService.running;
        if (s != null) s.finishNight(true, null);
        else {
            Night.finishOrphan(this);
            if (cfg.phoneBackup) Link.send(this, Cfg.MSG_STOPPED, "");
        }
        finish();
    }

    private void snooze() {
        silence();
        long at = System.currentTimeMillis() + cfg.snoozeMin * 60_000L;
        Alarms.schedule(this, at);
        if (cfg.phoneBackup) Link.send(this, Cfg.MSG_FIRED, String.valueOf(at + cfg.backupDelay * 60_000L));
        finish();
    }

    @Override protected void onDestroy() {
        // chiusa senza scegliere (es. scorrendo): la tratto come «ancora N min»
        if (!done) snooze();
        super.onDestroy();
    }
}
