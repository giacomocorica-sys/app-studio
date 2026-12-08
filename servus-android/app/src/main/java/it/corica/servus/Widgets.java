package it.corica.servus;

import android.app.AlarmManager;
import android.app.PendingIntent;
import android.appwidget.AppWidgetManager;
import android.content.BroadcastReceiver;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.Build;
import android.os.Bundle;
import android.text.SpannableStringBuilder;
import android.text.style.ForegroundColorSpan;
import android.text.style.StyleSpan;
import android.view.View;
import android.widget.RemoteViews;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.util.ArrayList;
import java.util.Calendar;
import java.util.List;

/** Widget della schermata Home (ripresi dalla versione 2.1 di Servus Deutsch). */
final class Widgets {
    static final String ACT_NEXT = "it.corica.servus.WIDGET_NEXT";
    static final String ACT_REFRESH = "it.corica.servus.WIDGET_REFRESH";
    static final String ACT_SPEAK = "it.corica.servus.WIDGET_SPEAK";
    static final String EXTRA_ACTION = "sd_action";
    static final String[] DN = {"Dom", "Lun", "Mar", "Mer", "Gio", "Ven", "Sab"};
    static final int IMM = Notif.IMM;

    private Widgets() { }

    static class State {
        int due, goal = 30, learned, streak, xp, wkWeek, wkDone;
        boolean hasData, wkAll;
        long nextDue = 0;
        List<String[]> tasks = new ArrayList<>();
        String today, wkTitle = "", wkNext = "";
    }

    static SharedPreferences prefs(Context c) { return c.getSharedPreferences("servus_widget", 0); }

    static JSONObject data(Context c) {
        try {
            String s = prefs(c).getString("data", null);
            if (s != null) return new JSONObject(s);
        } catch (Exception ignored) { }
        return new JSONObject();
    }

    static String dateLabel() {
        Calendar c = Calendar.getInstance();
        return DN[c.get(Calendar.DAY_OF_WEEK) - 1] + " " + c.get(Calendar.DAY_OF_MONTH) + "/" + (c.get(Calendar.MONTH) + 1);
    }

    static State state(Context c) {
        State s = new State();
        JSONObject d = data(c);
        s.today = Notif.key(Calendar.getInstance());
        Calendar y = Calendar.getInstance();
        y.add(Calendar.DAY_OF_MONTH, -1);
        String yk = Notif.key(y);
        s.hasData = d.has("goal");
        String last = d.optString("last", "");
        s.streak = (last.equals(s.today) || last.equals(yk)) ? d.optInt("streak", 0) : 0;
        s.xp = s.today.equals(d.optString("xpDay", "")) ? d.optInt("xp", 0) : 0;
        s.goal = Math.max(1, d.optInt("goal", 30));
        s.learned = d.optInt("learned", 0);
        long now = System.currentTimeMillis();
        JSONArray due = d.optJSONArray("due");
        if (due != null) {
            for (int i = 0; i < due.length(); i++) {
                long t = due.optLong(i) * 60000L;
                if (t > now) { if (s.nextDue == 0 || t < s.nextDue) s.nextDue = t; }
                else s.due++;
            }
        }
        JSONObject wk = d.optJSONObject("wk");
        if (wk != null) {
            s.wkWeek = wk.optInt("w", 0);
            s.wkDone = wk.optInt("d", 0);
            s.wkTitle = wk.optString("t", "");
            s.wkNext = wk.optString("n", "");
            s.wkAll = wk.optBoolean("all", false);
        }
        JSONArray days = d.optJSONArray("days");
        if (days != null) {
            for (int i = 0; i < days.length(); i++) {
                JSONObject day = days.optJSONObject(i);
                if (day == null || !s.today.equals(day.optString("k"))) continue;
                JSONArray tt = day.optJSONArray("T");
                if (tt == null) continue;
                for (int j = 0; j < tt.length(); j++) {
                    JSONArray t = tt.optJSONArray(j);
                    if (t != null) s.tasks.add(new String[]{t.optString(0), t.optString(1), t.optString(2)});
                }
            }
        }
        return s;
    }

    static void store(Context c, String json) {
        if (json.equals(prefs(c).getString("data", ""))) return;
        SharedPreferences.Editor e = prefs(c).edit().putString("data", json);
        try {
            JSONObject o = new JSONObject(json);
            e.putFloat("rate", (float) o.optDouble("rate", 0.9));
            e.putString("voice", o.optString("voice", ""));
        } catch (Exception ignored) { }
        e.apply();
        refreshAll(c);
    }

