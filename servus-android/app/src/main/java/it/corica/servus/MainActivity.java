package it.corica.servus;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.SystemClock;
import android.speech.tts.TextToSpeech;
import android.speech.tts.UtteranceProgressListener;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;

import androidx.core.view.WindowCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.core.view.WindowInsetsControllerCompat;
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
import java.util.Locale;

/**
 * Servus Deutsch: la pagina dell'app in una WebView a schermo intero.
 * I progressi stanno nel localStorage dell'origine fissa appassets.androidplatform.net,
 * quindi restano anche quando la pagina viene aggiornata.
 * All'avvio scarica in silenzio l'ultima versione da GitHub e la usa dall'apertura successiva.
 */
public class MainActivity extends Activity implements TextToSpeech.OnInitListener {
    private static final String HOST = "appassets.androidplatform.net";
    private static final String START = "https://" + HOST + "/app/index.html";
    private static final String UPDATE_URL =
            "https://raw.githubusercontent.com/giacomocorica-sys/maple-english/main/servus/index.html";

    WebView web;
    static volatile MainActivity live;
    volatile TextToSpeech tts;
    volatile int state = 0; // 0 init, 1 ok, 2 voce mancante, 3 errore
    volatile String pendingAction;
    Sync sync;
    AppUpdate updater;
    Native nat;
    private SharedPreferences prefs;
    private volatile boolean updatePending = false;
    private long pausedAt = 0;

    private File webFile() { return new File(new File(getFilesDir(), "web"), "index.html"); }

    /** Parole mandate da Folio aprendo l'app. */
    private int wordsFrom(Intent i) {
        if (i == null || !WordReceiver.ACT.equals(i.getAction())) return 0;
        String list = i.getStringExtra("list");
        i.removeExtra("list");
        return list == null ? 0 : WordReceiver.storeList(this, list);
    }

    static String actionOf(Intent i) {
        if (i == null) return null;
        try {
            String s = i.getStringExtra(Widgets.EXTRA_ACTION);
            return s == null || s.isEmpty() ? null : s;
        } catch (Exception e) { return null; }
    }

    @SuppressLint({"SetJavaScriptEnabled", "AddJavascriptInterface"})
    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        live = this;
        prefs = getSharedPreferences("servus_update", MODE_PRIVATE);
        // Dopo l'installazione di una nuova versione dell'app si riparte dalla pagina inclusa nell'app:
        // una copia scaricata prima potrebbe essere più vecchia.
        try {
            long vc = getPackageManager().getPackageInfo(getPackageName(), 0).versionCode;
            if (prefs.getLong("app", -1) != vc) {
                webFile().delete();
                prefs.edit().putLong("app", vc).putString("etag", "").apply();
            }
        } catch (Exception ignored) { }
        pendingAction = actionOf(getIntent());
        wordsFrom(getIntent());
        web = new WebView(this);
        web.setBackgroundColor(0xFFFAFAFA);
        setContentView(web);
        immersive();

        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setDatabaseEnabled(true);
        s.setMediaPlaybackRequiresUserGesture(false);
        s.setAllowFileAccess(false);
        s.setTextZoom(100);

        final WebViewAssetLoader loader = new WebViewAssetLoader.Builder()
                .setDomain(HOST)
                .addPathHandler("/app/", path -> {
                    if (path.isEmpty() || path.equals("index.html")) {
                        try {
                            File f = webFile();
                            InputStream in = f.length() > 100_000 ? new FileInputStream(f) : getAssets().open("index.html");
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
                if (Bridge.urlOk(u.toString())) {
                    try { startActivity(new Intent(Intent.ACTION_VIEW, u)); } catch (Exception ignored) { }
                }
                return true;
            }
        });
        sync = new Sync(this);
        updater = new AppUpdate(this);
        nat = new Native(this);
        web.addJavascriptInterface(new Bridge(this), "AndroidTTS");
        web.loadUrl(START);
        shareFrom(getIntent(), 2500);

        try { Notif.channel(this); Notif.schedule(this); } catch (Exception ignored) { }
        try { NkWatch.schedule(this); } catch (Exception ignored) { }
        createTts();
        checkUpdate();
        web.postDelayed(() -> updater.check(true), 4000);
    }

