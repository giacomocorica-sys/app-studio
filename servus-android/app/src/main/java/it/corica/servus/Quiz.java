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

import org.json.JSONArray;
import org.json.JSONObject;

import java.util.ArrayList;
import java.util.Calendar;
import java.util.Collections;
import java.util.List;
import java.util.Random;

/**
 * Una domanda di ripasso direttamente nella notifica: tre risposte da toccare, senza aprire l'app.
 * Le notifiche compaiono anche sul Galaxy Watch, con gli stessi pulsanti.
 * Il mazzo arriva dalla pagina (quizDeck); i risultati tornano alla pagina (quizTake) e aggiornano il ripasso.
 */
public class Quiz extends BroadcastReceiver {
    static final String ACT_FIRE = "it.corica.servus.QUIZ";
    static final String ACT_ANS = "it.corica.servus.QUIZ_ANS";
    static final String ACT_NEXT = "it.corica.servus.QUIZ_NEXT";
    static final String CH = "quiz";
    static final int NID = 50;
    static final int IMM = Build.VERSION.SDK_INT >= 23 ? PendingIntent.FLAG_IMMUTABLE : 0;

    static SharedPreferences prefs(Context c) { return c.getSharedPreferences("servus_quiz", 0); }

    static void channel(Context c) {
        if (Build.VERSION.SDK_INT < 26) return;
        try {
            NotificationChannel ch = new NotificationChannel(CH, "Domanda di ripasso", NotificationManager.IMPORTANCE_DEFAULT);
            ch.setDescription("Una parola da ripassare con tre risposte da toccare");
            ((NotificationManager) c.getSystemService(Context.NOTIFICATION_SERVICE)).createNotificationChannel(ch);
        } catch (Exception ignored) { }
    }

    /** cfg: "1,9:30,13:30,19:30" (acceso, poi gli orari). */
    static void configure(Context c, String cfg) {
        prefs(c).edit().putString("cfg", cfg == null ? "" : cfg).apply();
        schedule(c);
    }

    static void setDeck(Context c, String json) {
        if (json == null) return;
        prefs(c).edit().putString("deck", json).apply();
    }

    static List<int[]> times(Context c) {
        List<int[]> r = new ArrayList<>();
        try {
            String[] p = prefs(c).getString("cfg", "").split(",");
            if (p.length < 2 || !"1".equals(p[0].trim())) return r;
            for (int i = 1; i < p.length && r.size() < 6; i++) {
                String[] hm = p[i].trim().split(":");
                if (hm.length == 2) r.add(new int[]{Integer.parseInt(hm[0]), Integer.parseInt(hm[1])});
            }
        } catch (Exception ignored) { }
        return r;
    }

    static PendingIntent fireIntent(Context c, int slot) {
        Intent i = new Intent(c, Quiz.class);
        i.setAction(ACT_FIRE);
        return PendingIntent.getBroadcast(c, 200 + slot, i, IMM | PendingIntent.FLAG_UPDATE_CURRENT);
    }

