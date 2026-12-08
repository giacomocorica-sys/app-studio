package it.corica.anestesia;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.os.Bundle;
import android.webkit.JavascriptInterface;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Toast;

import androidx.webkit.WebViewAssetLoader;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;

/**
 * Calcolatore anestesia: la pagina dell'app in una WebView.
 * Dosi e protocolli restano nel localStorage dell'origine fissa appassets.androidplatform.net.
 * All'avvio scarica in silenzio l'ultima versione della pagina da GitHub e la usa dall'apertura successiva;
 * gli aggiornamenti dell'APK passano da AppUpdate.
 */
public class MainActivity extends Activity {
    private static final String HOST = "appassets.androidplatform.net";
    private static final String START = "https://" + HOST + "/app/index.html";
    // API dei contenuti di GitHub: risponde con il file aggiornato, senza la cache di 5 minuti di raw.githubusercontent.
    static final String PAGE_URL =
            "https://api.github.com/repos/giacomocorica-sys/maple-english/contents/anestesia/index.html";
    private static final String MARK = "Calcolatore anestesia";

    WebView web;
    AppUpdate updater;
    private SharedPreferences prefs;
    private long pausedAt = 0;

    private File webFile() { return new File(new File(getFilesDir(), "web"), "index.html"); }

    @SuppressLint({"SetJavaScriptEnabled", "AddJavascriptInterface"})
    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        prefs = getSharedPreferences("anest_update", MODE_PRIVATE);
        // Dopo l'installazione di una nuova versione dell'app si riparte dalla pagina inclusa nell'APK.
        try {
            long vc = getPackageManager().getPackageInfo(getPackageName(), 0).versionCode;
            if (prefs.getLong("app", -1) != vc) {
                webFile().delete();
                prefs.edit().putLong("app", vc).putString("etag", "").apply();
            }
        } catch (Exception ignored) { }

        web = new WebView(this);
        web.setBackgroundColor(0xFFFFFFFF);
        setContentView(web);

        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setDatabaseEnabled(true);
        s.setAllowFileAccess(false);
        s.setTextZoom(100);

        final WebViewAssetLoader loader = new WebViewAssetLoader.Builder()
                .setDomain(HOST)
                .addPathHandler("/app/", path -> {
                    if (path.isEmpty() || path.equals("index.html")) {
                        try {
                            File f = webFile();
                            InputStream in = f.length() > 10_000 ? new FileInputStream(f) : getAssets().open("index.html");
                            return new WebResourceResponse("text/html", "utf-8", in);
                        } catch (Exception ignored) { }
                    }
                    return new WebResourceResponse("text/plain", "utf-8", 404, "Not found", null,
                            new ByteArrayInputStream(new byte[0]));
                })
                .build();

        web.setWebViewClient(new WebViewClient() {
            @Override
            public WebResourceResponse shouldInterceptRequest(WebView v, WebResourceRequest r) {
                return loader.shouldInterceptRequest(r.getUrl());
            }

            @Override
            public boolean shouldOverrideUrlLoading(WebView v, WebResourceRequest r) {
                Uri u = r.getUrl();
                if (HOST.equals(u.getHost())) return false;
                String sc = u.getScheme();
                if ("https".equals(sc) || "http".equals(sc)) {
                    try { startActivity(new Intent(Intent.ACTION_VIEW, u)); } catch (Exception ignored) { }
                }
                return true;
            }
        });
        updater = new AppUpdate(this);
        web.addJavascriptInterface(new Bridge(), "AndroidApp");
        web.loadUrl(START);

