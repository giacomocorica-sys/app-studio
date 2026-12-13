package it.corica.servus;

import android.app.AlarmManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.Build;
import android.os.SystemClock;

import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.text.SimpleDateFormat;
import java.util.Calendar;
import java.util.Date;
import java.util.Iterator;
import java.util.Locale;
import java.util.concurrent.TimeUnit;

/**
 * Compiti di Nikolina: controlla ogni ~15 minuti il database della «Lernkontrolle» e avvisa
 * quando lei invia o aggiorna un compito, quando lo valuta, e ricorda i ripassi e le scadenze.
 */
public class NkWatch extends BroadcastReceiver {
    static final String ACT = "it.corica.servus.NKCHECK";
    static final String CH = "nikolina";
    static final int IMM = Build.VERSION.SDK_INT >= 23 ? PendingIntent.FLAG_IMMUTABLE : 0;
    static final String[] EVERY = {"", "ogni giorno", "ogni 2 giorni", "ogni 3 giorni", "", "", "", "una volta a settimana"};

    static SharedPreferences prefs(Context c) { return c.getSharedPreferences("servus_nk", 0); }

    /** Chiamato dalla pagina quando ci si collega o scollega (url vuoto = scollegato). */
    static void configure(Context c, String url, String key) {
        SharedPreferences.Editor e = prefs(c).edit();
        if (url == null || url.isEmpty() || key == null || key.length() < 24) {
            e.remove("url").remove("key").remove("seen").remove("rem").apply();
            cancel(c);
            return;
        }
        boolean changed = !url.equals(prefs(c).getString("url", "")) || !key.equals(prefs(c).getString("key", ""));
        e.putString("url", url).putString("key", key);
        if (changed) e.remove("seen").remove("rem").putBoolean("init", false);
        e.apply();
        schedule(c);
        checkAsync(c);
    }

    static PendingIntent pi(Context c) {
        Intent i = new Intent(c, NkWatch.class);
        i.setAction(ACT);
        return PendingIntent.getBroadcast(c, 301, i, IMM | PendingIntent.FLAG_UPDATE_CURRENT);
    }

    static void cancel(Context c) {
        try { ((AlarmManager) c.getSystemService(Context.ALARM_SERVICE)).cancel(pi(c)); } catch (Exception ignored) { }
    }

    static void schedule(Context c) {
        try {
            if (prefs(c).getString("key", "").isEmpty()) return;
            AlarmManager am = (AlarmManager) c.getSystemService(Context.ALARM_SERVICE);
            am.setInexactRepeating(AlarmManager.ELAPSED_REALTIME_WAKEUP,
                    SystemClock.elapsedRealtime() + 60_000L, AlarmManager.INTERVAL_FIFTEEN_MINUTES, pi(c));
        } catch (Exception ignored) { }
    }

    static void checkAsync(Context c) {
        final Context app = c.getApplicationContext();
        new Thread(() -> check(app)).start();
    }

    @Override
    public void onReceive(Context c, Intent in) {
        if (in != null && ACT.equals(in.getAction())) {
            final PendingResult pr = goAsync();
            final Context app = c.getApplicationContext();
            new Thread(() -> { try { check(app); } finally { pr.finish(); } }).start();
        } else {
            schedule(c);
        }
    }

    // ---------------------------------------------------------------- logica
    static String day(Calendar c) { return new SimpleDateFormat("yyyy-MM-dd", Locale.US).format(c.getTime()); }

    static Calendar parse(String s) {
        try {
            Calendar c = Calendar.getInstance();
            c.setTime(new SimpleDateFormat("yyyy-MM-dd", Locale.US).parse(s));
            c.set(Calendar.HOUR_OF_DAY, 12);
            return c;
        } catch (Exception e) { return null; }
    }

    static String nice(String s) {
        Calendar c = parse(s);
        if (c == null) return s;
        return new SimpleDateFormat("EEE d MMM", Locale.ITALIAN).format(c.getTime());
    }