    static Class<?> classOf(String k) {
        if ("word".equals(k)) return WidgetWord.class;
        if ("mini".equals(k)) return WidgetMini.class;
        if ("wide".equals(k)) return WidgetWide.class;
        return WidgetToday.class;
    }

    static String installed(Context c) {
        AppWidgetManager m = AppWidgetManager.getInstance(c);
        StringBuilder sb = new StringBuilder();
        for (String k : new String[]{"today", "wide", "word", "mini"}) {
            int[] ids = m.getAppWidgetIds(new ComponentName(c, classOf(k)));
            if (ids != null && ids.length > 0) { if (sb.length() > 0) sb.append(','); sb.append(k); }
        }
        return sb.toString();
    }

    static boolean canPin(Context c) {
        if (Build.VERSION.SDK_INT < 26) return false;
        try { return AppWidgetManager.getInstance(c).isRequestPinAppWidgetSupported(); } catch (Exception e) { return false; }
    }

    static boolean pin(Context c, String k) {
        if (!canPin(c)) return false;
        try { return AppWidgetManager.getInstance(c).requestPinAppWidget(new ComponentName(c, classOf(k)), null, null); }
        catch (Exception e) { return false; }
    }

    static PendingIntent open(Context c, String action, int code) {
        Intent i = new Intent(c, MainActivity.class);
        i.setAction("it.corica.servus.OPEN." + code);
        if (action != null) i.putExtra(EXTRA_ACTION, action);
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
        return PendingIntent.getActivity(c, code, i, PendingIntent.FLAG_UPDATE_CURRENT | IMM);
    }

    static PendingIntent broadcast(Context c, Class<?> cls, String act, int code, String text) {
        Intent i = new Intent(c, cls);
        i.setAction(act);
        if (text != null) i.putExtra("text", text);
        return PendingIntent.getBroadcast(c, code, i, PendingIntent.FLAG_UPDATE_CURRENT | IMM);
    }

    static boolean handle(BroadcastReceiver r, Context c, Intent in) {
        String a = in != null ? in.getAction() : null;
        if (ACT_REFRESH.equals(a)) { refreshAll(c); return true; }
        if (ACT_NEXT.equals(a)) {
            prefs(c).edit().putInt("woff", prefs(c).getInt("woff", 0) + 1).apply();
            update(c, AppWidgetManager.getInstance(c), WidgetWord.class, null);
            return true;
        }
        if (ACT_SPEAK.equals(a)) {
            String t = in.getStringExtra("text");
            if (t != null && t.length() > 0) Speaker.say(c, t, r.goAsync());
            return true;
        }
        return false;
    }

