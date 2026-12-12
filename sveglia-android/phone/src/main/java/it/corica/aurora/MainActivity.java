package it.corica.aurora;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.app.TimePickerDialog;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.os.Bundle;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.NumberPicker;
import android.widget.ScrollView;
import android.widget.Switch;
import android.widget.TextView;
import android.widget.Toast;

import com.google.android.gms.wearable.Node;
import com.google.android.gms.wearable.Wearable;

import org.json.JSONArray;
import org.json.JSONObject;

import java.util.Calendar;
import java.util.Locale;

/** App sul telefono: impostazioni, statistiche, sveglia di riserva, aggiornamenti. */
public final class MainActivity extends Activity {
    private LinearLayout box;
    private Cfg cfg;
    private String watchName = null;
    private float dp;

    private static final String BG = "#120B26", CARD = "#1E1540", TXT = "#FFFFFF", SUB = "#B7AEDB", ACC = "#FFB347";

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        dp = getResources().getDisplayMetrics().density;
        getWindow().setStatusBarColor(Color.parseColor(BG));
        getWindow().setNavigationBarColor(Color.parseColor(BG));
        ScrollView sv = new ScrollView(this);
        sv.setBackgroundColor(Color.parseColor(BG));
        sv.setFitsSystemWindows(true);
        box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        int pad = (int) (18 * dp);
        box.setPadding(pad, pad, pad, pad * 2);
        sv.addView(box);
        setContentView(sv);
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED)
            requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, 1);
        new Updater(this, "phone", this::ask).check(true);
    }

    @Override protected void onResume() {
        super.onResume();
        cfg = Cfg.load(this);
        render();
        Wearable.getNodeClient(this).getConnectedNodes().addOnSuccessListener(nodes -> {
            watchName = nodes.isEmpty() ? "" : nodes.get(0).getDisplayName();
            render();
        });
        Link.read(this, Cfg.NIGHT_PREFIX, true, (p, json) -> { PhoneListener.store(this, json); });
        box.postDelayed(this::render, 1500);
    }

    private void save() {
        cfg.stamp = System.currentTimeMillis();
        cfg.save(this);
        Link.put(this, Cfg.PATH, cfg.toJson().toString());
        render();
    }

    // ---------- interfaccia ----------

    private void render() {
        box.removeAllViews();
        TextView t = text("Aurora", 30, ACC);
        t.setTypeface(Typeface.DEFAULT_BOLD);
        text("Sveglia intelligente per Galaxy Watch", 14, SUB);
        if (watchName != null) text(watchName.isEmpty() ? "⚠ Orologio non collegato: le modifiche arriveranno quando si ricollega"
                : "✓ Collegato a " + watchName, 13, watchName.isEmpty() ? "#FF9A9A" : "#9BE3A8");
        long bk = Backup.next(this);
        if (bk > 0) text("Sveglia di riserva programmata alle " + hm(bk), 13, SUB);

        LinearLayout c = card("Quando svegliarmi");
        row(c, "Ore di sonno", Cfg.dur(cfg.sleepMin), "Contate da quando ti addormenti davvero", v -> durDialog());
        row(c, "Finestra prima dell'obiettivo", cfg.winBefore + " min", "Da quando può svegliarti se sei in sonno leggero",
                v -> num("Finestra prima", 0, 60, 5, cfg.winBefore, "min", x -> cfg.winBefore = x));
        row(c, "Finestra dopo l'obiettivo", cfg.winAfter + " min", "Fino a quando può aspettare il sonno leggero",
                v -> num("Finestra dopo", 0, 30, 5, cfg.winAfter, "min", x -> cfg.winAfter = x));
        row(c, "Orario massimo", Cfg.hm(cfg.maxTime), "Suona comunque a quest'ora, sempre", v -> time(cfg.maxTime, x -> cfg.maxTime = x));
        sw(c, "Orario minimo", cfg.minTimeOn, "Mai prima di " + Cfg.hm(cfg.minTime), on -> cfg.minTimeOn = on);
        if (cfg.minTimeOn) row(c, "  Non prima delle", Cfg.hm(cfg.minTime), null, v -> time(cfg.minTime, x -> cfg.minTime = x));

        c = card("Risvegli durante la notte");
        row(c, "Se ti svegli a lungo", Cfg.WAKE_MODES[cfg.wakeMode], null, v -> choice("Risvegli lunghi", Cfg.WAKE_MODES, cfg.wakeMode, x -> cfg.wakeMode = x));
        row(c, "Conta come risveglio lungo dopo", cfg.wakeThresh + " min", null,
                v -> num("Risveglio lungo dopo", 5, 60, 5, cfg.wakeThresh, "min", x -> cfg.wakeThresh = x));

        c = card("Addormentamento");
        row(c, "Minuti fermo e calmo", cfg.stableMin + " min", "Quanto devi restare immobile, col battito calmo, per dire che dormi",
                v -> num("Minuti fermo", 5, 30, 1, cfg.stableMin, "min", x -> cfg.stableMin = x));
        row(c, "Se non lo rileva entro", cfg.onsetTimeout + " min", "…dopo «Vado a letto»",
                v -> num("Tempo massimo di rilevamento", 30, 180, 10, cfg.onsetTimeout, "min", x -> cfg.onsetTimeout = x));
        row(c, "…usa andata a letto +", cfg.fallbackMargin + " min", "Stima dell'addormentamento in quel caso",
                v -> num("Margine", 0, 60, 5, cfg.fallbackMargin, "min", x -> cfg.fallbackMargin = x));
        row(c, "Sensibilità", Cfg.SENS[cfg.sensitivity], "Alta = sveglia al minimo segno di sonno leggero",
                v -> choice("Sensibilità", Cfg.SENS, cfg.sensitivity, x -> cfg.sensitivity = x));

        c = card("Sveglia");
        sw(c, "Vibrazione crescente", cfg.ramp, "Da leggera a forte in " + cfg.rampSec + " s", on -> cfg.ramp = on);
        if (cfg.ramp) row(c, "  Durata dell'aumento", cfg.rampSec + " s", null, v -> num("Durata dell'aumento", 15, 180, 15, cfg.rampSec, "s", x -> cfg.rampSec = x));
        row(c, "Rimanda di", cfg.snoozeMin + " min", null, v -> num("Rimanda di", 1, 15, 1, cfg.snoozeMin, "min", x -> cfg.snoozeMin = x));
        sw(c, "Sveglia di riserva sul telefono", cfg.phoneBackup, "Suona qui se non spegni l'orologio entro " + cfg.backupDelay + " min", on -> cfg.phoneBackup = on);
        if (cfg.phoneBackup) row(c, "  Dopo", cfg.backupDelay + " min", null, v -> num("Riserva dopo", 1, 10, 1, cfg.backupDelay, "min", x -> cfg.backupDelay = x));
        sw(c, "Risparmio batteria", cfg.saver, "Battito letto solo nella prima ora e vicino alla finestra", on -> cfg.saver = on);

        nightsSection();

        c = card("App");
        text(c, "Versione " + Updater.myName(this), 13, SUB);
        button(c, "Cerca aggiornamenti", v -> new Updater(this, "phone", this::ask).check(false));
        button(c, "Prova la sveglia di riserva", v -> {
            Backup.schedule(this, System.currentTimeMillis() + 5000);
            Toast.makeText(this, "Suona tra 5 secondi", Toast.LENGTH_SHORT).show();
        });
    }

    private void nightsSection() {
        JSONArray a = PhoneListener.nights(this);
        LinearLayout c = card("Statistiche");
        if (a.length() == 0) { text(c, "Nessuna notte ancora. Sull'orologio apri Aurora e tocca «Vado a letto».", 14, SUB); return; }
        // medie degli ultimi 7
        int n = 0; long sleepSum = 0, onsetLatSum = 0; int deepSum = 0, wakesSum = 0;
        for (int i = 0; i < a.length() && i < 7; i++) {
            JSONObject o = a.optJSONObject(i);
            long on = o.optLong("onset"), end = end(o);
            if (on <= 0 || end <= on) continue;
            n++;
            sleepSum += (end - on) / 60_000 - o.optInt("awakeMin");
            onsetLatSum += Math.max(0, (on - o.optLong("bed")) / 60_000);
            deepSum += deepPct(o.optString("stages"));
            wakesSum += o.optInt("longWakes");
        }
        if (n > 0) text(c, "Ultime " + n + " notti: dormito in media " + Cfg.dur((int) (sleepSum / n))
                + " · ti addormenti in " + (onsetLatSum / n) + " min · profondo " + (deepSum / n) + "% · risvegli lunghi " + String.format(Locale.ITALY, "%.1f", wakesSum / (float) n), 14, TXT);
        text(c, "Grafico: più alto = più sveglio. Viola chiaro = sonno leggero, blu = profondo, rosso = sveglio, fascia dorata = finestra.", 12, SUB);
        for (int i = 0; i < a.length() && i < 14; i++) {
            JSONObject o = a.optJSONObject(i);
            Calendar d = Calendar.getInstance(); d.setTimeInMillis(o.optLong("bed"));
            String day = String.format(Locale.ITALY, "%1$ta %1$te %1$tb", d);
            long on = o.optLong("onset"), end = end(o);
            StringBuilder sb = new StringBuilder();
            sb.append("A letto ").append(hm(o.optLong("bed")));
            if (on > 0) sb.append(" · addormentato ").append(hm(on)).append(o.optBoolean("fallback") ? " (stima)" : "");
            if (end > 0) sb.append(" · sveglia ").append(hm(end));
            if (on > 0 && end > on) sb.append("\nDormito ").append(Cfg.dur((int) ((end - on) / 60_000 - o.optInt("awakeMin"))))
                    .append(" · profondo ").append(deepPct(o.optString("stages"))).append("%")
                    .append(" · risvegli lunghi ").append(o.optInt("longWakes"));
            if (o.optInt("hr") > 0) sb.append(" · battito medio ").append(o.optInt("hr"));
            if (!o.optString("reason").isEmpty()) sb.append("\nMotivo: ").append(o.optString("reason"));
            TextView h = text(c, day, 15, ACC);
            h.setTypeface(Typeface.DEFAULT_BOLD);
            h.setPadding(0, (int) (14 * dp), 0, 0);
            text(c, sb.toString(), 13, SUB);
            String st = o.optString("stages");
            float wa = -1, wb = -1;
            long bed = o.optLong("bed"), ws = o.optLong("winStart"), we = o.optLong("winEnd");
            if (st.length() > 0 && ws > bed && we > ws) {
                float tot = st.length() * 60_000f;
                wa = (ws - bed) / tot; wb = Math.min(1f, (we - bed) / tot);
            }
            c.addView(new HypnoView(this, st, wa, wb));
        }
    }

    static long end(JSONObject o) { return o.optLong("fired") > 0 ? o.optLong("fired") : o.optLong("woke"); }

    static int deepPct(String st) {
        int d = 0, s = 0;
        for (char ch : st.toCharArray()) { if (ch == 'D') { d++; s++; } else if (ch == 'L' || ch == 'W') s++; }
        return s == 0 ? 0 : d * 100 / s;
    }

    static String hm(long ms) {
        Calendar c = Calendar.getInstance(); c.setTimeInMillis(ms);
        return Cfg.hm(c.get(Calendar.HOUR_OF_DAY) * 60 + c.get(Calendar.MINUTE));
    }

    private LinearLayout card(String title) {
        TextView h = text(title, 13, SUB);
        h.setTypeface(Typeface.DEFAULT_BOLD);
        h.setAllCaps(true);
        h.setPadding(0, (int) (22 * dp), 0, (int) (6 * dp));
        LinearLayout c = new LinearLayout(this);
        c.setOrientation(LinearLayout.VERTICAL);
        int p = (int) (14 * dp);
        c.setPadding(p, p / 2, p, p);
        GradientDrawable g = new GradientDrawable();
        g.setColor(Color.parseColor(CARD));
        g.setCornerRadius(18 * dp);
        c.setBackground(g);
        box.addView(c);
        return c;
    }

    private TextView text(String s, int size, String color) { return text(box, s, size, color); }

    private TextView text(LinearLayout parent, String s, int size, String color) {
        TextView t = new TextView(this);
        t.setText(s);
        t.setTextSize(size);
        t.setTextColor(Color.parseColor(color));
        t.setPadding(0, (int) (4 * dp), 0, (int) (4 * dp));
        parent.addView(t);
        return t;
    }

    private void row(LinearLayout parent, String label, String value, String hint, View.OnClickListener l) {
        LinearLayout r = new LinearLayout(this);
        r.setOrientation(LinearLayout.VERTICAL);
        r.setPadding(0, (int) (10 * dp), 0, (int) (10 * dp));
        LinearLayout top = new LinearLayout(this);
        top.setGravity(Gravity.CENTER_VERTICAL);
        TextView a = new TextView(this);
        a.setText(label); a.setTextSize(15); a.setTextColor(Color.parseColor(TXT));
        top.addView(a, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1));
        TextView v = new TextView(this);
        v.setText(value); v.setTextSize(15); v.setTextColor(Color.parseColor(ACC)); v.setGravity(Gravity.END);
        v.setMaxWidth((int) (170 * dp));
        top.addView(v);
        r.addView(top);
        if (hint != null) {
            TextView hh = new TextView(this);
            hh.setText(hint); hh.setTextSize(12); hh.setTextColor(Color.parseColor(SUB));
            r.addView(hh);
        }
        r.setOnClickListener(l);
        r.setClickable(true);
        parent.addView(r);
    }

    interface IntSet { void set(int x); }
    interface BoolSet { void set(boolean x); }

    private void sw(LinearLayout parent, String label, boolean on, String hint, BoolSet s) {
        LinearLayout r = new LinearLayout(this);
        r.setOrientation(LinearLayout.VERTICAL);
        r.setPadding(0, (int) (6 * dp), 0, (int) (6 * dp));
        Switch w = new Switch(this);
        w.setText(label); w.setTextSize(15); w.setTextColor(Color.parseColor(TXT));
        w.setChecked(on);
        w.setOnCheckedChangeListener((b, x) -> { s.set(x); save(); });
        r.addView(w);
        if (hint != null) {
            TextView hh = new TextView(this);
            hh.setText(hint); hh.setTextSize(12); hh.setTextColor(Color.parseColor(SUB));
            r.addView(hh);
        }
        parent.addView(r);
    }

    private void button(LinearLayout parent, String s, View.OnClickListener l) {
        Button b = new Button(this);
        b.setText(s);
        b.setAllCaps(false);
        b.setOnClickListener(l);
        parent.addView(b);
    }

    private void num(String title, int min, int max, int step, int cur, String unit, IntSet s) {
        int n = (max - min) / step + 1;
        String[] labels = new String[n];
        for (int i = 0; i < n; i++) labels[i] = (min + i * step) + " " + unit;
        NumberPicker np = new NumberPicker(this);
        np.setMinValue(0); np.setMaxValue(n - 1); np.setDisplayedValues(labels);
        np.setValue(Math.max(0, Math.min(n - 1, Math.round((cur - min) / (float) step))));
        np.setWrapSelectorWheel(false);
        new AlertDialog.Builder(this).setTitle(title).setView(np)
                .setPositiveButton("OK", (d, w) -> { s.set(min + np.getValue() * step); save(); })
                .setNegativeButton("Annulla", null).show();
    }

    private void durDialog() {
        LinearLayout l = new LinearLayout(this);
        l.setGravity(Gravity.CENTER);
        NumberPicker h = new NumberPicker(this);
        h.setMinValue(3); h.setMaxValue(11); h.setValue(cfg.sleepMin / 60);
        String[] mins = new String[12];
        for (int i = 0; i < 12; i++) mins[i] = String.format(Locale.ITALY, "%02d", i * 5);
        NumberPicker m = new NumberPicker(this);
        m.setMinValue(0); m.setMaxValue(11); m.setDisplayedValues(mins); m.setValue((cfg.sleepMin % 60) / 5);
        TextView sep = new TextView(this); sep.setText("  h  "); sep.setTextSize(18);
        TextView sep2 = new TextView(this); sep2.setText("  min"); sep2.setTextSize(18);
        l.addView(h); l.addView(sep); l.addView(m); l.addView(sep2);
        new AlertDialog.Builder(this).setTitle("Ore di sonno").setView(l)
                .setPositiveButton("OK", (d, w) -> { cfg.sleepMin = h.getValue() * 60 + m.getValue() * 5; save(); })
                .setNegativeButton("Annulla", null).show();
    }

    private void time(int cur, IntSet s) {
        new TimePickerDialog(this, (v, hh, mm) -> { s.set(hh * 60 + mm); save(); }, cur / 60, cur % 60, true).show();
    }

    private void choice(String title, String[] items, int cur, IntSet s) {
        new AlertDialog.Builder(this).setTitle(title)
                .setSingleChoiceItems(items, cur, (d, w) -> { s.set(w); d.dismiss(); save(); })
                .setNegativeButton("Annulla", null).show();
    }

    void ask(String title, String msg, Runnable yes) {
        new AlertDialog.Builder(this).setTitle(title).setMessage(msg)
                .setPositiveButton("Sì", (d, w) -> yes.run())
                .setNegativeButton("No", null).show();
    }
}
