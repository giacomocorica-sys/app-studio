package it.corica.aurora;

import android.app.Activity;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageInstaller;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.widget.Toast;

import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;

/**
 * Aggiornamento automatico: legge sveglia.json da folio-releases e,
 * se c'è una build più nuova, scarica l'APK e lo installa.
 */
public final class Updater {
    public interface Ask { void ask(String title, String msg, Runnable yes); }

    private final Activity a;
    private final String apkKey;   // "phone" o "wear"
    private final Ask ask;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final SharedPreferences p;

    public Updater(Activity a, String apkKey, Ask ask) {
        this.a = a; this.apkKey = apkKey; this.ask = ask;
        p = a.getSharedPreferences("aurora_update", 0);
    }

    public static long myCode(Context c) {
        try { return c.getPackageManager().getPackageInfo(c.getPackageName(), 0).versionCode; } catch (Exception e) { return 0; }
    }

    public static String myName(Context c) {
        try { return c.getPackageManager().getPackageInfo(c.getPackageName(), 0).versionName; } catch (Exception e) { return ""; }
    }

    public void check(boolean quiet) {
        if (quiet && System.currentTimeMillis() - p.getLong("last", 0) < 6 * 3600_000L) return;
        new Thread(() -> {
            try {
                HttpURLConnection c = (HttpURLConnection) new URL(Cfg.UPDATE_BASE + "sveglia.json?t=" + System.currentTimeMillis()).openConnection();
                c.setConnectTimeout(10000);
                c.setReadTimeout(15000);
                if (c.getResponseCode() != 200) throw new Exception();
                JSONObject j = new JSONObject(read(c.getInputStream()));
                c.disconnect();
                p.edit().putLong("last", System.currentTimeMillis()).apply();
                long build = j.optLong("build");
                String apk = j.optString(apkKey);
                if (build > myCode(a) && !apk.isEmpty()) {
                    if (quiet && p.getLong("skip", 0) == build) return;
                    String notes = j.optString("notes");
                    ui.post(() -> ask.ask("Aggiornamento", "Aurora " + j.optString("version")
                            + (notes.isEmpty() ? "" : "\n\n" + notes) + "\n\nImpostazioni e statistiche restano.",
                            () -> install(apk)));
                    p.edit().putLong("skip", build).apply();
                } else if (!quiet) toast("Hai già l'ultima versione (" + myName(a) + ")");
            } catch (Exception e) {
                if (!quiet) toast("Non riesco a controllare gli aggiornamenti: serve internet");
            }
        }).start();
    }

    private void install(String apk) {
        if (!a.getPackageManager().canRequestPackageInstalls()) {
            ask.ask("Un permesso, una volta sola",
                    "Per aggiornarsi da sola, Aurora deve poter installare app. Attiva «Consenti da questa fonte» e riprova.",
                    () -> {
                        try { a.startActivity(new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + a.getPackageName()))); }
                        catch (Exception e) { toast("Su questo dispositivo aggiorna con ADB (vedi istruzioni)"); }
                    });
            return;
        }
        toast("Scarico l'aggiornamento…");
        new Thread(() -> {
            try {
                PackageInstaller pi = a.getPackageManager().getPackageInstaller();
                PackageInstaller.SessionParams sp = new PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL);
                int id = pi.createSession(sp);
                try (PackageInstaller.Session s = pi.openSession(id)) {
                    HttpURLConnection c = (HttpURLConnection) new URL(Cfg.UPDATE_BASE + apk + "?t=" + System.currentTimeMillis()).openConnection();
                    c.setConnectTimeout(15000);
                    c.setReadTimeout(60000);
                    try (InputStream in = c.getInputStream(); OutputStream o = s.openWrite("aurora.apk", 0, -1)) {
                        byte[] b = new byte[65536];
                        int n;
                        while ((n = in.read(b)) > 0) o.write(b, 0, n);
                        s.fsync(o);
                    }
                    c.disconnect();
                    Intent i = new Intent(a, InstallResult.class);
                    PendingIntent pend = PendingIntent.getBroadcast(a, 7, i, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_MUTABLE);
                    s.commit(pend.getIntentSender());
                }
            } catch (Exception e) {
                toast("Download non riuscito: riprova con una connessione stabile");
            }
        }).start();
    }

    /** Riceve l'esito dell'installazione e, se serve, apre la conferma di sistema. */
    public static final class InstallResult extends BroadcastReceiver {
        @Override public void onReceive(Context c, Intent i) {
            int st = i.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE);
            if (st == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                Intent confirm = i.getParcelableExtra(Intent.EXTRA_INTENT);
                if (confirm != null) {
                    confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                    try { c.startActivity(confirm); } catch (Exception ignored) { }
                }
            } else if (st != PackageInstaller.STATUS_SUCCESS) {
                Toast.makeText(c, "Installazione non riuscita: " + i.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE), Toast.LENGTH_LONG).show();
            }
        }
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