    static boolean planDay(JSONObject p, String today) {
        String start = p.optString("start", ""), due = p.optString("due", "");
        if (start.isEmpty() || due.isEmpty() || today.compareTo(start) < 0) return false;
        if (today.compareTo(due) > 0) return true; // scaduto: ripassa comunque
        Calendar a = parse(start), b = parse(today);
        if (a == null || b == null) return false;
        long d = TimeUnit.MILLISECONDS.toDays(b.getTimeInMillis() - a.getTimeInMillis() + 3_600_000L);
        int ev = Math.max(1, p.optInt("every", 1));
        return d % ev == 0;
    }

    static long num(Object o) {
        if (o instanceof Number) return ((Number) o).longValue();
        if (Boolean.TRUE.equals(o)) return 1;
        return 0;
    }

    static void check(Context c) {
        SharedPreferences sp = prefs(c);
        String url = sp.getString("url", ""), key = sp.getString("key", "");
        if (url.isEmpty() || key.length() < 24) return;
        JSONObject pk;
        HttpURLConnection h = null;
        try {
            h = (HttpURLConnection) new URL(url + "/c/" + key + "/pk.json").openConnection();
            h.setConnectTimeout(15000);
            h.setReadTimeout(30000);
            if (h.getResponseCode() != 200) return;
            ByteArrayOutputStream bo = new ByteArrayOutputStream();
            try (InputStream is = h.getInputStream()) {
                byte[] buf = new byte[8192];
                int n;
                while ((n = is.read(buf)) > 0) bo.write(buf, 0, n);
            }
            String s = new String(bo.toByteArray(), StandardCharsets.UTF_8).trim();
            pk = s.equals("null") ? new JSONObject() : new JSONObject(s);
        } catch (Exception e) {
            return;
        } finally {
            if (h != null) h.disconnect();
        }
        try {
            JSONObject seen = new JSONObject(sp.getString("seen", "{}"));
            JSONObject rem = new JSONObject(sp.getString("rem", "{}"));
            boolean init = sp.getBoolean("init", false);
            Calendar now = Calendar.getInstance();
            String today = day(now);
            int hour = now.get(Calendar.HOUR_OF_DAY);

            Iterator<String> it = pk.keys();
            while (it.hasNext()) {
                String id = it.next();
                JSONObject p = pk.optJSONObject(id);
                if (p == null) continue;
                String title = p.optString("title", "Compito");
                int nid = 4000 + (id.hashCode() & 0xFFF);
                long sent = p.optLong("sent", p.optLong("created", 0));
                JSONObject v = p.optJSONObject("verdict");
                long vts = v != null ? v.optLong("ts", 0) : 0;

                // 1) nuovo compito o compito aggiornato (una notifica per invio, non per parola)
                long seenSent = seen.optLong(id + ":s", 0);
                if (sent > seenSent) {
                    if (init) {
                        int n = p.optJSONArray("items") != null ? p.optJSONArray("items").length()
                                : (p.optJSONObject("items") != null ? p.optJSONObject("items").length() : 0);
                        int ev = Math.max(1, Math.min(7, p.optInt("every", 1)));
                        String ripasso = EVERY[ev].isEmpty() ? "ogni " + ev + " giorni" : EVERY[ev];
                        String body = "«" + title + "» · " + n + (n == 1 ? " elemento" : " elementi")
                                + "\nRipasso: " + ripasso + "\nVerifica entro " + nice(p.optString("due", ""))
                                + (p.optString("note", "").isEmpty() ? "" : "\n💬 " + p.optString("note", ""));
                        show(c, nid, seenSent == 0 ? "💌 Nikolina ti ha dato nuovi compiti" : "💌 Nikolina ha aggiornato un compito", body);
                    }
                    seen.put(id + ":s", sent);
                }
                // 2) giudizio sulla verifica
                if (vts > seen.optLong(id + ":v", 0)) {
                    if (init) {
                        boolean ok = v.optBoolean("ok", false);
                        String body = "«" + title + "»" + (ok ? ": superato!" : ": da ripetere entro " + nice(p.optString("due", "")))
                                + (v.optString("note", "").isEmpty() ? "" : "\n💬 " + v.optString("note", ""));
                        show(c, nid + 1, ok ? "✅ Nikolina: verifica superata" : "🔁 Nikolina: da ripetere", body);
                    }
                    seen.put(id + ":v", vts);
                }
                // 3) promemoria del giorno
                if (v != null && v.optBoolean("ok", false)) continue;
                long lastTest = 0;
                JSONObject ts = p.optJSONObject("tests");
                if (ts != null) {
                    Iterator<String> ti = ts.keys();
                    while (ti.hasNext()) {
                        JSONObject t = ts.optJSONObject(ti.next());
                        if (t != null) lastTest = Math.max(lastTest, t.optLong("ts", 0));
                    }
                }
                boolean waiting = "submitted".equals(p.optString("status")) && lastTest > vts;
                if (waiting) continue;
                long lastV = (v != null && !v.optBoolean("ok", false)) ? vts : 0;
                JSONObject rv = p.optJSONObject("reviews");
                long rt = rv != null ? num(rv.opt(today)) : 0;
                boolean reviewedToday = rt > 0 && (rt == 1 ? lastV == 0 : rt > lastV);
                String due = p.optString("due", "");
                if (due.equals(today) && hour >= 12 && !rem.has("d:" + id + ":" + today)) {
                    show(c, nid + 2, "📝 Oggi scade la verifica di Nikolina", "«" + title + "»: " + (reviewedToday ? "fai la verifica" : "ripassa e fai la verifica") + " entro stasera.");
                    rem.put("d:" + id + ":" + today, 1);
                } else if (!reviewedToday && planDay(p, today) && hour >= 18 && !rem.has("r:" + id + ":" + today)) {
                    boolean late = today.compareTo(due) > 0;
                    show(c, nid + 3, late ? "⏰ Compito di Nikolina scaduto" : "📖 Oggi c'è da ripassare",
                            "«" + title + "»" + (late ? ": la verifica era entro " + nice(due) + "." : " · verifica entro " + nice(due) + "."));
                    rem.put("r:" + id + ":" + today, 1);
                }
            }
            // pulizia promemoria vecchi
            Iterator<String> ri = rem.keys();
            java.util.List<String> old = new java.util.ArrayList<>();
            while (ri.hasNext()) { String k = ri.next(); if (!k.endsWith(today)) old.add(k); }
            for (String k : old) rem.remove(k);
            sp.edit().putString("seen", seen.toString()).putString("rem", rem.toString()).putBoolean("init", true).apply();
        } catch (Exception ignored) { }
    }

