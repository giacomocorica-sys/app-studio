package it.corica.servus;

import android.app.AlertDialog;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.util.Base64;
import android.widget.Toast;

import org.json.JSONObject;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.URL;
import java.net.URLDecoder;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;
import java.util.UUID;
import java.util.zip.GZIPInputStream;
import java.util.zip.GZIPOutputStream;

/**
 * Sincronizza i progressi tra telefono e tablet usando lo stesso progetto Firebase di Folio:
 * accesso Google (stesso account di Folio) e documento users/{uid}/meta/servus.
 * L'ultimo salvataggio vince; all'accesso si sceglie quali progressi tenere.
 */
final class Sync {
    private static final String PROJECT = "app-studio-197e8";
    private static final String API_KEY = "AIzaSyC9IsB_OEW_UK4aZUSbMYrJzfF9jFYEN5M";
    // Client OAuth "applicazione desktop" del progetto (non riservato per definizione, lo stesso di Folio per Windows).
    private static final String CLIENT_ID = "679838679144-t6sqishg5m5cq18gl7eopgqcav33bgi2.apps.googleusercontent.com";
    private static final String CLIENT_SECRET = BuildConfig.OAUTH_DESKTOP_SECRET;
    static final String KEY = "servus-deutsch-v1";

    private final MainActivity a;
    private final SharedPreferences p;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private String idToken;
    private long idExp;
    private volatile String pendingJson;
    private final Runnable pushTask = this::pushNow;
    private volatile String lastJson;
    private final Runnable pollTask = () -> new Thread(() -> pull(false)).start();

    Sync(MainActivity a) {
        this.a = a;
        p = a.getSharedPreferences("servus_sync", 0);
        if (p.getString("dev", "").isEmpty()) p.edit().putString("dev", UUID.randomUUID().toString()).apply();
    }

    boolean on() { return !p.getString("rt", "").isEmpty(); }

    String info() {
        try {
            JSONObject o = new JSONObject();
            o.put("on", on());
            o.put("email", p.getString("email", ""));
            long t = p.getLong("lastOk", 0);
            o.put("last", t == 0 ? "" : "Ultima sincronizzazione: " + new SimpleDateFormat("d/M HH:mm", Locale.ITALY).format(new Date(t)));
            return o.toString();
        } catch (Exception e) { return "{}"; }
    }

    private void refreshUi() { a.js("window.__syncChanged&&window.__syncChanged()"); }

    private void toast(String s) { ui.post(() -> Toast.makeText(a, s, Toast.LENGTH_SHORT).show()); }

    // ---------------------------------------------------------------- avvio / pausa
    void onStart() {
        if (!on()) return;
        ui.removeCallbacks(pollTask);
        ui.postDelayed(pollTask, 1500);
    }

    void onStop() {
        ui.removeCallbacks(pollTask);
        if (pendingJson != null) { ui.removeCallbacks(pushTask); new Thread(this::pushNow).start(); }
    }

    /** La pagina ha salvato i progressi. */
    void changed(String json) {
        p.edit().putLong("localTs", System.currentTimeMillis()).apply();
        if (!on() || json == null || json.equals(lastJson)) return;
        pendingJson = json;
        ui.removeCallbacks(pushTask);
        ui.postDelayed(() -> new Thread(pushTask).start(), 4000);
    }