    void askNotifPermission() {
        if (Build.VERSION.SDK_INT >= 33
                && checkSelfPermission("android.permission.POST_NOTIFICATIONS") != PackageManager.PERMISSION_GRANTED) {
            runOnUiThread(() -> requestPermissions(new String[]{"android.permission.POST_NOTIFICATIONS"}, 7));
        }
    }

    // ---------- schermo intero: le barre compaiono trascinando dal bordo ----------
    private void immersive() {
        WindowInsetsControllerCompat c = WindowCompat.getInsetsController(getWindow(), getWindow().getDecorView());
        c.setSystemBarsBehavior(WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
        c.hide(WindowInsetsCompat.Type.systemBars());
    }

    @Override
    public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        if (hasFocus) immersive();
    }

    // ---------- voce ----------
    void createTts() {
        try {
            String eng = getSharedPreferences("servus_notif", 0).getString("engine", "");
            tts = eng.length() > 0 ? new TextToSpeech(this, this, eng) : new TextToSpeech(this, this);
        } catch (Exception e) { state = 3; }
    }

    @Override
    public void onInit(int st) {
        if (st == TextToSpeech.SUCCESS && tts != null) {
            int r = tts.setLanguage(new Locale("de", "AT"));
            if (r < 0) r = tts.setLanguage(Locale.GERMANY);
            state = r < 0 ? 2 : 1;
            tts.setOnUtteranceProgressListener(new UtteranceProgressListener() {
                @Override public void onStart(String id) { ev("start", id); }
                @Override public void onDone(String id) { ev("done", id); }
                @Override public void onStop(String id, boolean interrupted) { ev("stop", id); }
                @Override @Deprecated public void onError(String id) { ev("error", id); }
            });
        } else {
            state = 3;
        }
        js("window.__ttsReady&&window.__ttsReady()");
    }

    private void ev(String type, String id) {
        js("window.__ttsEvent&&window.__ttsEvent('" + type + "','" + Bridge.safe(id) + "')");
    }

    void switchEngine(String eng) {
        runOnUiThread(() -> {
            try { if (tts != null) { tts.stop(); tts.shutdown(); } } catch (Exception ignored) { }
            tts = null;
            state = 0;
            getSharedPreferences("servus_notif", 0).edit().putString("engine", eng != null ? eng : "").apply();
            createTts();
        });
    }

    /** Testo condiviso da un'altra app («Condividi» o selezione di testo): si apre in «I tuoi testi». */
    private void shareFrom(Intent i, long delay) {
        if (i == null) return;
        String t = null;
        try {
            if (Intent.ACTION_SEND.equals(i.getAction())) {
                CharSequence c = i.getCharSequenceExtra(Intent.EXTRA_TEXT);
                if (c != null) t = c.toString();
            } else if ("android.intent.action.PROCESS_TEXT".equals(i.getAction())) {
                CharSequence c = i.getCharSequenceExtra("android.intent.extra.PROCESS_TEXT");
                if (c != null) t = c.toString();
            }
        } catch (Exception ignored) { }
        if (t == null || t.trim().isEmpty()) return;
        if (t.length() > 8000) t = t.substring(0, 8000);
        final String code = "(function t(n){if(window.__shared){window.__shared(" + org.json.JSONObject.quote(t) + ");}else if(n<60)setTimeout(function(){t(n+1)},500);})(0)";
        i.setAction(Intent.ACTION_MAIN);
        WebView w = web;
        if (w != null) w.postDelayed(() -> js(code), delay);
    }

    void js(String code) {
        WebView w = web;
        if (w != null) w.post(() -> { try { w.evaluateJavascript(code, null); } catch (Throwable ignored) { } });
    }

    // ---------- aggiornamento della pagina ----------
    private void checkUpdate() { checkUpdate(false); }

    /** Controllo manuale (pulsante «Controlla aggiornamenti»): se la pagina è cambiata la ricarica subito. */
    void checkPageNow() { checkUpdate(true); }

