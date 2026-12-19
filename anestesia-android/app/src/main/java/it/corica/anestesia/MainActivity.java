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
import android.app.KeyguardManager;
import android.content.Context;
import android.hardware.biometrics.BiometricPrompt;
import android.os.Build;
import android.os.CancellationSignal;
import android.print.PrintAttributes;
import android.print.PrintManager;
import android.speech.RecognizerIntent;
import androidx.webkit.WebSettingsCompat;
import androidx.webkit.WebViewFeature;
import org.json.JSONObject;
import java.io.OutputStream;
import java.util.ArrayList;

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
    static MainActivity live;
    private android.speech.tts.TextToSpeech tts;
    private boolean ttsOk;
    private android.speech.SpeechRecognizer sr;
    private static final int RQ_MIC = 16;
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
        try {
            if (WebViewFeature.isFeatureSupported(WebViewFeature.FORCE_DARK_STRATEGY))
                WebSettingsCompat.setForceDarkStrategy(s, WebSettingsCompat.DARK_STRATEGY_WEB_THEME_DARKENING_ONLY);
            if (WebViewFeature.isFeatureSupported(WebViewFeature.FORCE_DARK))
                WebSettingsCompat.setForceDark(s, WebSettingsCompat.FORCE_DARK_AUTO);
        } catch (Throwable ignored) { }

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
                .addPathHandler("/userimg/", new WebViewAssetLoader.InternalStoragePathHandler(this, userImgDir()))
                .addPathHandler("/userpdf/", new WebViewAssetLoader.InternalStoragePathHandler(this, pdfDir()))
                .addPathHandler("/lib/", path -> {
                    try { return new WebResourceResponse("application/javascript", "utf-8", getAssets().open("lib/" + new File(path).getName())); }
                    catch (Exception e) { return new WebResourceResponse("text/plain", "utf-8", 404, "Not found", null, new ByteArrayInputStream(new byte[0])); }
                })
                .build();

        web.setWebViewClient(new WebViewClient() {
            @Override
            public WebResourceResponse shouldInterceptRequest(WebView v, WebResourceRequest r) {
                return loader.shouldInterceptRequest(r.getUrl());
            }

            @Override
            public void onPageFinished(WebView v, String url) {
                // Collegamento con l'orologio: la pagina manda paziente e dosi via AndroidApp.wearData.
                try { v.evaluateJavascript(new String(readAll(getAssets().open("wear.js")), StandardCharsets.UTF_8), null); }
                catch (Exception ignored) { }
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
        live = this;
        web.addJavascriptInterface(new Bridge(), "AndroidApp");
        web.loadUrl(START + hashFrom(getIntent()));

        fetchPage(false);
        web.postDelayed(() -> updater.check(true), 4000);
        web.postDelayed(() -> { if (ttsState == 0) initTts(false); }, 1500);
        if (isOrologio(getIntent())) WearPhone.show(this, true);
    }

    private static boolean isOrologio(Intent i) {
        Uri d = i == null ? null : i.getData();
        return d != null && "anestesia".equals(d.getScheme()) && "orologio".equals(d.getHost());
    }

    /** Scorciatoie: anestesia://tab/em apre la sezione Emergenze. */
    private static String hashFrom(Intent i) {
        try {
            Uri d = i == null ? null : i.getData();
            if (d != null && "anestesia".equals(d.getScheme())) {
                String t = d.getLastPathSegment();
                if (t != null && t.matches("[a-z]{2,4}")) return "#" + t;
            }
        } catch (Exception ignored) { }
        return "";
    }

    @Override
    protected void onNewIntent(Intent i) {
        super.onNewIntent(i);
        String h = hashFrom(i);
        if (!h.isEmpty() && web != null) web.evaluateJavascript("location.hash=" + JSONObject.quote(h), null);
        if (isOrologio(i)) WearPhone.show(this, true);
    }

    private static final int RQ_VOICE = 11, RQ_SAVE = 12, RQ_OPEN = 13, RQ_AUTH = 14, RQ_PDF = 15, RQ_IMG = 17, RQ_PHOTO = 18;
    private String photoKey = "";
    private File photoFile;
    private String imgKey = "";
    private String pdfKey = "";
    private String pendingSave;

    private String jpegB64(Uri u) {
        try {
            android.graphics.BitmapFactory.Options o = new android.graphics.BitmapFactory.Options();
            o.inJustDecodeBounds = true;
            try (InputStream in = getContentResolver().openInputStream(u)) { android.graphics.BitmapFactory.decodeStream(in, null, o); }
            int s = 1, mx = Math.max(o.outWidth, o.outHeight);
            while (mx / s > 2400) s *= 2;
            o = new android.graphics.BitmapFactory.Options(); o.inSampleSize = s;
            android.graphics.Bitmap bm;
            try (InputStream in = getContentResolver().openInputStream(u)) { bm = android.graphics.BitmapFactory.decodeStream(in, null, o); }
            if (bm == null) return null;
            int rot = 0;
            try (InputStream in = getContentResolver().openInputStream(u)) {
                int or = new android.media.ExifInterface(in).getAttributeInt(android.media.ExifInterface.TAG_ORIENTATION, 1);
                rot = or == 6 ? 90 : or == 3 ? 180 : or == 8 ? 270 : 0;
            } catch (Exception ignored) { }
            float sc = Math.min(1f, 1800f / Math.max(bm.getWidth(), bm.getHeight()));
            android.graphics.Matrix m = new android.graphics.Matrix(); m.postScale(sc, sc); if (rot != 0) m.postRotate(rot);
            android.graphics.Bitmap b2 = android.graphics.Bitmap.createBitmap(bm, 0, 0, bm.getWidth(), bm.getHeight(), m, true);
            java.io.ByteArrayOutputStream bo = new java.io.ByteArrayOutputStream();
            b2.compress(android.graphics.Bitmap.CompressFormat.JPEG, 85, bo);
            return android.util.Base64.encodeToString(bo.toByteArray(), android.util.Base64.NO_WRAP);
        } catch (Throwable e) { return null; }
    }

    private void js(String code) { runOnUiThread(() -> web.evaluateJavascript(code, null)); }

    @Override
    protected void onActivityResult(int rq, int res, Intent data) {
        super.onActivityResult(rq, res, data);
        if (rq == RQ_VOICE) {
            ArrayList<String> r = res == RESULT_OK && data != null ? data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS) : null;
            if (r != null && !r.isEmpty()) js("window.onVoice&&onVoice(" + JSONObject.quote(r.get(0)) + ")");
            else js("window.onVoiceEnd&&onVoiceEnd()");
        } else if (rq == RQ_SAVE) {
            if (res == RESULT_OK && data != null && data.getData() != null && pendingSave != null) {
                try (OutputStream o = getContentResolver().openOutputStream(data.getData())) {
                    o.write(pendingSave.getBytes(StandardCharsets.UTF_8));
                    toast("Backup salvato");
                } catch (Exception e) { toast("Backup non salvato"); }
            }
            pendingSave = null;
        } else if (rq == RQ_OPEN && res == RESULT_OK && data != null && data.getData() != null) {
            try (InputStream in = getContentResolver().openInputStream(data.getData())) {
                String t = new String(readAll(in), StandardCharsets.UTF_8);
                js("window.onBackupLoaded&&onBackupLoaded(" + JSONObject.quote(t) + ")");
            } catch (Exception e) { toast("File non leggibile"); }
        } else if (rq == RQ_PHOTO) {
            final ArrayList<Uri> uris = new ArrayList<>();
            if (res == RESULT_OK) {
                if (data != null && data.getClipData() != null) for (int k = 0; k < data.getClipData().getItemCount(); k++) uris.add(data.getClipData().getItemAt(k).getUri());
                else if (data != null && data.getData() != null) uris.add(data.getData());
                else if (photoFile != null && photoFile.exists() && photoFile.length() > 0) uris.add(Uri.fromFile(photoFile));
            }
            final String key = photoKey;
            new Thread(() -> {
                org.json.JSONArray arr = new org.json.JSONArray();
                for (Uri u : uris) { String b = jpegB64(u); if (b != null) arr.put(b); }
                js("window.onPhotoB64&&onPhotoB64(" + JSONObject.quote(key) + "," + arr + ")");
            }).start();
        } else if (rq == RQ_IMG) {
            org.json.JSONArray out = new org.json.JSONArray();
            if (res == RESULT_OK && data != null) {
                ArrayList<Uri> uris = new ArrayList<>();
                if (data.getClipData() != null) for (int k = 0; k < data.getClipData().getItemCount(); k++) uris.add(data.getClipData().getItemAt(k).getUri());
                else if (data.getData() != null) uris.add(data.getData());
                for (Uri u : uris) {
                    String name = displayName(u);
                    try {
                        if (name.toLowerCase().endsWith(".zip")) {
                            try (java.util.zip.ZipInputStream z = new java.util.zip.ZipInputStream(getContentResolver().openInputStream(u))) {
                                java.util.zip.ZipEntry e;
                                while ((e = z.getNextEntry()) != null) {
                                    String en = new File(e.getName()).getName();
                                    if (e.isDirectory() || !en.toLowerCase().matches(".*\\.(jpe?g|png|webp|mp4)")) continue;
                                    String safe = "z_" + System.nanoTime() + "_" + en.replaceAll("[^A-Za-z0-9._-]", "_");
                                    try (FileOutputStream o = new FileOutputStream(new File(userImgDir(), safe))) {
                                        byte[] b = new byte[65536]; int n; while ((n = z.read(b)) > 0) o.write(b, 0, n);
                                    }
                                    out.put(new JSONObject().put("name", en).put("file", safe));
                                }
                            }
                        } else {
                            String safe = (imgKey.isEmpty() ? "i" : imgKey.replaceAll("[^A-Za-z0-9_-]", "_")) + "_" + System.nanoTime() + "_" + name.replaceAll("[^A-Za-z0-9._-]", "_");
                            try (InputStream in = getContentResolver().openInputStream(u); FileOutputStream o = new FileOutputStream(new File(userImgDir(), safe))) {
                                byte[] b = new byte[65536]; int n; while ((n = in.read(b)) > 0) o.write(b, 0, n);
                            }
                            out.put(new JSONObject().put("name", name).put("file", safe));
                        }
                    } catch (Exception e) { toast("Un file non è stato copiato"); }
                }
            }
            if (imgKey.isEmpty()) js("window.onImgs&&onImgs(" + out + ")");
            else js("window.onImg&&onImg(" + JSONObject.quote(imgKey) + "," + JSONObject.quote(out.length() > 0 ? out.optJSONObject(0).optString("file") : "") + ")");
        } else if (rq == RQ_PDF) {
            final ArrayList<Uri> uris = new ArrayList<>();
            if (res == RESULT_OK && data != null) {
                if (data.getClipData() != null) for (int k = 0; k < data.getClipData().getItemCount(); k++) uris.add(data.getClipData().getItemAt(k).getUri());
                else if (data.getData() != null) uris.add(data.getData());
            }
            final String key = pdfKey;
            if (!uris.isEmpty()) toast("Importazione in corso…");
            new Thread(() -> {
                org.json.JSONArray out = new org.json.JSONArray();
                File dir = new File(getFilesDir(), "pdf"); dir.mkdirs();
                for (Uri u : uris) {
                    try {
                        String name = displayName(u);
                        if (name.toLowerCase().endsWith(".zip")) {
                            try (java.util.zip.ZipInputStream z = new java.util.zip.ZipInputStream(getContentResolver().openInputStream(u))) {
                                java.util.zip.ZipEntry e;
                                while ((e = z.getNextEntry()) != null) {
                                    String en = new File(e.getName()).getName();
                                    if (e.isDirectory() || en.startsWith(".") || e.getName().contains("__MACOSX") || !en.toLowerCase().endsWith(".pdf")) continue;
                                    String safe = en.replaceAll("[^A-Za-z0-9._ -]", "_");
                                    File f = new File(dir, safe);
                                    try (FileOutputStream o = new FileOutputStream(f)) {
                                        byte[] b = new byte[65536]; int n; while ((n = z.read(b)) > 0) o.write(b, 0, n);
                                    }
                                    out.put(new JSONObject().put("name", en).put("file", safe).put("size", f.length()));
                                }
                            }
                        } else {
                            String safe = name.replaceAll("[^A-Za-z0-9._ -]", "_");
                            if (!safe.toLowerCase().endsWith(".pdf")) safe += ".pdf";
                            File f = new File(dir, safe);
                            try (InputStream in = getContentResolver().openInputStream(u); FileOutputStream o = new FileOutputStream(f)) {
                                byte[] b = new byte[65536]; int n; while ((n = in.read(b)) > 0) o.write(b, 0, n);
                            }
                            out.put(new JSONObject().put("name", name).put("file", safe).put("size", f.length()));
                        }
                    } catch (Exception e) { toast("Un file non è stato copiato"); }
                }
                js("window.onPdfs&&onPdfs(" + JSONObject.quote(key) + "," + out + ")");
            }).start();
        } else if (rq == RQ_AUTH) {
            js("window.onAuth&&onAuth(" + (res == RESULT_OK) + ")");
        }
    }

    private File pdfDir() { File d = new File(getFilesDir(), "pdf"); d.mkdirs(); return d; }

    private File userImgDir() { File d = new File(getFilesDir(), "img"); d.mkdirs(); return d; }

    /** Schermo intero: nasconde barra di stato e di navigazione (si riaprono con uno scorrimento dal bordo). */
    private void immersive(boolean on) {
        androidx.core.view.WindowInsetsControllerCompat c = androidx.core.view.WindowCompat.getInsetsController(getWindow(), getWindow().getDecorView());
        if (on) {
            c.setSystemBarsBehavior(androidx.core.view.WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
            c.hide(androidx.core.view.WindowInsetsCompat.Type.systemBars());
            getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        } else {
            c.show(androidx.core.view.WindowInsetsCompat.Type.systemBars());
            getWindow().clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        }
    }

    private String displayName(Uri u) {
        try (android.database.Cursor c = getContentResolver().query(u, new String[]{android.provider.OpenableColumns.DISPLAY_NAME}, null, null, null)) {
            if (c != null && c.moveToFirst()) return c.getString(0);
        } catch (Exception ignored) { }
        String l = u.getLastPathSegment();
        return l == null ? "documento.pdf" : l;
    }

    @SuppressWarnings("deprecation")
    private void authenticate() {
        if (Build.VERSION.SDK_INT >= 29) {
            BiometricPrompt bp = new BiometricPrompt.Builder(this)
                    .setTitle("Sblocca le note")
                    .setDeviceCredentialAllowed(true)
                    .build();
            bp.authenticate(new CancellationSignal(), getMainExecutor(), new BiometricPrompt.AuthenticationCallback() {
                @Override public void onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult r) { js("window.onAuth&&onAuth(true)"); }
                @Override public void onAuthenticationError(int c, CharSequence m) { js("window.onAuth&&onAuth(false)"); }
            });
        } else {
            KeyguardManager km = (KeyguardManager) getSystemService(Context.KEYGUARD_SERVICE);
            Intent i = km == null ? null : km.createConfirmDeviceCredentialIntent("Sblocca le note", null);
            if (i != null) startActivityForResult(i, RQ_AUTH); else js("window.onAuth&&onAuth(true)");
        }
    }

    @Override
    protected void onPause() {
        super.onPause();
        pausedAt = System.currentTimeMillis();
    }

    /** Ascolto in background, senza la finestra di Google: il risultato va a onVoice, il silenzio a onVoiceNone. */
    private void listenBg() {
        if (Build.VERSION.SDK_INT >= 23 && checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{android.Manifest.permission.RECORD_AUDIO}, RQ_MIC);
            return;
        }
        if (!android.speech.SpeechRecognizer.isRecognitionAvailable(this)) { js("window.onVoiceEnd&&onVoiceEnd()"); toast("Riconoscimento vocale non disponibile"); return; }
        if (sr == null) {
            sr = android.speech.SpeechRecognizer.createSpeechRecognizer(this);
            sr.setRecognitionListener(new android.speech.RecognitionListener() {
                @Override public void onReadyForSpeech(Bundle b) { js("window.onListening&&onListening(true)"); }
                @Override public void onBeginningOfSpeech() { }
                @Override public void onRmsChanged(float v) { }
                @Override public void onBufferReceived(byte[] b) { }
                @Override public void onEndOfSpeech() { js("window.onListening&&onListening(false)"); }
                @Override public void onPartialResults(Bundle b) { }
                @Override public void onEvent(int t, Bundle b) { }
                @Override public void onResults(Bundle b) {
                    ArrayList<String> r = b.getStringArrayList(android.speech.SpeechRecognizer.RESULTS_RECOGNITION);
                    if (r != null && !r.isEmpty()) js("window.onVoice&&onVoice(" + JSONObject.quote(r.get(0)) + ")");
                    else js("window.onVoiceNone&&onVoiceNone()");
                }
                @Override public void onError(int e) {
                    js("window.onListening&&onListening(false)");
                    if (e == android.speech.SpeechRecognizer.ERROR_NO_MATCH || e == android.speech.SpeechRecognizer.ERROR_SPEECH_TIMEOUT)
                        js("window.onVoiceNone&&onVoiceNone()");
                    else if (e == android.speech.SpeechRecognizer.ERROR_RECOGNIZER_BUSY || e == android.speech.SpeechRecognizer.ERROR_CLIENT)
                        web.postDelayed(() -> js("window.onVoiceNone&&onVoiceNone()"), 400);
                    else { js("window.onVoiceEnd&&onVoiceEnd()"); if (e == android.speech.SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS) toast("Serve il permesso del microfono"); else if (e == android.speech.SpeechRecognizer.ERROR_NETWORK || e == android.speech.SpeechRecognizer.ERROR_NETWORK_TIMEOUT) toast("Riconoscimento vocale: serve internet o la lingua offline (" + langTag() + ")"); }
                }
            });
        }
        Intent i = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                .putExtra(RecognizerIntent.EXTRA_LANGUAGE, langTag())
                .putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 3)
                .putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
                .putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, getPackageName());
        try { sr.cancel(); sr.startListening(i); } catch (Exception e) { js("window.onVoiceEnd&&onVoiceEnd()"); }
    }

    @Override
    public void onRequestPermissionsResult(int rq, String[] p, int[] g) {
        super.onRequestPermissionsResult(rq, p, g);
        if (rq == RQ_MIC) {
            if (g.length > 0 && g[0] == android.content.pm.PackageManager.PERMISSION_GRANTED) listenBg();
            else { js("window.onVoiceEnd&&onVoiceEnd()"); toast("Senza il microfono la voce non può funzionare"); }
        }
    }

    @Override
    protected void onDestroy() {
        if (live == this) live = null;
        if (sr != null) sr.destroy();
        if (tts != null) tts.shutdown();
        super.onDestroy();
    }

    /** Lettura ad alta voce delle voci della checklist (sintesi vocale del telefono). */
    private String pendingSay;
    /** Lingua scelta nell'app (it/en/de): riconoscimento vocale e sintesi la seguono. */
    private String appLang() { String l = prefs != null ? prefs.getString("lang", "") : ""; return l.isEmpty() ? "it" : l; }
    private String langTag() { String l = appLang(); return "en".equals(l) ? "en-GB" : "de".equals(l) ? "de-AT" : "it-IT"; }
    private int setTtsLang() {
        String l = appLang();
        java.util.Locale a = "en".equals(l) ? java.util.Locale.UK : "de".equals(l) ? new java.util.Locale("de", "AT") : java.util.Locale.ITALY;
        java.util.Locale b = "en".equals(l) ? java.util.Locale.ENGLISH : "de".equals(l) ? java.util.Locale.GERMANY : java.util.Locale.ITALIAN;
        int r = tts.setLanguage(a);
        if (r < 0) r = tts.setLanguage(b);
        return r;
    }
    private int ttsState; // 0 non avviata, 1 in avvio, 2 pronta, 3 non disponibile
    private boolean ttsTriedDefault;

    private boolean hasPkg(String p) {
        try { getPackageManager().getPackageInfo(p, 0); return true; } catch (Exception e) { return false; }
    }

    private void initTts(boolean useDefault) {
        android.speech.tts.TextToSpeech.OnInitListener l = st -> {
            ttsOk = false;
            if (st == android.speech.tts.TextToSpeech.SUCCESS) {
                int r = setTtsLang();
                ttsOk = r >= 0;
            }
            if (!ttsOk && !ttsTriedDefault) {
                ttsTriedDefault = true;
                try { tts.shutdown(); } catch (Exception ignored) { }
                tts = null;
                initTts(true);
                return;
            }
            if (!ttsOk) {
                ttsState = 3;
                toast("Manca la voce italiana della sintesi vocale: installala dalle impostazioni");
                try { startActivity(new Intent(android.speech.tts.TextToSpeech.Engine.ACTION_INSTALL_TTS_DATA)); } catch (Exception ignored) { }
                if (pendingSay != null) { pendingSay = null; js("window.onSpoken&&onSpoken()"); }
                return;
            }
            if (Build.VERSION.SDK_INT >= 21)
                tts.setAudioAttributes(new android.media.AudioAttributes.Builder()
                        .setUsage(android.media.AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE)
                        .setContentType(android.media.AudioAttributes.CONTENT_TYPE_SPEECH).build());
            tts.setOnUtteranceProgressListener(new android.speech.tts.UtteranceProgressListener() {
                @Override public void onStart(String id) { }
                @Override public void onDone(String id) { js("window.onSpoken&&onSpoken()"); }
                @Override public void onError(String id) { js("window.onSpoken&&onSpoken()"); }
            });
            ttsState = 2;
            if (pendingSay != null) { String t = pendingSay; pendingSay = null; runOnUiThread(() -> say(t)); }
        };
        ttsState = 1;
        String eng = !useDefault && hasPkg("com.google.android.tts") ? "com.google.android.tts" : null;
        tts = eng != null ? new android.speech.tts.TextToSpeech(this, l, eng) : new android.speech.tts.TextToSpeech(this, l);
    }

    private void say(String text) {
        if (ttsState == 3) { js("window.onSpoken&&onSpoken()"); return; }
        if (ttsState != 2) { pendingSay = text; if (ttsState == 0) initTts(false); return; }
        android.media.AudioManager am = (android.media.AudioManager) getSystemService(AUDIO_SERVICE);
        if (am != null && am.getStreamVolume(android.media.AudioManager.STREAM_MUSIC) == 0)
            toast("Il volume multimediale è a zero: alzalo per sentire i passaggi");
        Bundle pb = new Bundle();
        pb.putFloat(android.speech.tts.TextToSpeech.Engine.KEY_PARAM_VOLUME, 1f);
        if (tts.speak(text, android.speech.tts.TextToSpeech.QUEUE_FLUSH, pb, "ck") != android.speech.tts.TextToSpeech.SUCCESS)
            js("window.onSpoken&&onSpoken()");
    }

    @Override
    protected void onResume() {
        super.onResume();
        // Al ritorno nell'app controlla se ci sono contenuti nuovi.
        if (pausedAt > 0 && System.currentTimeMillis() - pausedAt > 60_000L) fetchPage(false);
        // Registro dell'arresto arrivato dall'orologio e non ancora visto.
        WearPhone.show(this, false);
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
                HttpURLConnection c = Dist.open(MainActivity.this, "index.html");
                c.setConnectTimeout(10000);
                c.setReadTimeout(20000);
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
        /** Copia il testo negli appunti in modo affidabile (navigator.clipboard nella WebView spesso fallisce). */
        @JavascriptInterface
        public boolean copyText(String t) {
            try {
                android.content.ClipboardManager cm = (android.content.ClipboardManager) getSystemService(Context.CLIPBOARD_SERVICE);
                cm.setPrimaryClip(android.content.ClipData.newPlainText("Anestesia", t == null ? "" : t));
                return true;
            } catch (Exception e) { return false; }
        }

        /** OpenEvidence: copia la domanda, apre l'app se installata, altrimenti il sito. */
        @JavascriptInterface
        public void openEvidence(String q, String msg) {
            if (q != null && !q.isEmpty()) copyText(q);
            runOnUiThread(() -> {
                boolean app = false;
                try {
                    Intent i = getPackageManager().getLaunchIntentForPackage("com.openevidence");
                    if (i != null) { i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK); startActivity(i); app = true; }
                } catch (Exception ignored) { }
                if (!app) {
                    try { startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse("https://www.openevidence.com/"))); } catch (Exception ignored) { }
                }
                if (q != null && !q.isEmpty() && msg != null && !msg.isEmpty())
                    Toast.makeText(MainActivity.this, msg, Toast.LENGTH_LONG).show();
            });
        }

        @JavascriptInterface
        public String version() { return AppUpdate.myName(MainActivity.this); }

        /** Pulsante «Aggiornamenti»: contenuti subito, poi eventuale nuova versione dell'APK. */
        @JavascriptInterface
        public void checkUpdate() { fetchPage(true); runOnUiThread(() -> updater.check(false)); }

        @JavascriptInterface
        public void voice() {
            runOnUiThread(() -> {
                try {
                    Intent i = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH);
                    i.putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM);
                    i.putExtra(RecognizerIntent.EXTRA_LANGUAGE, langTag());
                    i.putExtra(RecognizerIntent.EXTRA_PROMPT, "Parla ora");
                    startActivityForResult(i, RQ_VOICE);
                } catch (Exception e) { toast("Riconoscimento vocale non disponibile"); }
            });
        }

        @JavascriptInterface
        public void print() {
            runOnUiThread(() -> {
                PrintManager pm = (PrintManager) getSystemService(Context.PRINT_SERVICE);
                if (pm != null) pm.print("Anestesia", web.createPrintDocumentAdapter("Anestesia"), new PrintAttributes.Builder().build());
            });
        }

        @JavascriptInterface
        public void saveFile(String name, String content) {
            pendingSave = content;
            runOnUiThread(() -> {
                Intent i = new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("application/json").putExtra(Intent.EXTRA_TITLE, name);
                try { startActivityForResult(i, RQ_SAVE); } catch (Exception e) { toast("Salvataggio non disponibile"); }
            });
        }

        @JavascriptInterface
        public void openFile() {
            runOnUiThread(() -> {
                Intent i = new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*");
                try { startActivityForResult(i, RQ_OPEN); } catch (Exception e) { toast("Apertura non disponibile"); }
            });
        }

        @JavascriptInterface
        public void auth() { runOnUiThread(MainActivity.this::authenticate); }

        /** Richieste fatte dall'app (solo verso Gemini e PubMed). */
        @JavascriptInterface
        public void http(String id, String url, String method, String body) {
            new Thread(() -> {
                int code = 0; String text = "";
                try {
                    URL u = new URL(url);
                    String hst = u.getHost();
                    if (!("generativelanguage.googleapis.com".equals(hst) || "eutils.ncbi.nlm.nih.gov".equals(hst)) || !"https".equals(u.getProtocol())) throw new SecurityException();
                    HttpURLConnection c = (HttpURLConnection) u.openConnection();
                    c.setConnectTimeout(15000); c.setReadTimeout(120000);
                    c.setRequestMethod("POST".equals(method) ? "POST" : "GET");
                    if ("POST".equals(method)) {
                        c.setDoOutput(true);
                        c.setRequestProperty("Content-Type", "application/json");
                        try (OutputStream o = c.getOutputStream()) { o.write(body.getBytes(StandardCharsets.UTF_8)); }
                    }
                    code = c.getResponseCode();
                    InputStream in = code >= 400 ? c.getErrorStream() : c.getInputStream();
                    text = in == null ? "" : new String(readAll(in), StandardCharsets.UTF_8);
                    c.disconnect();
                } catch (Exception e) {
                    code = 0;
                    String why = e instanceof java.net.UnknownHostException ? "il telefono non riesce a raggiungere " + url.replaceAll("https://([^/]+).*", "$1") + " (rete senza internet o che blocca il sito: prova con i dati mobili)"
                            : e instanceof java.net.SocketTimeoutException ? "la risposta non è arrivata in tempo: riprova"
                            : e instanceof javax.net.ssl.SSLException ? "connessione sicura rifiutata dalla rete (spesso il WiFi dell'ospedale): prova con i dati mobili"
                            : e.getClass().getSimpleName() + (e.getMessage() == null ? "" : ": " + e.getMessage());
                    try { text = new JSONObject().put("error", new JSONObject().put("message", "Collegamento non riuscito: " + why)).toString(); } catch (Exception x) { text = "{}"; }
                }
                js("window.onHttp&&onHttp(" + JSONObject.quote(id) + "," + code + "," + JSONObject.quote(text) + ")");
            }).start();
        }

        /** Paziente, pesi e dosi d'emergenza per l'orologio (da wear.js). */
        @JavascriptInterface
        public void wearData(String json) { WearPhone.sendPatient(MainActivity.this, json); }

        @JavascriptInterface
        public void remind(int id, double at, String title, String text) {
            Reminders.channel(MainActivity.this);
            Reminders.add(MainActivity.this, id, (long) at, title, text);
        }

        @JavascriptInterface
        public void cancelRemind(int id) { Reminders.cancel(MainActivity.this, id); }

        /** Sceglie uno o più PDF e li copia nella memoria privata dell'app (key vuota = importazione multipla). */
        @JavascriptInterface
        public void pickPdf(String key) {
            pdfKey = key == null ? "" : key;
            runOnUiThread(() -> {
                boolean multi = pdfKey.isEmpty() || pdfKey.equals("book:");
                Intent i = new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType(multi ? "*/*" : "application/pdf");
                if (multi) i.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true).putExtra(Intent.EXTRA_MIME_TYPES, new String[]{"application/pdf", "application/zip", "application/x-zip-compressed", "application/octet-stream"});
                try { startActivityForResult(i, RQ_PDF); } catch (Exception e) { toast("Selezione dei file non disponibile"); }
            });
        }

        /** Apre un PDF salvato con il lettore PDF del telefono, anche offline. */
        @JavascriptInterface
        public void openPdf(String file) {
            runOnUiThread(() -> {
                try {
                    File f = new File(new File(getFilesDir(), "pdf"), new File(file).getName());
                    if (!f.exists()) { toast("PDF non trovato: allegalo di nuovo"); return; }
                    Uri u = androidx.core.content.FileProvider.getUriForFile(MainActivity.this, getPackageName() + ".files", f);
                    Intent i = new Intent(Intent.ACTION_VIEW).setDataAndType(u, "application/pdf").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
                    startActivity(Intent.createChooser(i, "Apri il PDF"));
                } catch (Exception e) { toast("Nessuna app per aprire i PDF"); }
            });
        }

        /** Apre solo alcune pagine di un PDF salvato (spec: "a-b|titolo;c-d|titolo", pagine da 1). */
        @JavascriptInterface
        public void openPages(String file, String spec, String title) {
            runOnUiThread(() -> {
                File f = new File(new File(getFilesDir(), "pdf"), new File(file).getName());
                if (!f.exists()) { toast("PDF non trovato: allegalo di nuovo"); return; }
                startActivity(new Intent(MainActivity.this, PagesActivity.class).putExtra("file", file).putExtra("spec", spec).putExtra("title", title));
            });
        }

        /** Numero di pagine di un PDF salvato (0 se non leggibile): serve a riconoscere il libro. */
        @JavascriptInterface
        public int pdfPageCount(String file) {
            try (android.os.ParcelFileDescriptor fd = android.os.ParcelFileDescriptor.open(new File(new File(getFilesDir(), "pdf"), new File(file).getName()), android.os.ParcelFileDescriptor.MODE_READ_ONLY);
                 android.graphics.pdf.PdfRenderer r = new android.graphics.pdf.PdfRenderer(fd)) {
                return r.getPageCount();
            } catch (Exception e) { return 0; }
        }

        @JavascriptInterface
        public void deletePdf(String file) { new File(new File(getFilesDir(), "pdf"), new File(file).getName()).delete(); }

        @JavascriptInterface
        public String listPdfs() {
            org.json.JSONArray a = new org.json.JSONArray();
            File[] fs = new File(getFilesDir(), "pdf").listFiles();
            if (fs != null) for (File f : fs) a.put(f.getName());
            return a.toString();
        }

        /** Chiave privata per gli aggiornamenti: la prova subito e risponde con onDist(codice HTTP). */
        @JavascriptInterface
        public void setDistToken(String t) {
            new Thread(() -> {
                String old = Dist.token(MainActivity.this);
                Dist.setToken(MainActivity.this, t);
                int code = 0;
                try { java.net.HttpURLConnection c = Dist.open(MainActivity.this, "anestesia.json"); c.setConnectTimeout(10000); code = c.getResponseCode(); c.disconnect(); } catch (Exception ignored) { }
                if (code != 200 && t != null && !t.trim().isEmpty()) Dist.setToken(MainActivity.this, old);
                if (code == 200) WearPhone.sendDist(MainActivity.this, Dist.token(MainActivity.this));
                js("window.onDist&&onDist(" + code + ")");
            }).start();
        }

        @JavascriptInterface
        public boolean distPrivate() { return !Dist.token(MainActivity.this).isEmpty(); }

        @JavascriptInterface
        public void fullscreen(boolean on) { runOnUiThread(() -> immersive(on)); }

        /** Foto (fotocamera o galleria, anche più immagini) restituita in base64 JPEG ridimensionata: serve per leggere referti. */
        @JavascriptInterface
        public void photoB64(String key) {
            photoKey = key == null ? "" : key;
            runOnUiThread(() -> {
                Intent pick = new Intent(Intent.ACTION_GET_CONTENT).setType("image/*").addCategory(Intent.CATEGORY_OPENABLE).putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true);
                Intent chooser = Intent.createChooser(pick, "Foto del referto");
                try {
                    File dir = new File(getCacheDir(), "photos"); dir.mkdirs();
                    photoFile = new File(dir, "p_" + System.currentTimeMillis() + ".jpg");
                    Uri out = androidx.core.content.FileProvider.getUriForFile(MainActivity.this, getPackageName() + ".files", photoFile);
                    Intent cam = new Intent(android.provider.MediaStore.ACTION_IMAGE_CAPTURE).putExtra(android.provider.MediaStore.EXTRA_OUTPUT, out)
                            .addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION | Intent.FLAG_GRANT_READ_URI_PERMISSION);
                    chooser.putExtra(Intent.EXTRA_INITIAL_INTENTS, new Intent[]{cam});
                } catch (Exception ignored) { photoFile = null; }
                try { startActivityForResult(chooser, RQ_PHOTO); } catch (Exception e) { toast("Fotocamera non disponibile"); }
            });
        }

        @JavascriptInterface
        public void pickImg(String key) {
            imgKey = key == null ? "" : key;
            runOnUiThread(() -> {
                Intent i = new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
                        .putExtra(Intent.EXTRA_MIME_TYPES, new String[]{"image/*", "application/zip", "application/x-zip-compressed", "application/octet-stream"});
                if (imgKey.isEmpty()) i.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true);
                try { startActivityForResult(i, RQ_IMG); } catch (Exception e) { toast("Selezione delle immagini non disponibile"); }
            });
        }

        @JavascriptInterface
        public void deleteImg(String file) { new File(userImgDir(), new File(file).getName()).delete(); }

        @JavascriptInterface
        public void speak(String text) { runOnUiThread(() -> say(text)); }

        @JavascriptInterface
        public void listen() { runOnUiThread(MainActivity.this::listenBg); }

        /** Lingua dell'app («it», «en», «de» o vuota = automatica): voce e sintesi la seguono. */
        @JavascriptInterface
        public void setLang(String l) {
            String v = l == null ? "" : l.trim().toLowerCase(java.util.Locale.ROOT);
            if (!v.isEmpty() && !v.equals("it") && !v.equals("en") && !v.equals("de")) return;
            prefs.edit().putString("lang", v).apply();
            runOnUiThread(() -> { if (tts != null && ttsState == 2) { int r = setTtsLang(); ttsOk = r >= 0; } });
        }

        @JavascriptInterface
        public void stopListen() { runOnUiThread(() -> { if (sr != null) sr.cancel(); if (tts != null) tts.stop(); }); }

        /** Checklist delle emergenze e loro stato verso l'orologio. */
        @JavascriptInterface
        public void wearChecklist(String json) { WearPhone.sendChecklist(MainActivity.this, json); }

        /** Spunte fatte sull'orologio mentre l'app era chiusa. */
        @JavascriptInterface
        public String wearPending() { return WearPhone.takePending(MainActivity.this); }

        @JavascriptInterface
        public void reload() { runOnUiThread(() -> { reloadPage(); toast("Contenuti aggiornati"); }); }
    }
}