    // ---------------------------------------------------------------- accesso
    void signIn() {
        new Thread(() -> {
            try {
                byte[] rnd = new byte[48];
                new SecureRandom().nextBytes(rnd);
                String verifier = b64(rnd);
                String challenge = b64(MessageDigest.getInstance("SHA-256").digest(verifier.getBytes(StandardCharsets.US_ASCII)));
                ServerSocket ss = new ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"));
                ss.setSoTimeout(240_000);
                String redirect = "http://127.0.0.1:" + ss.getLocalPort();
                String url = "https://accounts.google.com/o/oauth2/v2/auth?client_id=" + enc(CLIENT_ID)
                        + "&redirect_uri=" + enc(redirect) + "&response_type=code&scope=" + enc("openid email")
                        + "&code_challenge=" + challenge + "&code_challenge_method=S256&prompt=select_account";
                ui.post(() -> {
                    try { a.startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(url))); }
                    catch (Exception e) { toast("Non trovo un browser per l'accesso"); }
                });
                String code = null;
                try (Socket s = ss.accept()) {
                    InputStream in = s.getInputStream();
                    StringBuilder line = new StringBuilder();
                    int ch;
                    while ((ch = in.read()) != -1 && ch != '\n') line.append((char) ch);
                    String req = line.toString();
                    int q = req.indexOf("code=");
                    if (q >= 0) {
                        int end = req.indexOf('&', q);
                        if (end < 0) end = req.indexOf(' ', q);
                        code = URLDecoder.decode(req.substring(q + 5, end), "UTF-8");
                    }
                    String page = "<!doctype html><meta charset=utf-8><meta name=viewport content='width=device-width'>"
                            + "<body style='font-family:sans-serif;text-align:center;padding:40px'><h2>"
                            + (code != null ? "Accesso fatto ✓" : "Accesso annullato") + "</h2><p>Torna a Servus Deutsch.</p>";
                    OutputStream o = s.getOutputStream();
                    o.write(("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\n\r\n" + page).getBytes(StandardCharsets.UTF_8));
                    o.flush();
                } finally {
                    ss.close();
                }
                Intent back = new Intent(a, MainActivity.class);
                back.addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT | Intent.FLAG_ACTIVITY_NEW_TASK);
                a.startActivity(back);
                if (code == null) return;

                JSONObject tok = post("https://oauth2.googleapis.com/token", "application/x-www-form-urlencoded",
                        "code=" + enc(code) + "&client_id=" + enc(CLIENT_ID) + "&client_secret=" + enc(CLIENT_SECRET)
                                + "&redirect_uri=" + enc(redirect) + "&grant_type=authorization_code&code_verifier=" + verifier, null);
                String gid = tok.getString("id_token");
                JSONObject body = new JSONObject();
                body.put("postBody", "id_token=" + gid + "&providerId=google.com");
                body.put("requestUri", "http://localhost");
                body.put("returnSecureToken", true);
                body.put("returnIdpCredential", true);
                JSONObject fb = post("https://identitytoolkit.googleapis.com/v1/accounts:signInWithIdp?key=" + API_KEY,
                        "application/json", body.toString(), null);
                idToken = fb.getString("idToken");
                idExp = System.currentTimeMillis() + (fb.optLong("expiresIn", 3600) - 120) * 1000L;
                p.edit().putString("rt", fb.getString("refreshToken")).putString("uid", fb.getString("localId"))
                        .putString("email", fb.optString("email", "")).apply();
                firstSync();
            } catch (Exception e) {
                toast("Accesso non riuscito: " + e.getMessage());
            }
            refreshUi();
        }).start();
    }

    void signOut() {
        p.edit().remove("rt").remove("uid").remove("email").remove("lastOk").remove("remoteTs").apply();
        idToken = null;
        ui.removeCallbacks(pollTask);
        refreshUi();
        toast("Sincronizzazione disattivata su questo dispositivo");
    }

    /** All'accesso: se ci sono progressi sia qui sia nel cloud, si sceglie quali tenere. */
    private void firstSync() throws Exception {
        JSONObject remote = fetchRemote();
        boolean localHas = p.getLong("localTs", 0) > 0;
        if (remote == null) { pushJson(currentLocal()); toast("Sincronizzazione attiva"); onStart(); return; }
        if (!localHas) { applyRemote(remote); toast("Progressi scaricati dall'altro dispositivo"); onStart(); return; }
        long rts = remote.optLong("ts");
        String when = new SimpleDateFormat("d/M 'alle' HH:mm", Locale.ITALY).format(new Date(rts));
        ui.post(() -> new AlertDialog.Builder(a)
                .setTitle("Quali progressi tengo?")
                .setMessage("Nel tuo account ci sono già progressi salvati il " + when
                        + ". Vuoi usare quelli o quelli di questo dispositivo?")
                .setPositiveButton("Quelli salvati", (d, w) -> new Thread(() -> { applyRemote(remote); onStart(); }).start())
                .setNegativeButton("Questo dispositivo", (d, w) -> new Thread(() -> {
                    try { pushJson(currentLocal()); } catch (Exception ignored) { }
                    onStart();
                }).start())
                .setCancelable(false).show());
    }

    void syncNow() {
        new Thread(() -> {
            if (pendingJson != null) pushNow();
            pull(true);
        }).start();
    }

    // ---------------------------------------------------------------- invio / ricezione
    private void pushNow() {
        String j = pendingJson;
        if (j == null || !on()) return;
        try {
            pushJson(j);
            if (j.equals(pendingJson)) pendingJson = null;
        } catch (Exception ignored) { }
    }

    private synchronized void pushJson(String json) throws Exception {
        if (json == null || json.isEmpty()) return;
        long ts = System.currentTimeMillis();
        JSONObject fields = new JSONObject();
        fields.put("data", new JSONObject().put("bytesValue", Base64.encodeToString(gzip(json), Base64.NO_WRAP)));
        fields.put("ts", new JSONObject().put("integerValue", String.valueOf(ts)));
        fields.put("dev", new JSONObject().put("stringValue", p.getString("dev", "")));
        JSONObject doc = new JSONObject().put("fields", fields);
        request("PATCH", docUrl(), doc.toString());
        lastJson = json;
        p.edit().putLong("remoteTs", ts).putLong("lastOk", ts).apply();
        refreshUi();
    }

    private void pull(boolean manual) {
        if (!on()) return;
        try {
            JSONObject r = fetchRemote();
            p.edit().putLong("lastOk", System.currentTimeMillis()).apply();
            if (r != null && r.optLong("ts") > p.getLong("remoteTs", 0) && !p.getString("dev", "").equals(r.optString("dev"))
                    && pendingJson == null) {
                applyRemote(r);
                if (manual) toast("Progressi aggiornati");
            } else if (manual) toast("Già tutto sincronizzato");
            refreshUi();
        } catch (Exception e) {
            if (manual) toast("Sincronizzazione non riuscita: controlla la connessione");
        }
    }

    /** Documento remoto come {data: json, ts, dev}, oppure null se non c'è ancora. */
    private JSONObject fetchRemote() throws Exception {
        String res;
        try { res = request("GET", docUrl(), null); }
        catch (NotFound e) { return null; }
        JSONObject f = new JSONObject(res).optJSONObject("fields");
        if (f == null || !f.has("data")) return null;
        JSONObject o = new JSONObject();
        o.put("data", gunzip(Base64.decode(f.getJSONObject("data").getString("bytesValue"), Base64.DEFAULT)));
        o.put("ts", Long.parseLong(f.optJSONObject("ts") != null ? f.getJSONObject("ts").optString("integerValue", "0") : "0"));
        o.put("dev", f.optJSONObject("dev") != null ? f.getJSONObject("dev").optString("stringValue", "") : "");
        return o;
    }

    private void applyRemote(JSONObject r) {
        p.edit().putLong("remoteTs", r.optLong("ts")).putLong("localTs", System.currentTimeMillis()).apply();
        lastJson = r.optString("data");
        String js = "try{localStorage.setItem(" + JSONObject.quote(Sync.KEY) + "," + JSONObject.quote(r.optString("data")) + ");}catch(e){}location.reload();";
        a.js(js);
    }

    /** Legge i progressi attuali dalla pagina. */
    private String currentLocal() throws Exception {
        final String[] out = {null};
        final Object lock = new Object();
        ui.post(() -> a.web.evaluateJavascript("localStorage.getItem(" + JSONObject.quote(KEY) + ")", v -> {
            synchronized (lock) { out[0] = v == null ? "null" : v; lock.notifyAll(); }
        }));
        synchronized (lock) { if (out[0] == null) lock.wait(8000); }
        String v = out[0];
        if (v == null || v.equals("null")) return null;
        return new org.json.JSONTokener(v).nextValue().toString(); // stringa JSON restituita già tra virgolette
    }

    // ---------------------------------------------------------------- rete
    private String docUrl() {
        return "https://firestore.googleapis.com/v1/projects/" + PROJECT + "/databases/(default)/documents/users/"
                + p.getString("uid", "") + "/meta/servus";
    }

    private String token() throws Exception {
        if (idToken != null && System.currentTimeMillis() < idExp) return idToken;
        JSONObject r = post("https://securetoken.googleapis.com/v1/token?key=" + API_KEY, "application/x-www-form-urlencoded",
                "grant_type=refresh_token&refresh_token=" + enc(p.getString("rt", "")), null);
        idToken = r.getString("id_token");
        idExp = System.currentTimeMillis() + (Long.parseLong(r.optString("expires_in", "3600")) - 120) * 1000L;
        if (r.has("refresh_token")) p.edit().putString("rt", r.getString("refresh_token")).apply();
        return idToken;
    }

    static class NotFound extends Exception { }

    private String request(String method, String url, String body) throws Exception {
        HttpURLConnection c = (HttpURLConnection) new URL(url).openConnection();
        try {
            if ("PATCH".equals(method)) {
                c.setRequestMethod("POST");
                c.setRequestProperty("X-HTTP-Method-Override", "PATCH");
            } else c.setRequestMethod(method);
            c.setConnectTimeout(15000);
            c.setReadTimeout(30000);
            c.setRequestProperty("Authorization", "Bearer " + token());
            if (body != null) {
                c.setDoOutput(true);
                c.setRequestProperty("Content-Type", "application/json");
                try (OutputStream o = c.getOutputStream()) { o.write(body.getBytes(StandardCharsets.UTF_8)); }
            }
            int code = c.getResponseCode();
            if (code == 404) throw new NotFound();
            String res = read(code < 400 ? c.getInputStream() : c.getErrorStream());
            if (code >= 400) throw new Exception("HTTP " + code + " " + res);
            return res;
        } finally { c.disconnect(); }
    }

    private static JSONObject post(String url, String type, String body, String auth) throws Exception {
        HttpURLConnection c = (HttpURLConnection) new URL(url).openConnection();
        try {
            c.setRequestMethod("POST");
            c.setDoOutput(true);
            c.setConnectTimeout(15000);
            c.setReadTimeout(30000);
            c.setRequestProperty("Content-Type", type);
            if (auth != null) c.setRequestProperty("Authorization", auth);
            try (OutputStream o = c.getOutputStream()) { o.write(body.getBytes(StandardCharsets.UTF_8)); }
            int code = c.getResponseCode();
            String res = read(code < 400 ? c.getInputStream() : c.getErrorStream());
            if (code >= 400) throw new Exception("HTTP " + code + " " + res);
            return new JSONObject(res);
        } finally { c.disconnect(); }
    }

    private static String read(InputStream in) throws Exception {
        if (in == null) return "";
        ByteArrayOutputStream bo = new ByteArrayOutputStream();
        byte[] b = new byte[16384];
        int n;
        while ((n = in.read(b)) > 0) bo.write(b, 0, n);
        in.close();
        return new String(bo.toByteArray(), StandardCharsets.UTF_8);
    }

    private static byte[] gzip(String s) throws Exception {
        ByteArrayOutputStream bo = new ByteArrayOutputStream();
        try (GZIPOutputStream g = new GZIPOutputStream(bo)) { g.write(s.getBytes(StandardCharsets.UTF_8)); }
        return bo.toByteArray();
    }

    private static String gunzip(byte[] b) throws Exception {
        try (GZIPInputStream g = new GZIPInputStream(new ByteArrayInputStream(b))) { return read(g); }
    }

    private static String enc(String s) throws Exception { return URLEncoder.encode(s, "UTF-8"); }

    private static String b64(byte[] b) { return Base64.encodeToString(b, Base64.URL_SAFE | Base64.NO_WRAP | Base64.NO_PADDING); }
}
