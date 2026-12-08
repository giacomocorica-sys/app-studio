package it.corica.anestesia.wear;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import android.view.Gravity;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import org.json.JSONArray;
import org.json.JSONObject;

/** Registri degli arresti salvati sull'orologio (gli ultimi 30) e reinvio al telefono. */
public class RegistriActivity extends Activity {
    private ScrollView sv;
    private LinearLayout col;
    private long t0;
    private boolean delArmed = false;

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        t0 = getIntent().getLongExtra("t0", 0);
        col = Ui.column(this);
        sv = Ui.scroller(this, col);
        sv.setBackgroundColor(0xFF000000);
        setContentView(sv);
    }

    @Override
    protected void onResume() {
        super.onResume();
        if (t0 == 0) list(); else detail();
        sv.requestFocus();
    }

    private static String stato(String s) {
        return "ricevuto".equals(s) ? "ricevuto ✓" : "inviato".equals(s) ? "in arrivo" : "da inviare";
    }

    private void list() {
        col.removeAllViews();
        col.addView(Ui.text(this, "Registri", 16, Ui.TESTO, true));
        JSONArray a = Rcp.archive(this);
        if (a.length() == 0) {
            col.addView(Ui.text(this, "Nessun registro ancora: compaiono qui quando termini un cronometro.", 13, Ui.TENUE, false), Ui.wide(this, 10));
            return;
        }
        for (int i = 0; i < a.length(); i++) {
            JSONObject o = a.optJSONObject(i);
            if (o == null) continue;
            Rcp r = Rcp.from(o);
            long t = r.t0;
            TextView btn = Ui.button(this, Rcp.data(t) + "\n" + r.riepilogo() + "\n" + stato(o.optString("stato")),
                    Ui.GRIGIO, Ui.TESTO, v -> startActivity(new Intent(this, RegistriActivity.class).putExtra("t0", t)));
            btn.setTextSize(13);
            col.addView(btn, Ui.wide(this, 6));
        }
    }

    private void detail() {
        col.removeAllViews();
        JSONObject o = null;
        JSONArray a = Rcp.archive(this);
        for (int i = 0; i < a.length(); i++) if (a.optJSONObject(i) != null && a.optJSONObject(i).optLong("t0") == t0) o = a.optJSONObject(i);
        if (o == null) { finish(); return; }
        Rcp r = Rcp.from(o);
        col.addView(Ui.text(this, Rcp.data(t0), 16, Ui.TESTO, true));
        col.addView(Ui.text(this, r.riepilogo(), 13, Ui.GIALLO, true), Ui.wide(this, 2));
        col.addView(Ui.text(this, "Telefono: " + stato(o.optString("stato")), 12, Ui.TENUE, false), Ui.wide(this, 2));
        StringBuilder sb = new StringBuilder();
        for (Rcp.Ev e : r.ev) sb.append(Rcp.mmss(e.t - r.t0)).append("  (").append(Rcp.ora(e.t)).append(")\n").append(e.n).append("\n\n");
        TextView t = Ui.text(this, sb.toString().trim(), 13, Ui.TESTO, false);
        t.setGravity(Gravity.START);
        col.addView(t, Ui.wide(this, 8));
        final JSONObject j = o;
        col.addView(Ui.button(this, "Invia al telefono", Ui.TEAL, Ui.TESTO, v -> {
            Sync.sendLog(this, j);
            Sync.phoneConnected(this, ok -> runOnUiThread(() -> Toast.makeText(this,
                    ok ? "Inviato" : "Telefono non raggiungibile: parte appena si ricollega", Toast.LENGTH_LONG).show()));
        }), Ui.wide(this, 12));
        TextView del = Ui.button(this, "Elimina", 0xFF212121, Ui.TESTO, null);
        del.setOnClickListener(v -> {
            if (!delArmed) { delArmed = true; del.setText("Tocca ancora per eliminare"); return; }
            Rcp.remove(this, t0);
            finish();
        });
        col.addView(del, Ui.wide(this, 6));
    }
}
