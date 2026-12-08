package it.corica.servus;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.speech.tts.TextToSpeech;
import android.speech.tts.UtteranceProgressListener;
import android.speech.tts.Voice;
import android.webkit.JavascriptInterface;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;

import androidx.annotation.NonNull;
import androidx.core.view.WindowCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.core.view.WindowInsetsControllerCompat;
import androidx.webkit.WebViewAssetLoader;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * Servus Deutsch: la pagina dell'app gira in una WebView a schermo intero.
 * - I progressi restano nel localStorage dell'origine fissa appassets.androidplatform.net.
 * - All'avvio scarica in silenzio l'ultima versione della pagina da GitHub e la usa
 *   dalla volta successiva (o al rientro nell'app dopo un po').
 * - Espone il ponte "AndroidTTS" (voce, rete, link) che la pagina si aspetta.
 */
public class MainActivity extends Activity {
    private static final String HOST = "appassets.androidplatform.net";
    private static final String START = "https://" + HOST + "/app/index.html";
    private static final String UPDATE_URL =
            "https://raw.githubusercontent.com/giacomocorica-sys/maple-english/main/servus/index.html";

    private WebView web;
    private TextToSpeech tts;
    private volatile String ttsStatus = "init";
    private final ExecutorService io = Executors.newFixedThreadPool(3);
    private final Handler ui = new Handler(Looper.getMainLooper());
    private SharedPreferences prefs;
    private boolean updatePending = false;
    private long pausedAt = 0;

    private File webFile() { return new File(new File(getFilesDir(), "web"), "index.html"); }

    @SuppressLint({"SetJavaScriptEnabled", "AddJavascriptInterface"})
    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        prefs = getSharedPreferences("servus", MODE_PRIVATE);
        web = new WebView(this);
        setContentView(web);
        immersive();

        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setMediaPlaybackRequiresUserGesture(false);
        s.setAllowFileAccess(false);
        s.setTextZoom(100);

