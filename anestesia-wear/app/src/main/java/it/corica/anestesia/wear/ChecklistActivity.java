package it.corica.anestesia.wear;

import android.app.Activity;
import android.content.Intent;
import android.net.Uri;
import android.os.Bundle;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.speech.RecognizerIntent;
import android.view.Gravity;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import com.google.android.gms.wearable.DataClient;
import com.google.android.gms.wearable.DataEvent;
import com.google.android.gms.wearable.DataEventBuffer;
import com.google.android.gms.wearable.Wearable;

import org.json.JSONArray;
import org.json.JSONObject;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Locale;

/**
 * Checklist delle emergenze arrivate dal telefono. Ogni spunta (a tocco o a voce) va subito al telefono,
 * e le spunte fatte sul telefono tornano qui.
 */
public class ChecklistActivity extends Activity implements DataClient.OnDataChangedListener {
    private static final int RQ_VOCE = 21;
    private ScrollView sv;
    private LinearLayout col;
    private String aperta; // id della checklist mostrata, null = elenco
    private final ArrayList<Integer> fatte = new ArrayList<>();

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        col = Ui.column(this);
        sv = Ui.scroller(this, col);
        sv.setBackgroundColor(0xFF000000);
        setContentView(sv);
        aperta = b == null ? null : b.getString("aperta");
        build();
        Sync.refreshPaziente(this, () -> runOnUiThread(this::build));
    }

    @Override
    protected void onSaveInstanceState(Bundle o) { super.onSaveInstanceState(o); o.putString("aperta", aperta); }

    @Override
    protected void onResume() {
        super.onResume();
        sv.requestFocus();
        try { Wearable.getDataClient(this).addListener(this); } catch (Exception ignored) { }
    }

    @Override
    protected void onPause() {
        super.onPause();
        try { Wearable.getDataClient(this).removeListener(this); } catch (Exception ignored) { }
    }

    @Override
    public void onDataChanged(DataEventBuffer ev) {
        boolean ch = false;
        for (DataEvent e : ev)
            if (e.getType() == DataEvent.TYPE_CHANGED && "/checklist".equals(e.getDataItem().getUri().getPath())) {
                Sync.saveChecklist(this, e.getDataItem());
                ch = true;
            }
        if (ch) runOnUiThread(this::build);
    }

    @SuppressWarnings("deprecation")
    @Override
    public void onBackPressed() {
        if (aperta != null) { aperta = null; build(); }
        else super.onBackPressed();
    }

    private JSONObject lista(String id) {
        JSONArray ls = Sync.arr(Sync.checklist(this), "lists");
        for (int i = 0; i < ls.length(); i++) {
            JSONObject l = ls.optJSONObject(i);
            if (l != null && id.equals(l.optString("id"))) return l;
        }
        return null;
    }

    private void build() {
        col.removeAllViews();
        JSONObject l = aperta == null ? null : lista(aperta);
        if (l == null) { aperta = null; elenco(); } else voci(l);
    }

    private void elenco() {
        col.addView(Ui.text(this, "Checklist", 16, Ui.TESTO, true));
        JSONArray ls = Sync.arr(Sync.checklist(this), "lists");
        if (ls.length() == 0) {
            col.addView(Ui.text(this, "Nessuna checklist ancora.\n\nApri l'app Anestesia sul telefono: le checklist delle emergenze arrivano qui da sole.",
                    14, Ui.TENUE, false), Ui.wide(this, 10));
            return;
        }
        for (int i = 0; i < ls.length(); i++) {
            JSONObject x = ls.optJSONObject(i);
            if (x == null) continue;
            JSONArray v = Sync.arr(x, "v");
            int n = 0;
            for (int k = 0; k < v.length(); k++) if (v.optBoolean(k)) n++;
            int tot = Sync.arr(x, "items").length();
            final String id = x.optString("id");
            String lab = x.optString("t") + (n > 0 ? "  " + n + "/" + tot : "");
            col.addView(Ui.button(this, lab, n == tot && tot > 0 ? Ui.VERDE : Ui.TEAL, Ui.TESTO, b -> {
                aperta = id; fatte.clear(); build(); sv.scrollTo(0, 0);
            }), Ui.wide(this, 6));
        }
    }

    private void voci(JSONObject l) {
        col.addView(Ui.text(this, l.optString("t"), 15, 0xFF80DEEA, true));
        col.addView(Ui.button(this, "Voce", Ui.BLU, Ui.TESTO, b -> ascolta()), Ui.wide(this, 6));
        JSONArray it = Sync.arr(l, "items"), v = Sync.arr(l, "v");
        for (int i = 0; i < it.length(); i++) {
            final int idx = i;
            boolean on = v.optBoolean(i);
            TextView t = Ui.text(this, (on ? "✓  " : (i + 1) + ".  ") + it.optString(i), 13, on ? Ui.TENUE : Ui.TESTO, !on);
            t.setGravity(Gravity.START);
            t.setBackground(Ui.round(on ? 0xFF1B3B22 : 0xFF1C2427, Ui.dp(this, 10)));
            t.setPadding(Ui.dp(this, 9), Ui.dp(this, 7), Ui.dp(this, 9), Ui.dp(this, 7));
            t.setOnClickListener(x -> imposta(idx, !on));
            col.addView(t, Ui.wide(this, 5));
        }
        col.addView(Ui.button(this, "Azzera", Ui.GRIGIO, Ui.TESTO, b -> {
            JSONArray vv = Sync.arr(lista(aperta), "v");
            for (int i = 0; i < vv.length(); i++) if (vv.optBoolean(i)) imposta(i, false);
        }), Ui.wide(this, 12));
    }

    /** Spunta o toglie una voce: aggiorna subito qui e manda la modifica al telefono. */
    private void imposta(int i, boolean on) {
        try {
            JSONObject all = Sync.checklist(this);
            JSONObject l = null;
            JSONArray ls = Sync.arr(all, "lists");
            for (int k = 0; k < ls.length(); k++) if (aperta.equals(ls.optJSONObject(k).optString("id"))) l = ls.optJSONObject(k);
            if (l == null) return;
            JSONArray v = l.optJSONArray("v");
            if (v == null) { v = new JSONArray(); l.put("v", v); }
            v.put(i, on);
            Rcp.prefs(this).edit().putString("checklist", all.toString()).apply();
            if (on) { fatte.add(i); vibra(); } else fatte.remove(Integer.valueOf(i));
            Sync.sendCheck(this, aperta, i, on);
        } catch (Exception ignored) { }
        build();
    }

    private void vibra() {
        try {
            Vibrator vb = (Vibrator) getSystemService(VIBRATOR_SERVICE);
            if (vb != null) vb.vibrate(VibrationEffect.createOneShot(60, VibrationEffect.DEFAULT_AMPLITUDE));
        } catch (Exception ignored) { }
    }

    private void ascolta() {
        try {
            Intent i = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                    .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                    .putExtra(RecognizerIntent.EXTRA_LANGUAGE, "it-IT")
                    .putExtra(RecognizerIntent.EXTRA_PROMPT, "«Fatto», «numero 3», «annulla»");
            startActivityForResult(i, RQ_VOCE);
        } catch (Exception e) { Toast.makeText(this, "Riconoscimento vocale non disponibile sull'orologio", Toast.LENGTH_LONG).show(); }
    }

    @Override
    protected void onActivityResult(int rq, int res, Intent data) {
        super.onActivityResult(rq, res, data);
        if (rq != RQ_VOCE || res != RESULT_OK || data == null) return;
        ArrayList<String> r = data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS);
        if (r == null || r.isEmpty() || aperta == null) return;
        comando(r.get(0).toLowerCase(Locale.ITALIAN));
    }

    private static final String[] NUM = {"", "uno", "due", "tre", "quattro", "cinque", "sei", "sette", "otto", "nove", "dieci", "undici", "dodici"};

    private void comando(String t) {
        JSONObject l = lista(aperta);
        if (l == null) return;
        JSONArray it = Sync.arr(l, "items"), v = Sync.arr(l, "v");
        if (t.matches(".*\\b(annulla|togli|indietro)\\b.*")) {
            if (!fatte.isEmpty()) imposta(fatte.get(fatte.size() - 1), false);
            return;
        }
        int n = 0;
        java.util.regex.Matcher m = java.util.regex.Pattern.compile("\\b(\\d{1,2})\\b").matcher(t);
        if (m.find()) n = Integer.parseInt(m.group(1));
        else for (String w : t.split("\\s+")) for (int k = 1; k < NUM.length; k++) if (NUM[k].equals(w)) n = k;
        if (n >= 1 && n <= it.length()) { imposta(n - 1, true); return; }
        if (t.matches(".*\\b(fatto|fatta|ok|okay|sì|si|avanti|prossim[oa]|spunta|eseguito)\\b.*")) {
            for (int i = 0; i < it.length(); i++) if (!v.optBoolean(i)) { imposta(i, true); return; }
            return;
        }
        Toast.makeText(this, "Non ho capito: «" + t + "»", Toast.LENGTH_SHORT).show();
    }
}
