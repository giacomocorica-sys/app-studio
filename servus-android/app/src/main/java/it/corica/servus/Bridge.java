package it.corica.servus;

import android.content.Context;
import android.content.Intent;
import android.net.ConnectivityManager;
import android.net.NetworkInfo;
import android.net.Uri;
import android.speech.tts.TextToSpeech;
import android.speech.tts.Voice;
import android.webkit.JavascriptInterface;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.net.URLEncoder;
import java.util.Calendar;

/** Ponte "AndroidTTS" che la pagina usa: voce, promemoria, widget, rete, link. */
public class Bridge {
    static final String[] HOSTS = {"claude.ai", "www.youtube.com", "youtube.com", "m.youtube.com", "open.spotify.com",
            "learngerman.dw.com", "www.dw.com", "easygerman.org", "www.easygerman.org", "slowgerman.com",
            "orf.at", "wien.orf.at", "sound.orf.at", "podcasts.apple.com",
            "www.osd.at", "osd.at", "www.goethe.de", "goethe.de", "aistudio.google.com", "github.com"};
    final MainActivity a;

    Bridge(MainActivity a) { this.a = a; }

    @SuppressWarnings("deprecation")
    static boolean online(Context c) {
        try {
            ConnectivityManager cm = (ConnectivityManager) c.getSystemService(Context.CONNECTIVITY_SERVICE);
            NetworkInfo ni = cm != null ? cm.getActiveNetworkInfo() : null;
            return ni != null && ni.isConnected();
        } catch (Exception e) { return true; }
    }

    static String safe(String s) {
        if (s == null) return "";
        StringBuilder b = new StringBuilder();
        for (char ch : s.toCharArray())
            if (Character.isLetterOrDigit(ch) || ch == '-' || ch == '_' || ch == '#' || ch == '.' || ch == ' ') b.append(ch);
        return b.toString();
    }

    static String safeAction(String s) {
        if (s == null) return "";
        StringBuilder b = new StringBuilder();
        for (int i = 0; i < s.length() && i < 120; i++) {
            char ch = s.charAt(i);
            if (Character.isLetterOrDigit(ch) || " -_.:,!?".indexOf(ch) >= 0) b.append(ch);
        }
        return b.toString();
    }

    static boolean urlOk(String url) {
        try {
            Uri u = Uri.parse(url);
            if (!"https".equals(u.getScheme()) || u.getHost() == null) return false;
            for (String h : HOSTS) if (h.equals(u.getHost())) return true;
        } catch (Exception ignored) { }
        return false;
    }

