package it.corica.anestesia;

import android.content.Context;

import java.net.HttpURLConnection;
import java.net.URL;

/**
 * Da dove arrivano pagina e aggiornamenti. Con la chiave privata (token GitHub di sola lettura inserito
 * dall'utente) tutto si scarica dall'archivio privato; senza chiave restano gli indirizzi pubblici di prima.
 */
final class Dist {
    static final String PRIV = "https://api.github.com/repos/giacomocorica-sys/app-studio/contents/";
    static final String REF = "anestesia-dist";
    static final String PUB_RAW = "https://raw.githubusercontent.com/giacomocorica-sys/folio-releases/main/";

    static String token(Context c) { return c.getSharedPreferences("dist", Context.MODE_PRIVATE).getString("t", ""); }

    static void setToken(Context c, String t) { c.getSharedPreferences("dist", Context.MODE_PRIVATE).edit().putString("t", t == null ? "" : t.trim()).apply(); }

    /** path: "index.html", "anestesia.json", "Anestesia.apk", "anestesia-orologio.json"… */
    static HttpURLConnection open(Context c, String path) throws Exception {
        String t = token(c);
        HttpURLConnection h;
        if (!t.isEmpty()) {
            h = (HttpURLConnection) new URL(PRIV + path + "?ref=" + REF + "&t=" + System.currentTimeMillis()).openConnection();
            h.setRequestProperty("Authorization", "Bearer " + t);
            h.setRequestProperty("Accept", "application/vnd.github.raw");
            h.setRequestProperty("X-GitHub-Api-Version", "2022-11-28");
        } else if ("index.html".equals(path)) {
            h = (HttpURLConnection) new URL(MainActivity.PAGE_URL + "?t=" + System.currentTimeMillis()).openConnection();
            h.setRequestProperty("Accept", "application/vnd.github.raw");
        } else {
            h = (HttpURLConnection) new URL(PUB_RAW + path + "?t=" + System.currentTimeMillis()).openConnection();
        }
        h.setUseCaches(false);
        h.setRequestProperty("Cache-Control", "no-cache");
        return h;
    }
}
