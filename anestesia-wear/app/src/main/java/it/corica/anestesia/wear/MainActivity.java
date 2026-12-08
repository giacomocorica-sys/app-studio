package it.corica.anestesia.wear;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.View;
import android.view.WindowManager;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import org.json.JSONArray;
import org.json.JSONObject;

/** Schermata principale: cronometro dell'arresto con i pulsanti degli eventi. */
public class MainActivity extends Activity {
    private final Handler h = new Handler(Looper.getMainLooper());
    private ScrollView sv;
    private LinearLayout idle, run;
    private TextView tStato, tTot, tRitmo, tRitmoL, tAdr, tAdrL, tBanner, tConta, tHint, tLog, bRosc, bFine, tUltimo, tPaz;
    private LinearLayout cRitmo, cAdr;
    private boolean fineArmed = false;
    private boolean wasOn = false;
    private Boolean roscUi = null;
    private TextView bUpd, tUpd;
    private String updUi = null;

    private final Runnable loop = new Runnable() {
        @Override public void run() { render(); h.postDelayed(this, 250); }
    };

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        FrameLayout root = new FrameLayout(this);
        root.setBackgroundColor(0xFF000000);
        LinearLayout col = Ui.column(this);
        sv = Ui.scroller(this, col);
        root.addView(sv);
        setContentView(root);
        buildIdle(col);
        buildRun(col);
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED)
            requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, 1);
        Sync.refreshPaziente(this, null);
    }

    private void buildIdle(LinearLayout col) {
        idle = Ui.column(this);
        idle.addView(Ui.text(this, "Arresto cardiaco", 15, Ui.TENUE, true));
        TextView start = Ui.text(this, "AVVIA\nRCP", 22, 0xFFFFFFFF, true);
        start.setBackground(new android.graphics.drawable.RippleDrawable(
                android.content.res.ColorStateList.valueOf(0x55FFFFFF), oval(Ui.ROSSO), null));
        start.setClickable(true);
        start.setOnClickListener(v -> { tap(); Rcp.start(this); sv.scrollTo(0, 0); render(); });
        int d = Ui.dp(this, 118);
        LinearLayout.LayoutParams sp = new LinearLayout.LayoutParams(d, d);
        sp.topMargin = Ui.dp(this, 8);
        idle.addView(start, sp);
        idle.addView(Ui.button(this, "Dosi d'emergenza", Ui.TEAL, Ui.TESTO,
                v -> startActivity(new Intent(this, DosiActivity.class))), Ui.wide(this, 12));
        idle.addView(Ui.button(this, "Checklist", Ui.TEAL, Ui.TESTO,
                v -> startActivity(new Intent(this, ChecklistActivity.class))), Ui.wide(this, 6));
        idle.addView(Ui.button(this, "Registri", Ui.GRIGIO, Ui.TESTO,
                v -> startActivity(new Intent(this, RegistriActivity.class))), Ui.wide(this, 6));
        tUltimo = Ui.text(this, "", 13, Ui.TENUE, false);
        idle.addView(tUltimo, Ui.wide(this, 10));
        tPaz = Ui.text(this, "", 13, Ui.TENUE, false);
        idle.addView(tPaz, Ui.wide(this, 6));
        bUpd = Ui.button(this, "Aggiornamenti", Ui.GRIGIO, Ui.TESTO, v -> {
            if (Update.disponibile != null) Update.install(this, this::render);
            else Update.check(this, false, this::render);
        });
        idle.addView(bUpd, Ui.wide(this, 6));
        tUpd = Ui.text(this, "", 12, Ui.GIALLO, false);
        idle.addView(tUpd, Ui.wide(this, 4));
        idle.addView(Ui.text(this, "Vibrazioni: controllo del ritmo ogni 2 min = 3 lunghe; adrenalina dopo 3 min = 4 brevi.",
                12, Ui.TENUE, false), Ui.wide(this, 10));
        col.addView(idle, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT));
    }

    private static android.graphics.drawable.GradientDrawable oval(int color) {
        android.graphics.drawable.GradientDrawable g = new android.graphics.drawable.GradientDrawable();
        g.setShape(android.graphics.drawable.GradientDrawable.OVAL);
        g.setColor(color);
        return g;
    }

    private LinearLayout chip(String label, TextView[] out) {
        LinearLayout c = Ui.column(this);
        c.setBackground(Ui.round(Ui.GRIGIO, Ui.dp(this, 14)));
        c.setPadding(0, Ui.dp(this, 4), 0, Ui.dp(this, 5));
        TextView l = Ui.text(this, label, 11, Ui.TENUE, false);
        TextView v = Ui.text(this, "–", 21, Ui.TESTO, true);
        c.addView(l);
        c.addView(v);
        out[0] = l; out[1] = v;
        return c;
    }

    private void buildRun(LinearLayout col) {
        run = Ui.column(this);
        tStato = Ui.text(this, "ARRESTO", 12, Ui.TENUE, true);
        run.addView(tStato);
        tTot = Ui.text(this, "00:00", 46, Ui.TESTO, true);
        tTot.setIncludeFontPadding(false);
        run.addView(tTot);
        TextView[] a = new TextView[2], b2 = new TextView[2];
        cRitmo = chip("Ritmo tra", a);
        tRitmoL = a[0]; tRitmo = a[1];
        cAdr = chip("Ultima adren.", b2);
        tAdrL = b2[0]; tAdr = b2[1];
        run.addView(Ui.row(this, cRitmo, cAdr), Ui.wide(this, 4));
        tBanner = Ui.text(this, "", 15, 0xFFFFFFFF, true);
        tBanner.setBackground(Ui.round(Ui.ROSSO, Ui.dp(this, 12)));
        tBanner.setPadding(Ui.dp(this, 6), Ui.dp(this, 6), Ui.dp(this, 6), Ui.dp(this, 6));
        tBanner.setVisibility(View.GONE);
        tBanner.setOnClickListener(v -> RcpService.alertAt = 0);
        run.addView(tBanner, Ui.wide(this, 6));
        tConta = Ui.text(this, "", 13, Ui.TENUE, false);
        run.addView(tConta, Ui.wide(this, 4));
        tHint = Ui.text(this, "", 13, Ui.GIALLO, true);
        tHint.setVisibility(View.GONE);
        run.addView(tHint, Ui.wide(this, 2));

        run.addView(Ui.row(this,
                Ui.button(this, "Adrenalina", Ui.ROSSO, Ui.TESTO, v -> ev(Rcp.ADRENALINA)),
                Ui.button(this, "Shock", Ui.GIALLO, 0xFF111111, v -> ev(Rcp.SHOCK))), Ui.wide(this, 8));
        run.addView(Ui.row(this,
                Ui.button(this, "Ritmo", Ui.TEAL, Ui.TESTO, v -> ev(Rcp.RITMO)),
                Ui.button(this, "Amiodar.", Ui.VIOLA, Ui.TESTO, v -> ev(Rcp.get(this).nextAmio()))), Ui.wide(this, 6));
        bRosc = Ui.button(this, "ROSC", Ui.VERDE, Ui.TESTO, v -> {
            ev(Rcp.get(this).inRosc() ? Rcp.RIPRESA : Rcp.ROSC);
        });
        run.addView(Ui.row(this, bRosc,
                Ui.button(this, "Via aerea", Ui.BLU, Ui.TESTO, v -> ev(Rcp.VIA_AEREA))), Ui.wide(this, 6));
        run.addView(Ui.button(this, "Annulla l'ultimo", Ui.GRIGIO, Ui.TESTO, v -> {
            String n = Rcp.undo(this);
            tap();
            Toast.makeText(this, n == null ? "Niente da annullare" : "Annullato: " + n, Toast.LENGTH_SHORT).show();
            render();
        }), Ui.wide(this, 6));
        run.addView(Ui.button(this, "Dosi d'emergenza", Ui.TEAL, Ui.TESTO,
                v -> startActivity(new Intent(this, DosiActivity.class))), Ui.wide(this, 6));
        bFine = Ui.button(this, "Termina RCP", 0xFF212121, Ui.TESTO, v -> fine());
        run.addView(bFine, Ui.wide(this, 6));
        tLog = Ui.text(this, "", 12, Ui.TENUE, false);
        tLog.setGravity(android.view.Gravity.START);
        run.addView(tLog, Ui.wide(this, 10));
        col.addView(run, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT));
    }

    private void tap() { RcpService.vibrate(this, RcpService.VIB_TOCCO); }

    private void ev(String n) {
        tap();
        Rcp.add(this, n);
        render();
    }

    private void fine() {
        if (!fineArmed) {
            fineArmed = true;
            bFine.setText("Tocca ancora per terminare");
            tap();
            h.postDelayed(() -> { fineArmed = false; bFine.setText("Termina RCP"); }, 4000);
            return;
        }
        fineArmed = false;
        bFine.setText("Termina RCP");
        tap();
        JSONObject j = Rcp.stop(this);
        if (j != null) Toast.makeText(this, "Registro salvato e inviato al telefono", Toast.LENGTH_LONG).show();
        sv.scrollTo(0, 0);
        render();
    }

    private void render() {
        Rcp r = Rcp.get(this);
        boolean on = r.on;
        idle.setVisibility(on ? View.GONE : View.VISIBLE);
        run.setVisibility(on ? View.VISIBLE : View.GONE);
        if (on != wasOn) {
            wasOn = on;
            if (on) getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
            else getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        }
        if (!on) { renderIdle(); return; }

        long now = System.currentTimeMillis();
        boolean rosc = r.inRosc();
        tStato.setText(rosc ? "ROSC · PROMEMORIA IN PAUSA" : "ARRESTO CARDIACO");
        tStato.setTextColor(rosc ? 0xFF81C784 : Ui.TENUE);
        tTot.setText(Rcp.mmss(now - r.t0));

        long cs = r.cycleStart(), el = now - cs;
        if (rosc) {
            tRitmo.setText("–");
            cRitmo.setBackground(Ui.round(Ui.GRIGIO, Ui.dp(this, 14)));
        } else {
            boolean due = el >= Rcp.CICLO && (el % Rcp.CICLO) < 15_000;
            tRitmo.setText(due ? "ORA" : Rcp.mmss(Rcp.CICLO - (el % Rcp.CICLO)));
            cRitmo.setBackground(Ui.round(due ? Ui.ROSSO : Ui.GRIGIO, Ui.dp(this, 14)));
        }
        Rcp.Ev ad = r.lastAdr();
        if (ad == null) {
            tAdr.setText("–");
            cAdr.setBackground(Ui.round(Ui.GRIGIO, Ui.dp(this, 14)));
        } else {
            long d = now - ad.t;
            tAdr.setText(Rcp.mmss(d));
            cAdr.setBackground(Ui.round(d >= Rcp.ADR && !rosc ? Ui.ROSSO : Ui.GRIGIO, Ui.dp(this, 14)));
        }

        String al = RcpService.alert;
        boolean showAl = al != null && now - RcpService.alertAt < 12_000 && !rosc;
        tBanner.setVisibility(showAl ? View.VISIBLE : View.GONE);
        if (showAl) tBanner.setText(al);

        int sh = r.count(Rcp.SHOCK), adr = r.count("Adrenalina"), am = r.count("Amiodarone");
        tConta.setText("Shock " + sh + " · Adrenalina " + adr + (am > 0 ? " · Amiodarone " + am : ""));
        String hint = null;
        if (sh >= 3 && am == 0) hint = "Amiodarone 300 mg indicato";
        else if (sh >= 5 && am == 1) hint = "Amiodarone 150 mg indicato";
        tHint.setVisibility(hint == null ? View.GONE : View.VISIBLE);
        if (hint != null) tHint.setText(hint);

        if (roscUi == null || roscUi != rosc) {
        roscUi = rosc;
        bRosc.setText(rosc ? "Riprendi RCP" : "ROSC");
        bRosc.setBackground(new android.graphics.drawable.RippleDrawable(
                android.content.res.ColorStateList.valueOf(0x55FFFFFF),
                Ui.round(rosc ? Ui.ROSSO : Ui.VERDE, Ui.dp(this, 26)), null));
        }

        StringBuilder sb = new StringBuilder();
        for (int i = r.ev.size() - 1, k = 0; i >= 0 && k < 6; i--, k++) {
            Rcp.Ev e = r.ev.get(i);
            sb.append(Rcp.mmss(e.t - r.t0)).append("  ").append(e.n).append('\n');
        }
        tLog.setText(sb.toString().trim());
    }

    private void renderIdle() {
        JSONArray a = Rcp.archive(this);
        JSONObject last = a.length() > 0 ? a.optJSONObject(0) : null;
        if (last == null) tUltimo.setText("");
        else {
            String st = last.optString("stato");
            tUltimo.setText("Ultimo: " + Rcp.data(last.optLong("t0")) + " · "
                    + ("ricevuto".equals(st) ? "ricevuto dal telefono ✓" : "inviato".equals(st) ? "in arrivo al telefono" : "da inviare"));
        }
        tPaz.setText(Sync.pazienteBreve(this));
        String u = (Update.disponibile != null ? "1" : "0") + Update.stato;
        if (!u.equals(updUi)) {
            updUi = u;
            bUpd.setText(Update.disponibile != null ? "Installa aggiornamento" : "Aggiornamenti · v" + Update.myName(this));
            bUpd.setBackground(Ui.round(Update.disponibile != null ? Ui.VERDE : Ui.GRIGIO, Ui.dp(this, 26)));
            tUpd.setText(Update.stato);
            tUpd.setVisibility(Update.stato.isEmpty() ? View.GONE : View.VISIBLE);
        }
    }

    @Override
    protected void onResume() {
        super.onResume();
        h.post(loop);
        sv.requestFocus();
        // Controllo silenzioso degli aggiornamenti, mai durante un arresto.
        if (!Rcp.get(this).on) Update.check(this, true, null);
    }

    @Override
    protected void onPause() {
        h.removeCallbacks(loop);
        super.onPause();
    }
}