    private void start(Intent i) {
        try { i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK); a.startActivity(i); } catch (Exception ignored) { }
    }

    // ---------- voce ----------
    @JavascriptInterface
    public String status() {
        switch (a.state) {
            case 1: return "ok";
            case 2: return "missing";
            case 3: return "error";
            default: return "init";
        }
    }

    @JavascriptInterface
    public void speak(String text, float rate, String voice, String id) {
        TextToSpeech tts = a.tts;
        String sid = safe(id);
        if (tts == null || a.state != 1) {
            a.js("window.__ttsEvent&&window.__ttsEvent('" + (a.state == 2 ? "missing" : "unavailable") + "','" + sid + "')");
            return;
        }
        try {
            if (rate > 0.2f && rate < 3f) tts.setSpeechRate(rate);
            if (voice != null && voice.length() > 0 && tts.getVoices() != null) {
                Voice want = null, best = null;
                for (Voice v : tts.getVoices()) {
                    if (voice.equals(v.getName())) want = v;
                    if (v.getLocale() != null && "de".equals(v.getLocale().getLanguage()) && !v.isNetworkConnectionRequired()
                            && (best == null || v.getQuality() > best.getQuality())) best = v;
                }
                Voice use = want;
                if (want != null && want.isNetworkConnectionRequired() && !online(a) && best != null) use = best;
                if (use != null) tts.setVoice(use);
            }
            tts.speak(text, TextToSpeech.QUEUE_FLUSH, null, sid);
        } catch (Exception e) {
            a.js("window.__ttsEvent&&window.__ttsEvent('error','" + sid + "')");
        }
    }

    @JavascriptInterface
    public void stop() { try { if (a.tts != null) a.tts.stop(); } catch (Exception ignored) { } }

    @JavascriptInterface
    public String voices() {
        StringBuilder b = new StringBuilder("[");
        try {
            if (a.tts != null && a.tts.getVoices() != null) {
                boolean first = true;
                for (Voice v : a.tts.getVoices()) {
                    if (v.getLocale() == null || !"de".equals(v.getLocale().getLanguage())) continue;
                    if (v.getFeatures() != null && v.getFeatures().contains("notInstalled")) continue;
                    if (!first) b.append(',');
                    String cc = v.getLocale().getCountry();
                    b.append("{\"name\":\"").append(safe(v.getName())).append("\",\"lang\":\"de-")
                            .append(cc == null || cc.isEmpty() ? "DE" : safe(cc)).append("\",\"q\":").append(v.getQuality())
                            .append(",\"net\":").append(v.isNetworkConnectionRequired()).append('}');
                    first = false;
                }
            }
        } catch (Exception ignored) { }
        return b.append(']').toString();
    }

    @JavascriptInterface
    public String engines() {
        StringBuilder b = new StringBuilder("[");
        try {
            if (a.tts != null) {
                String def = a.tts.getDefaultEngine();
                String cur = a.getSharedPreferences("servus_notif", 0).getString("engine", "");
                boolean first = true;
                for (TextToSpeech.EngineInfo e : a.tts.getEngines()) {
                    if (!first) b.append(',');
                    b.append("{\"name\":\"").append(safe(e.name)).append("\",\"label\":\"").append(safe(e.label))
                            .append("\",\"def\":").append(e.name.equals(def)).append(",\"cur\":").append(e.name.equals(cur)).append('}');
                    first = false;
                }
            }
        } catch (Exception ignored) { }
        return b.append(']').toString();
    }

    @JavascriptInterface
    public void setEngine(String name) { a.switchEngine(name != null ? safe(name) : ""); }

    @JavascriptInterface
    public void installData() {
        try { Intent i = new Intent(TextToSpeech.Engine.ACTION_INSTALL_TTS_DATA); i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK); a.startActivity(i); }
        catch (Exception e) { openSettings(); }
    }

    @JavascriptInterface
    public void openSettings() { start(new Intent("com.android.settings.TTS_SETTINGS")); }

    @JavascriptInterface
    public void openUrl(String url) { if (urlOk(url)) start(new Intent(Intent.ACTION_VIEW, Uri.parse(url))); }

    // ---------- rete (traduzione) ----------
    @JavascriptInterface
    public void fetch(String url, String id) {
        if (url == null || !(url.startsWith("https://translate.googleapis.com/") || url.startsWith("https://api.mymemory.translated.net/"))) {
            netCb(id, 0, "");
            return;
        }
        new Thread(() -> {
            int code = 0;
            String body = "";
            HttpURLConnection c = null;
            try {
                c = (HttpURLConnection) new URL(url).openConnection();
                c.setConnectTimeout(8000);
                c.setReadTimeout(12000);
                c.setInstanceFollowRedirects(false);
                c.setRequestProperty("User-Agent", "Mozilla/5.0 (Linux; Android) Mobile");
                c.setRequestProperty("Accept", "application/json,*/*");
                code = c.getResponseCode();
                InputStream in = code < 400 ? c.getInputStream() : c.getErrorStream();
                ByteArrayOutputStream bo = new ByteArrayOutputStream();
                if (in != null) {
                    byte[] buf = new byte[8192];
                    int n;
                    while ((n = in.read(buf)) > 0 && bo.size() < 400000) bo.write(buf, 0, n);
                    in.close();
                }
                body = new String(bo.toByteArray(), "UTF-8");
            } catch (Exception e) {
                code = 0;
                body = "";
            } finally {
                if (c != null) try { c.disconnect(); } catch (Exception ignored) { }
            }
            netCb(id, code, body);
        }).start();
    }

    private void netCb(String id, int code, String body) {
        String enc;
        try { enc = URLEncoder.encode(body, "UTF-8"); } catch (Exception e) { enc = ""; }
        a.js("window.__netCb&&window.__netCb('" + safe(id) + "'," + code + ",'" + enc + "')");
    }

    // ---------- promemoria ----------
    @JavascriptInterface
    public void notifConfig(String cfg) {
        try {
            if (cfg != null && cfg.split(",").length == 6) {
                Notif.prefs(a).edit().putString("cfg", cfg).commit();
                Notif.channel(a);
                Notif.schedule(a);
                a.askNotifPermission();
            }
        } catch (Exception ignored) { }
    }

    @JavascriptInterface
    public void notifPlan(String plan) {
        try { if (plan != null && plan.length() <= 60000) Notif.prefs(a).edit().putString("plan", plan).commit(); } catch (Exception ignored) { }
    }

    @JavascriptInterface
    public boolean notifEnabled() { return Notif.enabled(a); }

    @JavascriptInterface
    public void notifSettings() {
        try {
            Intent i = new Intent("android.settings.APP_NOTIFICATION_SETTINGS");
            i.putExtra("android.provider.extra.APP_PACKAGE", a.getPackageName());
            i.putExtra("app_package", a.getPackageName());
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            a.startActivity(i);
        } catch (Exception e) { openSettings(); }
    }

    @JavascriptInterface
    public void notifTest(String which) {
        try {
            String[] p = Notif.planFor(a, Notif.key(Calendar.getInstance()));
            if ("e".equals(which)) {
                String body = p != null && p[3].length() > 0 ? p[3].replace("\\n", "\n") : "Promemoria della sera.";
                Notif.show(a, 2, "Servus Deutsch · stasera (prova)", body);
            } else {
                String title = (p != null && p[1].length() > 0 ? p[1] : "Servus Deutsch · oggi") + " (prova)";
                String body = p != null && p[2].length() > 0 ? p[2].replace("\\n", "\n") : "Promemoria del mattino.";
                Notif.show(a, 1, title, body);
            }
        } catch (Exception ignored) { }
    }

    // ---------- widget ----------
    @JavascriptInterface
    public void widgetData(String json) {
        if (json != null && json.length() <= 200000) try { Widgets.store(a, json); } catch (Exception ignored) { }
    }

    @JavascriptInterface
    public String widgetAction() {
        String s = a.pendingAction;
        a.pendingAction = null;
        return s != null ? safeAction(s) : "";
    }

    @JavascriptInterface
    public boolean widgetCanPin() { try { return Widgets.canPin(a); } catch (Exception e) { return false; } }

    @JavascriptInterface
    public boolean widgetPin(String k) { try { return Widgets.pin(a, k); } catch (Exception e) { return false; } }

    @JavascriptInterface
    public String widgetInstalled() { try { return Widgets.installed(a); } catch (Exception e) { return ""; } }

    // ---------- sincronizzazione tra dispositivi ----------
    @JavascriptInterface public String syncInfo() { return a.sync.info(); }
    @JavascriptInterface public void syncSignIn() { a.sync.signIn(); }
    @JavascriptInterface public void syncSignOut() { a.runOnUiThread(() -> a.sync.signOut()); }
    @JavascriptInterface public void syncNow() { a.sync.syncNow(); }
    @JavascriptInterface public void syncChanged(String json) { a.runOnUiThread(() -> a.sync.changed(json)); }

    // ---------- aggiornamento dell'app ----------
    @JavascriptInterface public String appVersion() { return AppUpdate.myName(a); }
    @JavascriptInterface public void appCheckUpdate() { a.updater.check(false); a.checkPageNow(); }

    // ---------- microfono, foto, parole da Folio ----------
    @JavascriptInterface public void listen(String lang, String id) { a.nat.listen(lang, id); }
    @JavascriptInterface public void ocrPhoto(String src, String id) { a.nat.ocrPhoto(src, id); }
    @JavascriptInterface public String inboxTake() { return WordReceiver.take(a); }
    // ---------- compiti di Nikolina ----------
    @JavascriptInterface public void nkConfig(String url, String key) { NkWatch.configure(a, url, key); }
    @JavascriptInterface public void nkCheck() { NkWatch.checkAsync(a); }

    // domanda di ripasso nella notifica e app dell'orologio
    @JavascriptInterface public void quizConfig(String cfg) { Quiz.configure(a, cfg); }
    @JavascriptInterface public void quizDeck(String json) { Quiz.setDeck(a, json); WearPhone.sendDeck(a, json); }
    @JavascriptInterface public String quizTake() { return Quiz.take(a); }
    @JavascriptInterface public void quizTest() { Quiz.ask(a); }
}
