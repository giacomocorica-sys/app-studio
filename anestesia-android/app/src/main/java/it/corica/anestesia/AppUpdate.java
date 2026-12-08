package it.corica.anestesia;

import android.app.AlertDialog;
import android.app.ProgressDialog;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.widget.Toast;

import androidx.core.content.FileProvider;

import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;

/** Controlla se c'è una nuova versione dell'app (APK) e la installa. */
@SuppressWarnings("deprecation")
final class AppUpdate {
    private static final String BASE = "https://raw.githubusercontent.com/giacomocorica-sys/folio-releases/main/";
    private final MainActivity a;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final SharedPreferences p;

    AppUpdate(MainActivity a) { this.a = a; p = a.getSharedPreferences("anest_update", 0); }

    static long myCode(MainActivity a) {
        try { return a.getPackageManager().getPackageInfo(a.getPackageName(), 0).versionCode; } catch (Exception e) { return 0; }
    }

    static String myName(MainActivity a) {
        try { return a.getPackageManager().getPackageInfo(a.getPackageName(), 0).versionName; } catch (Exception e) { return ""; }
    }

    /** quiet = controllo automatico all'avvio (al massimo ogni 6 ore, nessun messaggio se è tutto aggiornato). */
    void check(boolean quiet) {
        if (quiet && System.currentTimeMillis() - p.getLong("apkCheck", 0) < 6 * 3600_000L) return;
        new Thread(() -> {
            try {
                HttpURLConnection c = (HttpURLConnection) new URL(BASE + "anestesia.json?t=" + System.currentTimeMillis()).openConnection();
                c.setConnectTimeout(10000);
                c.setReadTimeout(15000);
                if (c.getResponseCode() != 200) throw new Exception();
                JSONObject j = new JSONObject(read(c.getInputStream()));
                c.disconnect();
                p.edit().putLong("apkCheck", System.currentTimeMillis()).apply();
                long build = j.optLong("build");
                if (build > myCode(a)) {
                    String ver = j.optString("version"), notes = j.optString("notes"), apk = j.optString("apk", "Anestesia.apk");
                    if (quiet && p.getLong("skip", 0) == build) return;
                    ui.post(() -> new AlertDialog.Builder(a)
                            .setTitle("Aggiornamento disponibile")
                            .setMessage("Anestesia " + ver + (notes.isEmpty() ? "" : "\n\n" + notes)
                                    + "\n\nDosi e protocolli salvati restano.")
                            .setPositiveButton("Installa", (d, w) -> download(apk))
                            .setNegativeButton("Più tardi", (d, w) -> p.edit().putLong("skip", build).apply())
                            .show());
                } else if (!quiet) {
                    toast("Hai già l'ultima versione (" + myName(a) + ")");
                }
            } catch (Exception e) {
                if (!quiet) toast("Non riesco a controllare gli aggiornamenti: serve internet");
            }
        }).start();
    }

    private void download(String apk) {
        if (Build.VERSION.SDK_INT >= 26 && !a.getPackageManager().canRequestPackageInstalls()) {
            new AlertDialog.Builder(a)
                    .setTitle("Un permesso, una volta sola")
                    .setMessage("Per aggiornarsi da sola, l'app Anestesia deve poter installare app. Attiva «Consenti da questa fonte» e torna qui.")
                    .setPositiveButton("Apri impostazioni", (d, w) -> {
                        try { a.startActivity(new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + a.getPackageName()))); }
                        catch (Exception ignored) { }
                    })
                    .setNegativeButton("Annulla", null).show();
            return;
        }
        ProgressDialog pd = new ProgressDialog(a);
        pd.setMessage("Scarico l'aggiornamento…");
        pd.setProgressStyle(ProgressDialog.STYLE_HORIZONTAL);
        pd.setMax(100);
        pd.setCancelable(false);
        pd.show();
        new Thread(() -> {
            try {
                File dir = new File(a.getCacheDir(), "updates");
                dir.mkdirs();
                File f = new File(dir, "anestesia.apk");
                HttpURLConnection c = (HttpURLConnection) new URL(BASE + apk).openConnection();
                c.setConnectTimeout(15000);
                c.setReadTimeout(60000);
                int len = c.getContentLength();
                try (InputStream in = c.getInputStream(); FileOutputStream o = new FileOutputStream(f)) {
                    byte[] b = new byte[65536];
                    int n, tot = 0;
                    while ((n = in.read(b)) > 0) {
                        o.write(b, 0, n);
                        tot += n;
                        final int pct = len > 0 ? (int) (tot * 100L / len) : 0;
                        ui.post(() -> pd.setProgress(pct));
                    }
                }
                c.disconnect();
                ui.post(() -> {
                    pd.dismiss();
                    Uri u = FileProvider.getUriForFile(a, "it.corica.anestesia.app.files", f);
                    Intent i = new Intent(Intent.ACTION_VIEW);
                    i.setDataAndType(u, "application/vnd.android.package-archive");
                    i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_ACTIVITY_NEW_TASK);
                    try { a.startActivity(i); } catch (Exception e) { toast("Installazione non riuscita"); }
                });
            } catch (Exception e) {
                ui.post(() -> { pd.dismiss(); toast("Download non riuscito: riprova con una connessione stabile"); });
            }
        }).start();
    }

    private void toast(String s) { ui.post(() -> Toast.makeText(a, s, Toast.LENGTH_LONG).show()); }

    private static String read(InputStream in) throws Exception {
        ByteArrayOutputStream bo = new ByteArrayOutputStream();
        byte[] b = new byte[8192];
        int n;
        while ((n = in.read(b)) > 0) bo.write(b, 0, n);
        in.close();
        return new String(bo.toByteArray(), StandardCharsets.UTF_8);
    }
}