        final WebViewAssetLoader loader = new WebViewAssetLoader.Builder()
                .setDomain(HOST)
                .addPathHandler("/app/", path -> {
                    try {
                        if (path.isEmpty() || path.equals("index.html")) {
                            File f = webFile();
                            InputStream in = f.length() > 100_000 ? new FileInputStream(f) : getAssets().open("index.html");
                            return new WebResourceResponse("text/html", "utf-8", in);
                        }
                    } catch (Exception ignored) { }
                    return new WebResourceResponse("text/plain", "utf-8", 404, "Not found",
                            null, new java.io.ByteArrayInputStream(new byte[0]));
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
                openExternal(u.toString());
                return true;
            }
        });
        web.addJavascriptInterface(new Bridge(), "AndroidTTS");

        tts = new TextToSpeech(this, st -> {
            if (st != TextToSpeech.SUCCESS) { ttsStatus = "unavailable"; return; }
            int r = tts.setLanguage(new Locale("de", "AT"));
            if (r == TextToSpeech.LANG_MISSING_DATA || r == TextToSpeech.LANG_NOT_SUPPORTED)
                r = tts.setLanguage(Locale.GERMANY);
            ttsStatus = (r == TextToSpeech.LANG_MISSING_DATA || r == TextToSpeech.LANG_NOT_SUPPORTED) ? "missing" : "ok";
            tts.setOnUtteranceProgressListener(new UtteranceProgressListener() {
                @Override public void onStart(String id) { event("start", id); }
                @Override public void onDone(String id) { event("done", id); }
                @Override public void onStop(String id, boolean interrupted) { event("stop", id); }
                @Override @Deprecated public void onError(String id) { event("error", id); }
            });
            ui.post(() -> web.evaluateJavascript("window.__ttsReady&&window.__ttsReady()", null));
        });

        web.loadUrl(START);
        checkUpdate();
    }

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

    @Override
    protected void onPause() {
        super.onPause();
        pausedAt = SystemClock.elapsedRealtime();
    }

    @Override
    protected void onResume() {
        super.onResume();
        if (pausedAt > 0 && SystemClock.elapsedRealtime() - pausedAt > 10 * 60_000L) {
            if (updatePending) { updatePending = false; web.reload(); }
            checkUpdate();
        }
    }

    /** Scarica l'ultima versione della pagina; vale dalla prossima apertura. */
    private void checkUpdate() {
        io.execute(() -> {
            HttpURLConnection c = null;
            try {
                c = (HttpURLConnection) new URL(UPDATE_URL).openConnection();
                c.setConnectTimeout(15000);
                c.setReadTimeout(60000);
                String etag = prefs.getString("etag", "");
                if (!etag.isEmpty() && webFile().length() > 100_000) c.setRequestProperty("If-None-Match", etag);
                if (c.getResponseCode() != 200) return;
                byte[] body = readAll(c.getInputStream());
                String head = new String(body, 0, Math.min(body.length, 4000), StandardCharsets.UTF_8);
                if (body.length < 100_000 || !head.contains("Servus Deutsch")) return;
                File f = webFile();
                f.getParentFile().mkdirs();
                File tmp = new File(f.getParentFile(), "index.tmp");
                try (FileOutputStream o = new FileOutputStream(tmp)) { o.write(body); }
                if (!tmp.renameTo(f)) return;
                String newTag = c.getHeaderField("ETag");
                prefs.edit().putString("etag", newTag == null ? "" : newTag).apply();
                updatePending = true;
            } catch (Exception ignored) {
            } finally {
                if (c != null) c.disconnect();
            }
        });
    }

    private static byte[] readAll(InputStream in) throws java.io.IOException {
        ByteArrayOutputStream bo = new ByteArrayOutputStream();
        byte[] buf = new byte[16384];
        int n;
        while ((n = in.read(buf)) > 0) bo.write(buf, 0, n);
        in.close();
        return bo.toByteArray();
    }

    private void event(String type, String id) {
        ui.post(() -> web.evaluateJavascript(
                "window.__ttsEvent&&window.__ttsEvent(" + JSONObject.quote(type) + "," + JSONObject.quote(id) + ")", null));
    }

    private void openExternal(String url) {
        try {
            startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(url)));
        } catch (ActivityNotFoundException ignored) { }
    }

    @Override
    @SuppressWarnings("deprecation")
    public void onBackPressed() {
        web.evaluateJavascript("(window.__back&&window.__back())?'1':'0'", v -> {
            if (!"\"1\"".equals(v)) finish();
        });
    }

    @Override
    protected void onDestroy() {
        if (tts != null) tts.shutdown();
        io.shutdownNow();
        web.destroy();
        super.onDestroy();
    }

    private class Bridge {
        @JavascriptInterface public String status() { return ttsStatus; }

        @JavascriptInterface
        public void speak(String text, double rate, String voiceName, String id) {
            if (!"ok".equals(ttsStatus)) { event("missing".equals(ttsStatus) ? "missing" : "unavailable", id); return; }
            try {
                if (voiceName != null && !voiceName.isEmpty() && tts.getVoices() != null) {
                    for (Voice v : tts.getVoices()) if (v.getName().equals(voiceName)) { tts.setVoice(v); break; }
                }
                tts.setSpeechRate((float) Math.max(0.3, Math.min(2.0, rate)));
                Bundle p = new Bundle();
                p.putString(TextToSpeech.Engine.KEY_PARAM_UTTERANCE_ID, id);
                if (tts.speak(text, TextToSpeech.QUEUE_FLUSH, p, id) != TextToSpeech.SUCCESS) event("error", id);
            } catch (Exception e) { event("error", id); }
        }

        @JavascriptInterface public void stop() { try { tts.stop(); } catch (Exception ignored) { } }

        @JavascriptInterface
        public String voices() {
            JSONArray a = new JSONArray();
            try {
                if (tts != null && tts.getVoices() != null) {
                    for (Voice v : tts.getVoices()) {
                        if (!"de".equals(v.getLocale().getLanguage())) continue;
                        if (v.getFeatures() != null && v.getFeatures().contains(TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED)) continue;
                        JSONObject o = new JSONObject();
                        o.put("name", v.getName());
                        o.put("lang", v.getLocale().toLanguageTag());
                        o.put("localService", !v.isNetworkConnectionRequired());
                        o.put("default", false);
                        a.put(o);
                    }
                }
            } catch (Exception ignored) { }
            return a.toString();
        }

        @JavascriptInterface
        public void installData() {
            ui.post(() -> {
                try { startActivity(new Intent(TextToSpeech.Engine.ACTION_INSTALL_TTS_DATA)); }
                catch (Exception e) { openSettings(); }
            });
        }

        @JavascriptInterface
        public void openSettings() {
            ui.post(() -> {
                try { startActivity(new Intent("com.android.settings.TTS_SETTINGS")); }
                catch (Exception e) {
                    try { startActivity(new Intent(android.provider.Settings.ACTION_SETTINGS)); } catch (Exception ignored) { }
                }
            });
        }

        @JavascriptInterface public void openUrl(String url) { ui.post(() -> openExternal(url)); }

        @JavascriptInterface
        public void fetch(String url, String id) {
            io.execute(() -> {
                int code = 0;
                String body = "";
                HttpURLConnection c = null;
                try {
                    if (!url.startsWith("https://")) throw new IllegalArgumentException();
                    c = (HttpURLConnection) new URL(url).openConnection();
                    c.setConnectTimeout(12000);
                    c.setReadTimeout(20000);
                    c.setRequestProperty("User-Agent", "Mozilla/5.0 ServusDeutsch");
                    code = c.getResponseCode();
                    InputStream in = code >= 400 ? c.getErrorStream() : c.getInputStream();
                    if (in != null) body = new String(readAll(in), StandardCharsets.UTF_8);
                } catch (Exception ignored) {
                } finally {
                    if (c != null) c.disconnect();
                }
                String enc;
                try { enc = URLEncoder.encode(body, "UTF-8"); } catch (Exception e) { enc = ""; }
                final String js = "window.__netCb&&window.__netCb(" + JSONObject.quote(id) + "," + code + "," + JSONObject.quote(enc) + ")";
                ui.post(() -> web.evaluateJavascript(js, null));
            });
        }
    }

    @Override
    protected void onSaveInstanceState(@NonNull Bundle out) { super.onSaveInstanceState(out); }
}
