package it.corica.anestesia.wear;

import android.app.Activity;
import android.os.Bundle;
import android.view.Gravity;
import android.view.View;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import org.json.JSONArray;
import org.json.JSONObject;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/** Dosi d'emergenza calcolate dal telefono sul paziente impostato lì. */
public class DosiActivity extends Activity {
    private static final List<String> ORDINE = Arrays.asList(
            "Arresto cardiaco", "Anafilassi", "Ipertermia maligna", "Tossicità da anestetici locali", "Iperkaliemia grave");

    private ScrollView sv;
    private LinearLayout col;

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        col = Ui.column(this);
        sv = Ui.scroller(this, col);
        sv.setBackgroundColor(0xFF000000);
        setContentView(sv);
        build();
        Sync.refreshPaziente(this, () -> runOnUiThread(this::build));
    }

    @Override
    protected void onResume() { super.onResume(); sv.requestFocus(); }

    private void build() {
        col.removeAllViews();
        col.addView(Ui.text(this, "Dosi d'emergenza", 16, Ui.TESTO, true));
        JSONObject p = Sync.paziente(this);
        if (p == null) {
            col.addView(Ui.text(this, "Nessun paziente ancora.\n\nApri l'app Anestesia sul telefono e inserisci sesso, altezza e peso: le dosi arrivano qui da sole.",
                    14, Ui.TENUE, false), Ui.wide(this, 10));
            return;
        }
        col.addView(Ui.text(this, Sync.pazienteBreve(this).replace("Paziente: ", ""), 14, Ui.GIALLO, true), Ui.wide(this, 4));

        // Pesi: TBW, IBW, LBW, ABW
        JSONArray ws = Sync.arr(p, "ws");
        List<View> cells = new ArrayList<>();
        for (int i = 0; i < ws.length(); i++) {
            JSONObject w = ws.optJSONObject(i);
            if (w == null) continue;
            LinearLayout c = Ui.column(this);
            c.setBackground(Ui.round(Ui.GRIGIO, Ui.dp(this, 10)));
            c.setPadding(0, Ui.dp(this, 3), 0, Ui.dp(this, 3));
            c.addView(Ui.text(this, w.optString("v"), 16, Ui.TESTO, true));
            String l = w.optString("l");
            c.addView(Ui.text(this, l.contains(" ·") ? l.substring(0, l.indexOf(" ·")) : l, 10, Ui.TENUE, false));
            cells.add(c);
        }
        for (int i = 0; i < cells.size(); i += 2) {
            View a = cells.get(i), c2 = i + 1 < cells.size() ? cells.get(i + 1) : new View(this);
            col.addView(Ui.row(this, a, c2), Ui.wide(this, 5));
        }
        long ts = p.optLong("ts");
        if (ts > 0) col.addView(Ui.text(this, "Dal telefono: " + Rcp.data(ts), 11, Ui.TENUE, false), Ui.wide(this, 5));

        // Sezioni, nell'ordine più utile al letto del paziente
        List<JSONObject> em = new ArrayList<>();
        JSONArray ea = Sync.arr(p, "em");
        for (int i = 0; i < ea.length(); i++) if (ea.optJSONObject(i) != null) em.add(ea.optJSONObject(i));
        em.sort((x, y) -> rank(x.optString("t")) - rank(y.optString("t")));

        List<String> titoli = new ArrayList<>();
        List<View> heads = new ArrayList<>();
        LinearLayout idx = Ui.column(this);
        col.addView(idx, Ui.wide(this, 8));

        for (JSONObject e : em) {
            TextView hd = header(e.optString("t"));
            titoli.add(e.optString("t"));
            heads.add(hd);
            JSONArray l = Sync.arr(e, "l");
            for (int i = 0; i < l.length(); i++) col.addView(item(l.optString(i)), Ui.wide(this, 4));
        }

        // Farmaci per gruppo (induzione, miorilassanti, vasoattivi…)
        JSONArray dr = Sync.arr(p, "dr");
        String g = null;
        for (int i = 0; i < dr.length(); i++) {
            JSONObject d = dr.optJSONObject(i);
            if (d == null) continue;
            if (!d.optString("g").equals(g)) {
                g = d.optString("g");
                titoli.add(g);
                heads.add(header(g));
            }
            LinearLayout box = Ui.column(this);
            box.setBackground(Ui.round(0xFF1C2427, Ui.dp(this, 10)));
            box.setPadding(Ui.dp(this, 8), Ui.dp(this, 5), Ui.dp(this, 8), Ui.dp(this, 5));
            TextView n = Ui.text(this, d.optString("n"), 14, Ui.TESTO, true);
            n.setGravity(Gravity.START);
            box.addView(n, Ui.wide(this, 0));
            TextView v = Ui.text(this, d.optString("d") + "  =  " + d.optString("ml"), 15, Ui.GIALLO, true);
            v.setGravity(Gravity.START);
            box.addView(v, Ui.wide(this, 0));
            if (!d.optString("c").isEmpty()) {
                TextView c = Ui.text(this, d.optString("c"), 11, Ui.TENUE, false);
                c.setGravity(Gravity.START);
                box.addView(c, Ui.wide(this, 0));
            }
            col.addView(box, Ui.wide(this, 5));
        }
        col.addView(Ui.text(this, "Segui sempre gli algoritmi locali. Dosi dai protocolli impostati nell'app del telefono.",
                11, Ui.TENUE, false), Ui.wide(this, 12));

        // Indice in alto: tocca per saltare alla sezione
        for (int i = 0; i < titoli.size(); i++) {
            final View target = heads.get(i);
            idx.addView(Ui.button(this, corto(titoli.get(i)), Ui.TEAL, Ui.TESTO,
                    v -> sv.smoothScrollTo(0, Math.max(0, target.getTop() - Ui.dp(this, 20)))), Ui.wide(this, 4));
        }
    }

    private static int rank(String t) { int i = ORDINE.indexOf(t); return i < 0 ? 99 : i; }

    private static String corto(String t) {
        switch (t) {
            case "Tossicità da anestetici locali": return "Tossicità AL (LAST)";
            case "Iperkaliemia grave": return "Iperkaliemia";
            default: return t;
        }
    }

    private TextView header(String t) {
        TextView h = Ui.text(this, t, 15, 0xFF80DEEA, true);
        col.addView(h, Ui.wide(this, 14));
        return h;
    }

    private TextView item(String s) {
        TextView t = Ui.text(this, "• " + s, 13, Ui.TESTO, false);
        t.setGravity(Gravity.START);
        return t;
    }
}
