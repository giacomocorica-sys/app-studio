package it.corica.aurora;

import android.app.Activity;
import android.graphics.Color;
import android.graphics.Typeface;
import android.media.AudioAttributes;
import android.media.Ringtone;
import android.media.RingtoneManager;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.view.Gravity;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

import java.util.Calendar;

/** Sveglia di riserva sul telefono (suono + vibrazione). */
public final class BackupActivity extends Activity {
    private Ringtone rt;
    private Vibrator vib;
    private final Handler h = new Handler(Looper.getMainLooper());

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        setShowWhenLocked(true);
        setTurnScreenOn(true);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        getSharedPreferences("aurora", 0).edit().putLong("backupAt", 0).apply();

        LinearLayout l = new LinearLayout(this);
        l.setOrientation(LinearLayout.VERTICAL);
        l.setGravity(Gravity.CENTER);
        l.setBackgroundColor(Color.parseColor("#1B1035"));
        l.setPadding(64, 64, 64, 64);

        TextView t = new TextView(this);
        Calendar c = Calendar.getInstance();
        t.setText(Cfg.hm(c.get(Calendar.HOUR_OF_DAY) * 60 + c.get(Calendar.MINUTE)));
        t.setTextSize(64);
        t.setTypeface(Typeface.DEFAULT_BOLD);
        t.setTextColor(Color.parseColor("#FFD58A"));
        t.setGravity(Gravity.CENTER);
        l.addView(t);

        TextView w = new TextView(this);
        w.setText("Sveglia di riserva\nLa sveglia dell'orologio non è stata spenta");
        w.setTextSize(16);
        w.setTextColor(Color.parseColor("#C9C2E8"));
        w.setGravity(Gravity.CENTER);
        w.setPadding(0, 16, 0, 48);
        l.addView(w);

        Button stop = new Button(this);
        stop.setText("Spegni");
        stop.setAllCaps(false);
        stop.setTextSize(22);
        stop.setTextColor(Color.parseColor("#1B1035"));
        stop.setBackgroundColor(Color.parseColor("#FFB347"));
        stop.setOnClickListener(v -> finish());
        l.addView(stop, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 180));
        setContentView(l);

        try {
            Uri u = RingtoneManager.getActualDefaultRingtoneUri(this, RingtoneManager.TYPE_ALARM);
            if (u == null) u = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE);
            rt = RingtoneManager.getRingtone(this, u);
            rt.setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).build());
            if (android.os.Build.VERSION.SDK_INT >= 28) rt.setLooping(true);
            rt.play();
        } catch (Exception ignored) { }
        vib = getSystemService(Vibrator.class);
        if (vib != null) vib.vibrate(VibrationEffect.createWaveform(new long[]{0, 800, 600}, 1));
        h.postDelayed(this::finish, 10 * 60_000L);
    }

    @Override protected void onDestroy() {
        h.removeCallbacksAndMessages(null);
        if (rt != null) try { rt.stop(); } catch (Exception ignored) { }
        if (vib != null) vib.cancel();
        super.onDestroy();
    }
}