    private void checkUpdate(final boolean manual) {
        new Thread(() -> {
            HttpURLConnection c = null;
            try {
                c = (HttpURLConnection) new URL(UPDATE_URL).openConnection();
                c.setConnectTimeout(15000);
                c.setReadTimeout(60000);
                String etag = prefs.getString("etag", "");
                if (!etag.isEmpty() && webFile().length() > 100_000) c.setRequestProperty("If-None-Match", etag);
                if (c.getResponseCode() != 200) {
                    if (manual) js("window.toast&&toast('La pagina dell\\'app è già aggiornata')");
                    return;
                }
                ByteArrayOutputStream bo = new ByteArrayOutputStream();
                try (InputStream in = c.getInputStream()) {
                    byte[] buf = new byte[16384];
                    int n;
                    while ((n = in.read(buf)) > 0) bo.write(buf, 0, n);
                }
                byte[] body = bo.toByteArray();
                String head = new String(body, 0, Math.min(body.length, 4000), StandardCharsets.UTF_8);
                String tail = new String(body, Math.max(0, body.length - 400), Math.min(400, body.length), StandardCharsets.UTF_8);
                if (body.length < 100_000 || !head.contains("Servus Deutsch") || !tail.contains("</html>")) return;
                File f = webFile();
                f.getParentFile().mkdirs();
                File tmp = new File(f.getParentFile(), "index.tmp");
                try (FileOutputStream o = new FileOutputStream(tmp)) { o.write(body); }
                if (!tmp.renameTo(f)) return;
                String nt = c.getHeaderField("ETag");
                prefs.edit().putString("etag", nt == null ? "" : nt).apply();
                if (manual) {
                    updatePending = false;
                    runOnUiThread(() -> { try { web.reload(); } catch (Exception ignored) { } });
                } else {
                    updatePending = true;
                    js("window.__pageUpdated&&window.__pageUpdated()");
                }
            } catch (Exception ignored) {
            } finally {
                if (c != null) c.disconnect();
            }
        }).start();
    }

    // ---------- ciclo di vita ----------
    @Override
    protected void onNewIntent(Intent i) {
        super.onNewIntent(i);
        setIntent(i);
        if (wordsFrom(i) > 0) js("window.__inbox&&window.__inbox()");
        shareFrom(i, 300);
        String act = actionOf(i);
        if (act != null) {
            pendingAction = null;
            js("window.__widgetAction&&window.__widgetAction('" + Bridge.safeAction(act) + "')");
        }
    }

    @Override
    protected void onPause() {
        super.onPause();
        pausedAt = SystemClock.elapsedRealtime();
        js("window.__widgetSync&&window.__widgetSync(true)");
        if (sync != null) sync.onStop();
    }

    @Override
    protected void onResume() {
        super.onResume();
        if (sync != null) sync.onStart();
        js("window.__inbox&&window.__inbox()");
        js("window.quizPull&&quizPull()");
        if (pausedAt > 0 && SystemClock.elapsedRealtime() - pausedAt > 10 * 60_000L) {
            if (updatePending) { updatePending = false; web.reload(); }
            checkUpdate();
        }
    }

    @Override
    @SuppressWarnings("deprecation")
    public void onBackPressed() {
        if (web == null) { super.onBackPressed(); return; }
        web.evaluateJavascript("(window.__back&&window.__back())?'1':'0'", v -> {
            if (v == null || v.indexOf('1') < 0) finish();
        });
    }

    @Override
    public void onRequestPermissionsResult(int req, String[] perms, int[] res) {
        super.onRequestPermissionsResult(req, perms, res);
        if (nat != null) nat.onPermission(req, res.length > 0 && res[0] == PackageManager.PERMISSION_GRANTED);
    }

    @Override
    @SuppressWarnings("deprecation")
    protected void onActivityResult(int req, int res, Intent data) {
        if (nat != null && nat.onResult(req, res, data)) return;
        super.onActivityResult(req, res, data);
    }

    @Override
    protected void onDestroy() {
        if (nat != null) nat.destroy();
        try { if (tts != null) { tts.stop(); tts.shutdown(); } } catch (Exception ignored) { }
        try { if (web != null) web.destroy(); } catch (Exception ignored) { }
        if (live == this) live = null;
        super.onDestroy();
    }
}
