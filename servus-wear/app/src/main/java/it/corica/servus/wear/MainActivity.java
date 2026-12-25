package it.corica.servus.wear;

import android.app.Activity;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.speech.tts.TextToSpeech;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import org.json.JSONArray;
import org.json.JSONObject;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Locale;
import java.util.Random;

/** Ripasso veloce sul Galaxy Watch: una parola, tre risposte, poi la successiva. */
public class MainActivity extends Activity {
    static volatile MainActivity live;
    private static final int RED = 0xFFC8102E, GREEN = 0xFF16A34A, CARD = 0xFF1E1E1E;

    private LinearLayout box;
    private ScrollView scroll;
    private TextToSpeech tts;
    private boolean ttsOk = false;
    private final Random rnd = new Random();
    private String recent = "";

    private int dp(float v) { return (int) TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, getResources().getDisplayMetrics()); }

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        live = this;
        scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setGravity(Gravity.CENTER_HORIZONTAL);
        // margini ampi: lo schermo dell'orologio è rotondo
        box.setPadding(dp(22), dp(26), dp(22), dp(34));
        scroll.addView(box);
        setContentView(scroll);
        try {
            tts = new TextToSpeech(this, st -> {
                if (st == TextToSpeech.SUCCESS) {
                    int r = tts.setLanguage(Locale.GERMAN);
                    ttsOk = r != TextToSpeech.LANG_MISSING_DATA && r != TextToSpeech.LANG_NOT_SUPPORTED;
                }
            });
        } catch (Exception ignored) { }
        next();
        Store.send(this);
        Update.check(this, true, null);
    }

    @Override
    protected void onResume() { super.onResume(); Store.send(this); }

    @Override
    protected void onDestroy() {
        if (live == this) live = null;
        try { if (tts != null) tts.shutdown(); } catch (Exception ignored) { }
        super.onDestroy();
    }

    void deckChanged() { if (box.getChildCount() <= 4) next(); }

    private TextView text(String s, float sp, int color, boolean bold) {
        TextView t = new TextView(this);
        t.setText(s);
        t.setTextSize(TypedValue.COMPLEX_UNIT_SP, sp);
        t.setTextColor(color);
        t.setGravity(Gravity.CENTER);
        if (bold) t.setTypeface(Typeface.DEFAULT_BOLD);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.bottomMargin = dp(6);
        t.setLayoutParams(lp);
        box.addView(t);
        return t;
    }

    private Button button(String s, int bg, View.OnClickListener l) {
        Button b = new Button(this);
        b.setText(s);
        b.setAllCaps(false);
        b.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        b.setTextColor(Color.WHITE);
        GradientDrawable g = new GradientDrawable();
        g.setColor(bg);
        g.setCornerRadius(dp(22));
        b.setBackground(g);
        b.setPadding(dp(10), dp(8), dp(10), dp(8));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.topMargin = dp(5);
        b.setLayoutParams(lp);
        b.setOnClickListener(l);
        box.addView(b);
        return b;
    }

    private void color(Button b, int c) {
        GradientDrawable g = new GradientDrawable();
        g.setColor(c);
        g.setCornerRadius(dp(22));
        b.setBackground(g);
    }

    private JSONObject pick(JSONArray d) {
        JSONObject best = null;
        for (int n = 0; n < 12 && d.length() > 0; n++) {
            JSONObject o = d.optJSONObject(rnd.nextInt(d.length()));
            if (o == null) continue;
            best = o;
            if (!recent.contains("|" + o.optString("k") + "|")) break;
        }
        if (best != null) {
            recent = "|" + best.optString("k") + "|" + recent;
            if (recent.length() > 300) recent = recent.substring(0, 300);
        }
        return best;
    }

    void next() {
        box.removeAllViews();
        int[] t = Store.today(this);
        text("Servus Deutsch · oggi ✓" + t[0] + " ✗" + t[1], 11, 0xFF9CA3AF, false);
        JSONArray d = Store.deck(this);
        JSONObject o = pick(d);
        if (o == null) {
            text("Nessuna carta", 18, Color.WHITE, true);
            text("Apri ServusDeutsch sul telefono: le parole da ripassare arrivano qui da sole.", 13, 0xFFD1D5DB, false);
            button("Riprova", RED, v -> next());
            updateRow();
            return;
        }
        text(o.optString("t", "Come si dice?"), 12, 0xFF9CA3AF, false);
        text(o.optString("q"), 19, Color.WHITE, true);
        final String a = o.optString("a"), k = o.optString("k"), ex = o.optString("ex");
        List<String> opts = new ArrayList<>();
        opts.add(a);
        JSONArray w = o.optJSONArray("o");
        for (int i = 0; w != null && i < w.length() && opts.size() < 3; i++) {
            String x = w.optString(i);
            if (!x.isEmpty() && !opts.contains(x)) opts.add(x);
        }
        Collections.shuffle(opts, rnd);
        final List<Button> bs = new ArrayList<>();
        for (String s : opts) {
            final String pickS = s;
            bs.add(button(s, CARD, v -> {
                boolean ok = a.equals(pickS);
                for (Button x : bs) {
                    x.setEnabled(false);
                    String lbl = x.getText().toString();
                    if (lbl.equals(a)) color(x, GREEN);
                    else if (lbl.equals(pickS)) color(x, RED);
                }
                Store.addResult(this, k, ok);
                buzz(ok);
                say(a);
                if (!ex.isEmpty()) text(ex, 12, 0xFFD1D5DB, false);
                button(ok ? "Weiter ›" : "Ok, avanti ›", ok ? GREEN : RED, vv -> next());
                scroll.post(() -> scroll.fullScroll(View.FOCUS_DOWN));
            }));
        }
        scroll.post(() -> scroll.scrollTo(0, 0));
    }

    private void updateRow() {
        final TextView st = text(Update.stato, 11, 0xFF9CA3AF, false);
        if (Update.disponibile != null) {
            button("Aggiorna l'app", 0xFF374151, v -> {
                if (!Update.permesso(this) && Update.apriPermesso(this)) return;
                Update.install(this, () -> st.setText(Update.stato));
            });
        } else {
            button("Controlla aggiornamenti", 0xFF374151, v -> Update.check(this, false, () -> { next(); }));
        }
    }

    private void say(String s) {
        if (!ttsOk || tts == null) return;
        try { tts.speak(s, TextToSpeech.QUEUE_FLUSH, null, "w"); } catch (Exception ignored) { }
    }

    private void buzz(boolean ok) {
        try {
            Vibrator v = getSystemService(Vibrator.class);
            if (v != null) v.vibrate(ok ? VibrationEffect.createOneShot(40, 120) : VibrationEffect.createWaveform(new long[]{0, 60, 80, 60}, -1));
        } catch (Exception ignored) { }
    }
}