    @SuppressWarnings("deprecation")
    static void show(Context c, int id, String title, String body) {
        try {
            NotificationManager nm = (NotificationManager) c.getSystemService(Context.NOTIFICATION_SERVICE);
            if (Build.VERSION.SDK_INT >= 26) {
                NotificationChannel ch = new NotificationChannel(CH, "Compiti di Nikolina", NotificationManager.IMPORTANCE_HIGH);
                ch.setDescription("Nuovi compiti, giudizi e promemoria dalla Lernkontrolle di Nikolina");
                nm.createNotificationChannel(ch);
            }
            Intent i = new Intent(c, MainActivity.class);
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
            i.putExtra(Widgets.EXTRA_ACTION, "nk");
            PendingIntent pi = PendingIntent.getActivity(c, id, i, PendingIntent.FLAG_UPDATE_CURRENT | IMM);
            Notification.Builder b = Build.VERSION.SDK_INT >= 26 ? new Notification.Builder(c, CH) : new Notification.Builder(c);
            String first = body.indexOf('\n') >= 0 ? body.substring(0, body.indexOf('\n')) : body;
            b.setSmallIcon(R.drawable.ic_notif).setContentTitle(title).setContentText(first)
                    .setStyle(new Notification.BigTextStyle().bigText(body)).setAutoCancel(true)
                    .setContentIntent(pi).setColor(0xFFBE185D);
            if (Build.VERSION.SDK_INT < 26) b.setPriority(Notification.PRIORITY_HIGH);
            nm.notify(id, b.build());
        } catch (Exception ignored) { }
    }
}