    static void schedule(Context c) {
        try {
            AlarmManager am = (AlarmManager) c.getSystemService(Context.ALARM_SERVICE);
            for (int s = 0; s < 6; s++) am.cancel(fireIntent(c, s));
            List<int[]> t = times(c);
            for (int s = 0; s < t.size(); s++) {
                Calendar k = Calendar.getInstance();
                k.set(Calendar.HOUR_OF_DAY, t.get(s)[0]);
                k.set(Calendar.MINUTE, t.get(s)[1]);
                k.set(Calendar.SECOND, 0);
                k.set(Calendar.MILLISECOND, 0);
                if (k.getTimeInMillis() <= System.currentTimeMillis() + 1000) k.add(Calendar.DAY_OF_MONTH, 1);
                // allarme non esatto: niente permessi speciali, va bene qualche minuto di ritardo
                if (Build.VERSION.SDK_INT >= 23) am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, k.getTimeInMillis(), fireIntent(c, s));
                else am.set(AlarmManager.RTC_WAKEUP, k.getTimeInMillis(), fireIntent(c, s));
            }
        } catch (Exception ignored) { }
    }

    /** Una carta a caso, evitando le ultime uscite. */
    static JSONObject pick(Context c) {
        try {
            JSONArray d = new JSONArray(prefs(c).getString("deck", "[]"));
            if (d.length() == 0) return null;
            String recent = prefs(c).getString("recent", "");
            Random rnd = new Random();
            JSONObject best = null;
            for (int n = 0; n < 12; n++) {
                JSONObject o = d.getJSONObject(rnd.nextInt(d.length()));
                best = o;
                if (!recent.contains("|" + o.optString("k") + "|")) break;
            }
            if (best != null) {
                String r = "|" + best.optString("k") + "|" + recent;
                prefs(c).edit().putString("recent", r.length() > 400 ? r.substring(0, 400) : r).apply();
            }
            return best;
        } catch (Exception e) { return null; }
    }

    static void ask(Context c) {
        JSONObject o = pick(c);
        if (o == null) return;
        try {
            channel(c);
            String k = o.optString("k"), a = o.optString("a");
            List<String> opts = new ArrayList<>();
            opts.add(a);
            JSONArray w = o.optJSONArray("o");
            for (int i = 0; w != null && i < w.length() && opts.size() < 3; i++) {
                String x = w.optString(i);
                if (!x.isEmpty() && !opts.contains(x)) opts.add(x);
            }
            Collections.shuffle(opts);
            Notification.Builder b = Build.VERSION.SDK_INT >= 26 ? new Notification.Builder(c, CH) : new Notification.Builder(c);
            b.setSmallIcon(R.drawable.ic_notif).setColor(0xFFC8102E).setAutoCancel(true)
                    .setContentTitle("🇦🇹 " + o.optString("t", "Come si dice?"))
                    .setContentText(o.optString("q"))
                    .setStyle(new Notification.BigTextStyle().bigText(o.optString("q")))
                    .setContentIntent(open(c));
            for (int i = 0; i < opts.size(); i++) {
                Intent in = new Intent(c, Quiz.class);
                in.setAction(ACT_ANS);
                in.putExtra("k", k);
                in.putExtra("pick", opts.get(i));
                in.putExtra("a", a);
                in.putExtra("q", o.optString("q"));
                in.putExtra("ex", o.optString("ex"));
                PendingIntent pi = PendingIntent.getBroadcast(c, 300 + i, in, IMM | PendingIntent.FLAG_UPDATE_CURRENT);
                b.addAction(new Notification.Action.Builder((android.graphics.drawable.Icon) null, opts.get(i), pi).build());
            }
            ((NotificationManager) c.getSystemService(Context.NOTIFICATION_SERVICE)).notify(NID, b.build());
        } catch (Exception ignored) { }
    }

    static PendingIntent open(Context c) {
        Intent i = new Intent(c, MainActivity.class);
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
        return PendingIntent.getActivity(c, 299, i, PendingIntent.FLAG_UPDATE_CURRENT | IMM);
    }

    static void answer(Context c, Intent in) {
        String k = in.getStringExtra("k"), pick = in.getStringExtra("pick"), a = in.getStringExtra("a");
        boolean ok = a != null && a.equals(pick);
        addResult(c, k, ok, "notifica");
        try {
            channel(c);
            Intent nx = new Intent(c, Quiz.class);
            nx.setAction(ACT_NEXT);
            PendingIntent pn = PendingIntent.getBroadcast(c, 310, nx, IMM | PendingIntent.FLAG_UPDATE_CURRENT);
            String ex = in.getStringExtra("ex");
            String body = (ok ? "Richtig! " : "Era: ") + a + (ex != null && !ex.isEmpty() ? "\n" + ex : "");
            Notification.Builder b = Build.VERSION.SDK_INT >= 26 ? new Notification.Builder(c, CH) : new Notification.Builder(c);
            b.setSmallIcon(R.drawable.ic_notif).setColor(ok ? 0xFF16A34A : 0xFFC8102E).setAutoCancel(true)
                    .setContentTitle(ok ? "✅ Giusto!" : "❌ Non era " + pick)
                    .setContentText(body).setStyle(new Notification.BigTextStyle().bigText(body))
                    .setContentIntent(open(c)).setOnlyAlertOnce(true)
                    .addAction(new Notification.Action.Builder((android.graphics.drawable.Icon) null, "Un'altra domanda", pn).build());
            if (Build.VERSION.SDK_INT >= 26) b.setTimeoutAfter(ok ? 15000 : 60000);
            ((NotificationManager) c.getSystemService(Context.NOTIFICATION_SERVICE)).notify(NID, b.build());
        } catch (Exception ignored) { }
    }

    /** Risultati in coda per la pagina: [{k, ok, t, src}] */
    static synchronized void addResult(Context c, String k, boolean ok, String src) {
        if (k == null || k.isEmpty()) return;
        try {
            JSONArray r = new JSONArray(prefs(c).getString("res", "[]"));
            JSONObject o = new JSONObject();
            o.put("k", k);
            o.put("ok", ok);
            o.put("t", System.currentTimeMillis());
            o.put("src", src);
            r.put(o);
            while (r.length() > 300) r.remove(0);
            prefs(c).edit().putString("res", r.toString()).apply();
        } catch (Exception ignored) { }
    }

    static synchronized String take(Context c) {
        String r = prefs(c).getString("res", "[]");
        prefs(c).edit().putString("res", "[]").apply();
        return r;
    }

    @Override
    public void onReceive(Context c, Intent in) {
        try {
            String a = in == null ? null : in.getAction();
            if (ACT_FIRE.equals(a)) { ask(c); schedule(c); }
            else if (ACT_ANS.equals(a)) answer(c, in);
            else if (ACT_NEXT.equals(a)) ask(c);
        } catch (Exception ignored) { }
    }
}