    static int heightDp(AppWidgetManager m, int id, int def) {
        try {
            Bundle o = m.getAppWidgetOptions(id);
            int h = o != null ? o.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0) : 0;
            if (h <= 0 && o != null) h = o.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 0);
            return h > 0 ? h : def;
        } catch (Exception e) { return def; }
    }

    static void refreshAll(Context c) {
        AppWidgetManager m = AppWidgetManager.getInstance(c);
        if (m == null) return;
        update(c, m, WidgetToday.class, null);
        update(c, m, WidgetWide.class, null);
        update(c, m, WidgetMini.class, null);
        update(c, m, WidgetWord.class, null);
    }

    static void update(Context c, AppWidgetManager m, Class<?> cls, int[] ids) {
        if (ids == null) ids = m.getAppWidgetIds(new ComponentName(c, cls));
        if (ids == null || ids.length == 0) return;
        State s = cls == WidgetWord.class ? null : state(c);
        for (int id : ids) {
            try {
                RemoteViews v;
                if (cls == WidgetToday.class) {
                    int h = heightDp(m, id, 180);
                    v = h >= 170 ? today(c, s, h) : wide(c, s);
                } else if (cls == WidgetWide.class) v = wide(c, s);
                else if (cls == WidgetMini.class) v = mini(c, s);
                else v = word(c, heightDp(m, id, 110));
                m.updateAppWidget(id, v);
            } catch (Exception ignored) { }
        }
        scheduleRefresh(c, s);
    }

    static void scheduleRefresh(Context c, State s) {
        try {
            if (s == null) s = state(c);
            AppWidgetManager m = AppWidgetManager.getInstance(c);
            boolean any = false;
            for (Class<?> k : new Class<?>[]{WidgetToday.class, WidgetWide.class, WidgetMini.class, WidgetWord.class}) {
                int[] ids = m.getAppWidgetIds(new ComponentName(c, k));
                if (ids != null && ids.length > 0) any = true;
            }
            AlarmManager am = (AlarmManager) c.getSystemService(Context.ALARM_SERVICE);
            PendingIntent pi = broadcast(c, WidgetToday.class, ACT_REFRESH, 290, null);
            am.cancel(pi);
            if (!any) return;
            Calendar t = Calendar.getInstance();
            t.add(Calendar.DAY_OF_MONTH, 1);
            t.set(Calendar.HOUR_OF_DAY, 0);
            t.set(Calendar.MINUTE, 0);
            t.set(Calendar.SECOND, 20);
            t.set(Calendar.MILLISECOND, 0);
            long at = t.getTimeInMillis();
            if (s.nextDue > System.currentTimeMillis() && s.nextDue + 30000 < at) at = s.nextDue + 30000;
            am.set(AlarmManager.RTC, at, pi);
        } catch (Exception ignored) { }
    }

    static void setP(RemoteViews v, String t) { v.setTextViewText(R.id.w_week_p, t); }

    static void actions(Context c, RemoteViews v, State s, boolean withP) {
        if (s.hasData && s.wkWeek != 0) {
            if (!s.wkAll) {
                v.setTextViewText(R.id.w_week_t, "Settimana " + s.wkWeek + " · " + s.wkTitle);
                v.setTextViewText(R.id.w_week_s, "Continua: " + s.wkNext);
                if (withP) setP(v, s.wkDone + "/3");
            } else {
                v.setTextViewText(R.id.w_week_t, "Tutte le settimane completate ✓");
                v.setTextViewText(R.id.w_week_s, "Ripassa per non dimenticare");
                if (withP) setP(v, "▶");
            }
        } else {
            v.setTextViewText(R.id.w_week_t, "Continua la settimana");
            v.setTextViewText(R.id.w_week_s, "La prossima lezione da fare");
            if (withP) setP(v, "▶");
        }
        v.setTextViewText(R.id.w_btn_review, s.due > 0 ? "Ripasso · " + s.due : "Ripasso");
        v.setOnClickPendingIntent(R.id.w_root, open(c, "today", 201));
        v.setOnClickPendingIntent(R.id.w_week, open(c, "week", 204));
        v.setOnClickPendingIntent(R.id.w_btn_review, open(c, "review", 202));
        v.setOnClickPendingIntent(R.id.w_btn_quick, open(c, "quick", 203));
    }

    static RemoteViews mini(Context c, State s) {
        RemoteViews v = new RemoteViews(c.getPackageName(), R.layout.widget_mini);
        v.setTextViewText(R.id.m_streak, "🔥 " + s.streak);
        v.setTextViewText(R.id.m_xp, "⚡ " + s.xp + "/" + s.goal);
        v.setTextViewText(R.id.m_due, "🔁 " + s.due);
        v.setProgressBar(R.id.m_prog, 100, Math.min(100, s.xp * 100 / s.goal), false);
        v.setOnClickPendingIntent(R.id.m_root, open(c, s.due > 0 ? "review" : "today", 301));
        return v;
    }

    static RemoteViews today(Context c, State s, int h) {
        RemoteViews v = new RemoteViews(c.getPackageName(), R.layout.widget_today);
        v.setTextViewText(R.id.w_date, "Oggi · " + dateLabel());
        v.setTextViewText(R.id.w_streak, String.valueOf(s.streak));
        v.setTextViewText(R.id.w_streak_l, s.streak == 1 ? "giorno di fila" : "giorni di fila");
        v.setTextViewText(R.id.w_xp, s.xp + "/" + s.goal);
        v.setTextViewText(R.id.w_xp_l, s.xp >= s.goal ? "XP · obiettivo ✓" : "XP oggi");
        v.setTextViewText(R.id.w_due, String.valueOf(s.due));
        v.setTextViewText(R.id.w_due_l, "da ripassare");
        v.setProgressBar(R.id.w_prog, 100, Math.min(100, s.xp * 100 / s.goal), false);
        StringBuilder sb = new StringBuilder();
        for (String[] t : s.tasks) {
            boolean done = "1".equals(t[2]);
            if (sb.length() > 0) sb.append('\n');
            sb.append(done ? "✓ " : "○ ").append(t[0]).append(": ").append(t[1]);
        }
        if (sb.length() == 0) sb.append(s.hasData ? "Nessuna attività in programma oggi." : "Apri l'app una volta per collegare il widget.");
        v.setTextViewText(R.id.w_tasks, sb.toString());
        v.setViewVisibility(R.id.w_tasks, h < 240 ? View.GONE : View.VISIBLE);
        actions(c, v, s, true);
        return v;
    }

    static RemoteViews wide(Context c, State s) {
        RemoteViews v = new RemoteViews(c.getPackageName(), R.layout.widget_wide);
        v.setTextViewText(R.id.w_date, "Oggi · " + dateLabel());
        v.setTextViewText(R.id.w_streak, s.streak + (s.streak == 1 ? " giorno di fila" : " giorni di fila"));
        v.setTextViewText(R.id.w_xp, s.xp + "/" + s.goal + " XP" + (s.xp >= s.goal ? " ✓" : ""));
        v.setTextViewText(R.id.w_due, s.due + " da ripassare");
        v.setProgressBar(R.id.w_prog, 100, Math.min(100, s.xp * 100 / s.goal), false);
        actions(c, v, s, false);
        if (s.hasData && s.wkWeek > 0 && !s.wkAll) {
            v.setTextViewText(R.id.w_week_t, "Settimana " + s.wkWeek + " · " + s.wkDone + "/3");
            v.setTextViewText(R.id.w_week_s, "Continua: " + s.wkNext);
        }
        return v;
    }

    static String article(String g) {
        if ("m".equals(g)) return "der";
        if ("f".equals(g) || "p".equals(g)) return "die";
        if ("n".equals(g)) return "das";
        return "";
    }

    static CharSequence wordText(Context c, String w, String g) {
        String art = article(g);
        SpannableStringBuilder sb = new SpannableStringBuilder();
        if (art.length() > 0) {
            int col = c.getColor("m".equals(g) ? R.color.w_der : "n".equals(g) ? R.color.w_das : R.color.w_die);
            sb.append(art);
            sb.setSpan(new ForegroundColorSpan(col), 0, art.length(), 33);
            sb.append(' ');
        }
        int st = sb.length();
        sb.append(w);
        sb.setSpan(new StyleSpan(android.graphics.Typeface.BOLD), st, sb.length(), 33);
        return sb;
    }

    static List<String[]> words(Context c) {
        List<String[]> out = new ArrayList<>();
        JSONArray a = data(c).optJSONArray("words");
        if (a != null) {
            for (int i = 0; i < a.length(); i++) {
                JSONArray w = a.optJSONArray(i);
                if (w != null && w.optString(0).length() > 0)
                    out.add(new String[]{w.optString(0), w.optString(1), w.optString(2), w.optString(3), w.optString(4)});
            }
        }
        if (out.isEmpty()) {
            try (BufferedReader r = new BufferedReader(new InputStreamReader(c.getAssets().open("widget_words.txt"), "UTF-8"))) {
                String line;
                while ((line = r.readLine()) != null) {
                    String[] p = (line + "|||||").split("\\|", -1);
                    if (p[0].trim().length() > 0) out.add(new String[]{p[0], p[1], p[2], p[3], p[4]});
                }
            } catch (Exception ignored) { }
        }
        if (out.isEmpty()) out.add(new String[]{"Servus", "ciao (Austria, informale)", "", "Servus, wie geht's?", "Ciao, come va?"});
        return out;
    }

    static String[] wordOfDay(Context c) {
        List<String[]> l = words(c);
        long now = System.currentTimeMillis();
        long day = (now + Calendar.getInstance().getTimeZone().getOffset(now)) / 86400000L;
        int i = (int) ((day + prefs(c).getInt("woff", 0)) % l.size());
        if (i < 0) i += l.size();
        return l.get(i);
    }

    static RemoteViews word(Context c, int h) {
        String[] w = wordOfDay(c);
        RemoteViews v = new RemoteViews(c.getPackageName(), R.layout.widget_word);
        v.setTextViewText(R.id.k_word, wordText(c, w[0], w[2]));
        v.setTextViewText(R.id.k_it, w[1]);
        boolean ex = w[3].length() > 0 && h >= 150;
        v.setViewVisibility(R.id.k_ex, ex ? View.VISIBLE : View.GONE);
        if (ex) v.setTextViewText(R.id.k_ex, w[3] + (w[4].length() > 0 ? "\n" + w[4] : ""));
        String art = article(w[2]);
        v.setOnClickPendingIntent(R.id.k_root, open(c, "word:" + w[0], 401));
        v.setOnClickPendingIntent(R.id.k_next, broadcast(c, WidgetWord.class, ACT_NEXT, 402, null));
        String say = (art.isEmpty() ? "" : art + " ") + w[0] + (w[3].length() > 0 ? ". " + w[3] : "");
        v.setOnClickPendingIntent(R.id.k_say, broadcast(c, WidgetWord.class, ACT_SPEAK, 403, say));
        return v;
    }
}
