package it.corica.aurora;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.Typeface;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import org.json.JSONArray;
import org.json.JSONObject;

import java.util.ArrayList;
import java.util.Calendar;
import java.util.List;

/** Schermata principale sull'orologio. */
public final class MainActivity extends Activity {
    private LinearLayout box;
    private ScrollView sv;
    private final Handler h = new Handler(Looper.getMainLooper());
    private final Runnable refresh = new Runnable() { @Override public void run() { render(); h.postDelayed(this, 30_000); } };

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        sv = new ScrollView(this);
        sv.setBackgroundColor(Color.parseColor("#120B26"));
        box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setGravity(Gravity.CENTER_HORIZONTAL);
        int pad = (int) (getResources().getDisplayMetrics().widthPixels * 0.12f);
        box.setPadding(pad, pad / 2, pad, pad);
        sv.addView(box);
        setContentView(sv);
        askPermissions();
        new Updater(this, "wear", this::ask).check(true);
    }

    @Override protected void onResume() {
        super.onResume();
        if (NightService.running == null && Night.active(this) && System.currentTimeMillis() > Night.maxAt(this) + 60 * 60_000L) {
            Night.finishOrphan(this);
        }
        h.post(refresh);
        sv.requestFocus();
        Link.read(this, Cfg.PATH, false, (p, json) -> {
            Cfg c = Cfg.fromJson(json);
            if (c.stamp > Cfg.load(this).stamp) { c.save(this); render(); }
        });
    }

    @Override protected void onPause() { h.removeCallbacks(refresh); super.onPause(); }

    private void askPermissions() {
        List<String> need = new ArrayList<>();
        if (checkSelfPermission(Manifest.permission.BODY_SENSORS) != PackageManager.PERMISSION_GRANTED) need.add(Manifest.permission.BODY_SENSORS);
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) need.add(Manifest.permission.POST_NOTIFICATIONS);
        if (!need.isEmpty()) requestPermissions(need.toArray(new String[0]), 1);
    }

    private void render() {
        box.removeAllViews();
        Cfg c = Cfg.load(this);
        title("Aurora");

        NightService s = NightService.running;
        if (s != null && s.engine() != null) {
            text(s.status(), 14, "#FFD58A");
            text("Massimo alle " + Cfg.hm(c.maxTime), 12, "#C9C2E8");
            button("Annulla la notte", "#3A2C66", "#FFFFFF", v -> ask("Annullare?", "La sveglia intelligente di stanotte verrà spenta.", () -> {
                Alarms.cancel(this);
                NightService.stop(this);
                h.postDelayed(this::render, 500);
            }));
        } else {
            text("Sonno " + Cfg.dur(c.sleepMin) + "\nfinestra −" + c.winBefore + "/+" + c.winAfter + " min\nmassimo " + Cfg.hm(c.maxTime)
                    + (c.minTimeOn ? " · minimo " + Cfg.hm(c.minTime) : ""), 13, "#C9C2E8");
            button("Vado a letto", "#FFB347", "#1B1035", v -> {
                if (checkSelfPermission(Manifest.permission.BODY_SENSORS) != PackageManager.PERMISSION_GRANTED) {
                    askPermissions();
                    return;
                }
                NightService.start(this);
                h.postDelayed(this::render, 800);
            });
        }

        JSONArray hist = Night.history(this);
        if (hist.length() > 0) {
            JSONObject n = hist.optJSONObject(0);
            text("Ultima notte", 13, "#FFFFFF").setTypeface(Typeface.DEFAULT_BOLD);
            text(lastNight(n), 12, "#C9C2E8");
        }
        text("Impostazioni dall'app Aurora sul telefono", 11, "#8A82AE");
        button("Cerca aggiornamenti", "#241A45", "#C9C2E8", v -> new Updater(this, "wear", this::ask).check(false));
        text("Versione " + Updater.myName(this), 10, "#6D6690");
    }

    static String lastNight(JSONObject n) {
        if (n == null) return "";
        long onset = n.optLong("onset"), woke = n.optLong("fired") > 0 ? n.optLong("fired") : n.optLong("woke");
        StringBuilder sb = new StringBuilder();
        if (onset > 0) sb.append("Addormentato ").append(t(onset)).append(n.optBoolean("fallback") ? " (stima)" : "").append("\n");
        if (woke > 0) sb.append("Sveglia ").append(t(woke)).append(" · ").append(n.optString("reason")).append("\n");
        if (onset > 0 && woke > onset) {
            int min = (int) ((woke - onset) / 60_000) - n.optInt("awakeMin");
            sb.append("Dormito ").append(Cfg.dur(Math.max(0, min)));
        }
        String st = n.optString("stages");
        int d = 0, l = 0, w = 0;
        for (char ch : st.toCharArray()) { if (ch == 'D') d++; else if (ch == 'L') l++; else if (ch == 'W') w++; }
        if (d + l > 0) sb.append("\nProfondo ").append(d * 100 / (d + l + w)).append("% · risvegli lunghi ").append(n.optInt("longWakes"));
        return sb.toString();
    }

    static String t(long ms) { Calendar c = Calendar.getInstance(); c.setTimeInMillis(ms); return NightService.fmt(c); }

    private TextView title(String s) {
        TextView t = text(s, 18, "#FFD58A");
        t.setTypeface(Typeface.DEFAULT_BOLD);
        return t;
    }

    private TextView text(String s, int size, String color) {
        TextView t = new TextView(this);
        t.setText(s);
        t.setTextSize(size);
        t.setTextColor(Color.parseColor(color));
        t.setGravity(Gravity.CENTER);
        t.setPadding(0, 8, 0, 8);
        box.addView(t);
        return t;
    }

    private void button(String s, String bg, String fg, View.OnClickListener l) {
        Button b = new Button(this);
        b.setText(s);
        b.setAllCaps(false);
        b.setTextColor(Color.parseColor(fg));
        b.setBackgroundColor(Color.parseColor(bg));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.topMargin = 8;
        lp.bottomMargin = 8;
        b.setLayoutParams(lp);
        b.setOnClickListener(l);
        box.addView(b);
    }

    void ask(String title, String msg, Runnable yes) {
        new AlertDialog.Builder(this).setTitle(title).setMessage(msg)
                .setPositiveButton("Sì", (d, w) -> yes.run())
                .setNegativeButton("No", null).show();
    }
}
