package it.corica.anestesia.wear;

import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageInstaller;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.widget.Toast;

import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;

/**
 * Aggiornamento automatico dell'app dell'orologio da folio-releases (come l'app del telefono).
 * Installa con PackageInstaller: l'orologio chiede solo una conferma.
 */
final class Update {
    static final String BASE = "https://raw.githubusercontent.com/giacomocorica-sys/folio-releases/main/";
    private static final Handler UI = new Handler(Looper.getMainLooper());

    /** Stato visibile nella schermata principale. */
    static volatile String stato = "";
    static volatile JSONObject disponibile = null;
    static volatile boolean occupato = false;

    interface Cb { void done(); }

    /** Con la chiave privata ricevuta dal telefono scarica dall'archivio privato, altrimenti dall'indirizzo pubblico. */
    static HttpURLConnection open(Context c, String path) throws Exception {
        String t = Rcp.prefs(c).getString("dist", "");
        HttpURLConnection h;
        if (!t.isEmpty()) {
            h = (HttpURLConnection) new URL("https://api.github.com/repos/giacomocorica-sys/app-studio/contents/" + path + "?ref=anestesia-dist&t=" + System.currentTimeMillis()).openConnection();
            h.setRequestProperty("Authorization", "Bearer " + t);
            h.setRequestProperty("Accept", "application/vnd.github.raw");
        } else h = (HttpURLConnection) new URL(BASE + path + "?t=" + System.currentTimeMillis()).openConnection();
        h.setUseCaches(false);
        return h;
    }

    static long myCode(Context c) {
        try { return c.getPackageManager().getPackageInfo(c.getPackageName(), 0).getLongVersionCode(); } catch (Exception e) { return 0; }
    }

    static String myName(Context c) {
        try { return c.getPackageManager().getPackageInfo(c.getPackageName(), 0).versionName; } catch (Exception e) { return ""; }
    }

    /** quiet = controllo automatico (al massimo ogni 6 ore). */
    static void check(Context ctx, boolean quiet, Cb cb) {
        Context c = ctx.getApplicationContext();
        if (occupato) return;
        if (quiet && System.currentTimeMillis() - Rcp.prefs(c).getLong("updCheck", 0) < 6 * 3600_000L) { if (cb != null) cb.done(); return; }
        occupato = true;
        if (!quiet) stato = "Controllo…";
        new Thread(() -> {
            try {
                HttpURLConnection h = open(c, "anestesia-orologio.json");
                h.setConnectTimeout(15000); h.setReadTimeout(20000); h.setUseCaches(false);
                if (h.getResponseCode() != 200) throw new Exception();
                JSONObject j = new JSONObject(new String(readAll(h.getInputStream()), StandardCharsets.UTF_8));
                h.disconnect();
                Rcp.prefs(c).edit().putLong("updCheck", System.currentTimeMillis()).apply();
                if (j.optLong("build") > myCode(c)) {
                    disponibile = j;
                    stato = "Nuova versione " + j.optString("version") + " disponibile";
                } else {
                    disponibile = null;
                    stato = quiet ? "" : "Hai già l'ultima versione (" + myName(c) + ")";
                }
            } catch (Exception e) {
                if (!quiet) stato = "Nessuna connessione: riprova col telefono vicino o in Wi-Fi";
            }
            occupato = false;
            if (cb != null) UI.post(cb::done);
        }).start();
    }

    static boolean permesso(Context c) { return c.getPackageManager().canRequestPackageInstalls(); }

    /** Apre l'impostazione «Installa app sconosciute» per questa app, se l'orologio la offre. */
    static boolean apriPermesso(Context c) {
        try {
            c.startActivity(new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + c.getPackageName()))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            return true;
        } catch (Exception e) { return false; }
    }

    static void install(Context ctx, Cb cb) {
        Context c = ctx.getApplicationContext();
        JSONObject j = disponibile;
        if (j == null || occupato) return;
        occupato = true;
        stato = "Scarico… 0%";
        new Thread(() -> {
            try {
                File f = new File(c.getCacheDir(), "orologio.apk");
                HttpURLConnection h = open(c, j.optString("apk", "Anestesia-Orologio.apk"));
                h.setConnectTimeout(15000); h.setReadTimeout(60000);
                int len = h.getContentLength();
                try (InputStream in = h.getInputStream(); FileOutputStream o = new FileOutputStream(f)) {
                    byte[] b = new byte[65536]; int n; long tot = 0;
                    while ((n = in.read(b)) > 0) {
                        o.write(b, 0, n); tot += n;
                        if (len > 0) stato = "Scarico… " + (tot * 100 / len) + "%";
                    }
                }
                h.disconnect();
                stato = "Installo…";
                PackageInstaller pi = c.getPackageManager().getPackageInstaller();
                PackageInstaller.SessionParams sp = new PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL);
                sp.setAppPackageName(c.getPackageName());
                sp.setSize(f.length());
                int id = pi.createSession(sp);
                try (PackageInstaller.Session s = pi.openSession(id)) {
                    try (InputStream in = new FileInputStream(f); OutputStream out = s.openWrite("app.apk", 0, f.length())) {
                        byte[] b = new byte[65536]; int n;
                        while ((n = in.read(b)) > 0) out.write(b, 0, n);
                        s.fsync(out);
                    }
                    PendingIntent done = PendingIntent.getBroadcast(c, id, new Intent(c, Esito.class),
                            PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_MUTABLE);
                    s.commit(done.getIntentSender());
                }
                stato = "Conferma sull'orologio…";
            } catch (Exception e) {
                stato = "Aggiornamento non riuscito: " + e.getClass().getSimpleName();
            }
            occupato = false;
            if (cb != null) UI.post(cb::done);
        }).start();
    }

    /** Esito dell'installazione: chiede la conferma all'utente o riporta l'errore. */
    public static class Esito extends BroadcastReceiver {
        @Override
        public void onReceive(Context c, Intent i) {
            int st = i.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE);
            if (st == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                Intent confirm = i.getParcelableExtra(Intent.EXTRA_INTENT);
                if (confirm != null) {
                    confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                    try { c.startActivity(confirm); stato = "Conferma l'installazione"; }
                    catch (Exception e) { stato = "L'orologio non mostra la conferma: usa l'installazione via ADB"; }
                }
            } else if (st == PackageInstaller.STATUS_SUCCESS) {
                stato = "Aggiornato";
                disponibile = null;
            } else {
                String m = i.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE);
                stato = "Installazione rifiutata" + (m == null ? "" : ": " + m);
                Toast.makeText(c, stato, Toast.LENGTH_LONG).show();
            }
        }
    }

    private static byte[] readAll(InputStream in) throws Exception {
        ByteArrayOutputStream bo = new ByteArrayOutputStream();
        byte[] b = new byte[16384]; int n;
        while ((n = in.read(b)) > 0) bo.write(b, 0, n);
        in.close();
        return bo.toByteArray();
    }
}
