package it.corica.aurora;

import android.content.Context;
import android.content.SharedPreferences;

import org.json.JSONObject;

/** Impostazioni condivise tra telefono e orologio. */
public final class Cfg {
    public int sleepMin = 450;
    public int winBefore = 20;
    public int winAfter = 10;
    public int maxTime = 7 * 60 + 30;
    public boolean minTimeOn = false;
    public int minTime = 6 * 60;
    public int wakeMode = 1;
    public int wakeThresh = 20;
    public int stableMin = 15;
    public int onsetTimeout = 60;
    public int fallbackMargin = 20;
    public int sensitivity = 1;
    public boolean ramp = true;
    public int rampSec = 60;
    public int snoozeMin = 5;
    public boolean phoneBackup = true;
    public int backupDelay = 3;
    public boolean saver = false;
    public long stamp = 0;

    public static final String PATH = "/aurora/cfg";
    public static final String MSG_FIRED = "/aurora/fired";
    public static final String MSG_STOPPED = "/aurora/stopped";
    public static final String MSG_NIGHT_START = "/aurora/night-start";
    public static final String MSG_NIGHT_CANCEL = "/aurora/night-cancel";
    public static final String NIGHT_PREFIX = "/aurora/night/";
    public static final String UPDATE_BASE = "https://raw.githubusercontent.com/giacomocorica-sys/folio-releases/main/";

    public JSONObject toJson() {
        JSONObject j = new JSONObject();
        try {
            j.put("sleepMin", sleepMin).put("winBefore", winBefore).put("winAfter", winAfter)
                    .put("maxTime", maxTime).put("minTimeOn", minTimeOn).put("minTime", minTime)
                    .put("wakeMode", wakeMode).put("wakeThresh", wakeThresh).put("stableMin", stableMin)
                    .put("onsetTimeout", onsetTimeout).put("fallbackMargin", fallbackMargin)
                    .put("sensitivity", sensitivity).put("ramp", ramp).put("rampSec", rampSec)
                    .put("snoozeMin", snoozeMin).put("phoneBackup", phoneBackup).put("backupDelay", backupDelay)
                    .put("saver", saver).put("stamp", stamp);
        } catch (Exception ignored) { }
        return j;
    }

    public static Cfg fromJson(String s) {
        Cfg c = new Cfg();
        if (s == null || s.isEmpty()) return c;
        try {
            JSONObject j = new JSONObject(s);
            c.sleepMin = j.optInt("sleepMin", c.sleepMin);
            c.winBefore = j.optInt("winBefore", c.winBefore);
            c.winAfter = j.optInt("winAfter", c.winAfter);
            c.maxTime = j.optInt("maxTime", c.maxTime);
            c.minTimeOn = j.optBoolean("minTimeOn", c.minTimeOn);
            c.minTime = j.optInt("minTime", c.minTime);
            c.wakeMode = j.optInt("wakeMode", c.wakeMode);
            c.wakeThresh = j.optInt("wakeThresh", c.wakeThresh);
            c.stableMin = j.optInt("stableMin", c.stableMin);
            c.onsetTimeout = j.optInt("onsetTimeout", c.onsetTimeout);
            c.fallbackMargin = j.optInt("fallbackMargin", c.fallbackMargin);
            c.sensitivity = j.optInt("sensitivity", c.sensitivity);
            c.ramp = j.optBoolean("ramp", c.ramp);
            c.rampSec = j.optInt("rampSec", c.rampSec);
            c.snoozeMin = j.optInt("snoozeMin", c.snoozeMin);
            c.phoneBackup = j.optBoolean("phoneBackup", c.phoneBackup);
            c.backupDelay = j.optInt("backupDelay", c.backupDelay);
            c.saver = j.optBoolean("saver", c.saver);
            c.stamp = j.optLong("stamp", 0);
        } catch (Exception ignored) { }
        return c;
    }

    public SleepEngine.Params params() {
        SleepEngine.Params p = new SleepEngine.Params();
        p.sleepMin = sleepMin; p.winBefore = winBefore; p.winAfter = winAfter;
        p.maxTime = maxTime; p.minTimeOn = minTimeOn; p.minTime = minTime;
        p.wakeMode = wakeMode; p.wakeThresh = wakeThresh; p.stableMin = stableMin;
        p.onsetTimeout = onsetTimeout; p.fallbackMargin = fallbackMargin; p.sensitivity = sensitivity;
        return p;
    }

    private static SharedPreferences sp(Context c) { return c.getSharedPreferences("aurora", 0); }

    public static Cfg load(Context c) { return fromJson(sp(c).getString("cfg", null)); }

    public void save(Context c) { sp(c).edit().putString("cfg", toJson().toString()).apply(); }

    public static String hm(int minuteOfDay) {
        int m = ((minuteOfDay % 1440) + 1440) % 1440;
        return String.format(java.util.Locale.ITALY, "%02d:%02d", m / 60, m % 60);
    }

    public static String dur(int minutes) {
        return (minutes / 60) + " h " + String.format(java.util.Locale.ITALY, "%02d", minutes % 60) + " min";
    }

    public static final String[] WAKE_MODES = {
            "Ignora i risvegli",
            "Recupera il tempo passato sveglio",
            "Riparti da capo dopo il risveglio"};
    public static final String[] SENS = {"Bassa", "Media", "Alta"};
}