        fetchPage(false);
        web.postDelayed(() -> updater.check(true), 4000);
    }

    @Override
    protected void onPause() {
        super.onPause();
        pausedAt = System.currentTimeMillis();
    }

    @Override
    protected void onResume() {
        super.onResume();
        // Al ritorno nell'app controlla se ci sono contenuti nuovi.
        if (pausedAt > 0 && System.currentTimeMillis() - pausedAt > 60_000L) fetchPage(false);
    }

    /** Pagina attualmente in uso: quella scaricata, altrimenti quella inclusa nell'APK. */
    private byte[] currentPage() {
        try {
            File f = webFile();
            return readAll(f.length() > 10_000 ? new FileInputStream(f) : getAssets().open("index.html"));
        } catch (Exception e) { return new byte[0]; }
    }

    /**
     * Scarica la versione più recente della pagina. Se è diversa da quella in uso la salva
     * e avvisa la pagina, che propone «Aggiorna ora». manual = richiesto dal pulsante.
     */
    void fetchPage(boolean manual) {
        new Thread(() -> {
            try {
                HttpURLConnection c = (HttpURLConnection) new URL(PAGE_URL + "?t=" + System.currentTimeMillis()).openConnection();
                c.setConnectTimeout(10000);
                c.setReadTimeout(20000);
                c.setUseCaches(false);
                c.setRequestProperty("Cache-Control", "no-cache");
                c.setRequestProperty("Accept", "application/vnd.github.raw");
                if (c.getResponseCode() != 200) throw new Exception();
                byte[] data = readAll(c.getInputStream());
                c.disconnect();
                String html = new String(data, StandardCharsets.UTF_8);
                if (data.length < 10_000 || !html.contains(MARK) || !html.contains("</html>")) throw new Exception();
                String cur = new String(currentPage(), StandardCharsets.UTF_8);
                if (pageVersion(html).equals(pageVersion(cur)) || java.util.Arrays.equals(data, currentPage())) {
                    if (manual) toast("Contenuti già aggiornati");
                    return;
                }
                File f = webFile();
                f.getParentFile().mkdirs();
                File tmp = new File(f.getParentFile(), "index.tmp");
                try (FileOutputStream o = new FileOutputStream(tmp)) { o.write(data); }
                if (!tmp.renameTo(f)) throw new Exception();
                runOnUiThread(() -> {
                    if (manual) reloadPage();
                    else web.evaluateJavascript("window.appUpdateReady&&appUpdateReady()", null);
                });
                if (manual) toast("Contenuti aggiornati");
            } catch (Exception e) {
                if (manual) toast("Non riesco a scaricare gli aggiornamenti: serve internet");
            }
        }).start();
    }

    /** Numero di versione dei contenuti scritto nella pagina (const PAGE='...'). */
    static String pageVersion(String html) {
        java.util.regex.Matcher m = java.util.regex.Pattern.compile("const PAGE='([^']*)'").matcher(html);
        return m.find() ? m.group(1) : "";
    }

    /** Ricarica forzata dalla copia salvata, senza cache della WebView. */
    void reloadPage() {
        web.clearCache(false);
        web.loadUrl(START + "?v=" + System.currentTimeMillis());
    }

    private void toast(String m) { runOnUiThread(() -> Toast.makeText(this, m, Toast.LENGTH_SHORT).show()); }

    static byte[] readAll(InputStream in) throws Exception {
        ByteArrayOutputStream bo = new ByteArrayOutputStream();
        byte[] b = new byte[16384];
        int n;
        while ((n = in.read(b)) > 0) bo.write(b, 0, n);
        in.close();
        return bo.toByteArray();
    }

    @SuppressWarnings("deprecation")
    @Override
    public void onBackPressed() {
        if (web != null && web.canGoBack()) web.goBack();
        else super.onBackPressed();
    }

    final class Bridge {
        @JavascriptInterface
        public String version() { return AppUpdate.myName(MainActivity.this); }

        /** Pulsante «Aggiornamenti»: contenuti subito, poi eventuale nuova versione dell'APK. */
        @JavascriptInterface
        public void checkUpdate() { fetchPage(true); runOnUiThread(() -> updater.check(false)); }

        @JavascriptInterface
        public void reload() { runOnUiThread(() -> { reloadPage(); toast("Contenuti aggiornati"); }); }
    }
}
