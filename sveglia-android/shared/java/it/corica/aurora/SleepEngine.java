package it.corica.aurora;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/**
 * Logica della notte, senza dipendenze Android (si può provare sul computer).
 * Riceve un'epoca al minuto (movimento + battito) e decide quando suonare.
 */
public final class SleepEngine {

    public static final long MIN = 60_000L;

    // Stati di ogni minuto
    public static final char PRE = '-';   // ancora sveglio, prima di addormentarsi
    public static final char WAKE = 'W';  // sveglio durante la notte
    public static final char LIGHT = 'L'; // sonno leggero / REM
    public static final char DEEP = 'D';  // sonno profondo

    /** Impostazioni usate dal motore (copiate da Cfg). */
    public static final class Params {
        public int sleepMin = 450;        // ore di sonno desiderate, in minuti
        public int winBefore = 20;        // finestra: minuti prima dell'obiettivo
        public int winAfter = 10;         // finestra: minuti dopo l'obiettivo
        public int maxTime = 7 * 60 + 30; // orario massimo (minuti dalla mezzanotte)
        public boolean minTimeOn = false;
        public int minTime = 6 * 60;      // orario minimo
        public int wakeMode = 1;          // 0 ignora, 1 recupera il tempo sveglio, 2 riparte da capo
        public int wakeThresh = 20;       // minuti di veglia per contare un risveglio lungo
        public int stableMin = 15;        // minuti fermo e calmo per dire "addormentato"
        public int onsetTimeout = 60;     // se non rilevo l'addormentamento entro…
        public int fallbackMargin = 20;   // …uso andata a letto + questo margine
        public int sensitivity = 1;       // 0 bassa, 1 media, 2 alta
    }

    /** Un minuto di dati. hr <= 0 = battito non disponibile. */
    public static final class Epoch {
        public final long t; public final float act; public final float hr; public final float hrSd;
        public Epoch(long t, float act, float hr, float hrSd) { this.t = t; this.act = act; this.hr = hr; this.hrSd = hrSd; }
    }

    public interface Clock { int minuteOfDay(long t); }

    private final Params p;
    private final Clock clock;
    public final long bedTime;
    public final long maxAt;      // istante dell'orario massimo
    public final long minAt;      // istante dell'orario minimo (o 0)

    private final List<Epoch> epochs = new ArrayList<>();
    private final StringBuilder stages = new StringBuilder();
    private final List<Float> sleepHr = new ArrayList<>();
    private final List<Float> sleepSd = new ArrayList<>();
    private final List<Float> preHr = new ArrayList<>();

    public long onset = 0;            // istante in cui mi sono addormentato
    public boolean onsetFallback = false;
    private long stillRunStart = 0;   // inizio della serie di minuti calmi
    private int stillRun = 0;
    private int wakeRun = 0;
    private long wakeRunStart = 0;
    private boolean inLongWake = false;
    public int longWakes = 0;
    public long awakeExtra = 0;       // tempo sveglio da recuperare (modalità 1)
    public long awakeTotal = 0;       // minuti svegli dopo l'addormentamento
    public String reason = null;      // perché ha suonato
    public long firedAt = 0;

    public SleepEngine(Params p, long bedTime, Clock clock) {
        this.p = p; this.bedTime = bedTime; this.clock = clock;
        this.maxAt = nextAt(bedTime, p.maxTime, clock);
        long gap = ((p.maxTime - p.minTime) % 1440 + 1440) % 1440;
        this.minAt = p.minTimeOn ? maxAt - gap * MIN : 0;
    }

    /** Prossimo istante (dopo t) con quell'orario del giorno. */
    public static long nextAt(long t, int minuteOfDay, Clock c) {
        long base = (t / MIN) * MIN;
        int now = c.minuteOfDay(base);
        int d = ((minuteOfDay - now) % 1440 + 1440) % 1440;
        if (d == 0) d = 1440;
        return base + d * MIN;
    }

    // Soglie in base alla sensibilità
    private float stillThr() { return new float[]{0.05f, 0.08f, 0.12f}[clamp(p.sensitivity)]; }
    private float wakeActThr() { return new float[]{0.9f, 0.6f, 0.4f}[clamp(p.sensitivity)]; }
    private float lightHrDelta() { return new float[]{6f, 4f, 3f}[clamp(p.sensitivity)]; }
    private static int clamp(int s) { return Math.max(0, Math.min(2, s)); }

    public boolean asleep() { return onset > 0; }

    /** Istante obiettivo (0 se non ancora addormentato). */
    public long target() {
        if (onset == 0) return 0;
        return onset + p.sleepMin * MIN + (p.wakeMode == 1 ? awakeExtra : 0);
    }
    public long winStart() {
        long t = target(); if (t == 0) return 0;
        long s = t - p.winBefore * MIN;
        if (minAt > 0) s = Math.max(s, minAt);
        return Math.min(s, maxAt);
    }
    public long winEnd() {
        long t = target(); if (t == 0) return maxAt;
        return Math.min(t + p.winAfter * MIN, maxAt);
    }

    public String stages() { return stages.toString(); }
    public int epochCount() { return epochs.size(); }

    public float avgSleepHr() {
        if (sleepHr.isEmpty()) return 0;
        float s = 0; for (float h : sleepHr) s += h; return s / sleepHr.size();
    }

    /**
     * Aggiunge un minuto. Restituisce true se è ora di suonare
     * (il motivo è in {@link #reason}).
     */
    public boolean add(Epoch e) {
        epochs.add(e);
        char st = classify(e);
        stages.append(st);
        if (reason != null) return false;

        long t = e.t + MIN; // fine del minuto

        if (t >= maxAt) return fire(t, "orario massimo");

        if (onset == 0 && t - bedTime >= p.onsetTimeout * MIN) {
            onset = bedTime + p.fallbackMargin * MIN;
            onsetFallback = true;
        }
        if (onset == 0) return false;

        boolean beforeMin = minAt > 0 && t < minAt;
        if (beforeMin) return false;
        if (t >= winEnd()) return fire(t, target() > 0 && winEnd() < maxAt ? "fine della finestra" : "orario massimo");
        if (t >= winStart() && (st == LIGHT || st == WAKE)) return fire(t, st == WAKE ? "eri già sveglio" : "sonno leggero");
        return false;
    }

    private boolean fire(long t, String why) { reason = why; firedAt = t; return true; }

    private char classify(Epoch e) {
        boolean still = e.act < stillThr();
        boolean hrOk = e.hr > 0;

        if (onset == 0) {
            if (hrOk && preHr.size() < 10) preHr.add(e.hr);
            float rest = median(preHr);
            boolean calm = still && (!hrOk || rest == 0 || e.hr <= rest + 2);
            if (calm) {
                if (stillRun == 0) stillRunStart = e.t;
                stillRun++;
                if (hrOk) { sleepHr.add(e.hr); sleepSd.add(e.hrSd); }
                if (stillRun >= p.stableMin) {
                    onset = stillRunStart;
                    // i minuti calmi già registrati diventano sonno leggero
                    for (int i = stages.length() - (stillRun - 1); i < stages.length(); i++) if (i >= 0) stages.setCharAt(i, LIGHT);
                    return LIGHT;
                }
            } else {
                // la serie è interrotta: scarto i battiti raccolti come "sonno"
                for (int i = 0; i < stillRun && !sleepHr.isEmpty(); i++) {
                    if (!sleepHr.isEmpty()) sleepHr.remove(sleepHr.size() - 1);
                    if (!sleepSd.isEmpty()) sleepSd.remove(sleepSd.size() - 1);
                }
                stillRun = 0;
            }
            return PRE;
        }

        float refHr = median(sleepHr);
        float refSd = median(sleepSd);
        boolean awake = e.act >= wakeActThr() || (hrOk && refHr > 0 && e.hr > refHr + 12 && !still);
        char st;
        if (awake) st = WAKE;
        else if (!still || (hrOk && refHr > 0 && e.hr > refHr + lightHrDelta()) || (hrOk && refSd > 0 && e.hrSd > refSd * 1.6f)) st = LIGHT;
        else if (!hrOk) st = stillRunNow() >= 10 ? DEEP : LIGHT;
        else st = (e.hr <= refHr + 1 && e.hrSd <= Math.max(refSd, 0.8f)) ? DEEP : LIGHT;

        if (st == WAKE) {
            if (wakeRun == 0) wakeRunStart = e.t;
            wakeRun++;
            awakeTotal++;
            if (wakeRun >= p.wakeThresh && !inLongWake) inLongWake = true;
            stillRun = 0;
        } else {
            if (st == DEEP || still) stillRun++; else stillRun = 0;
            if (inLongWake) {
                // fine del risveglio lungo: ci si è riaddormentati?
                if (stillRun >= Math.min(p.stableMin, 10)) {
                    long dur = (e.t - wakeRunStart);
                    longWakes++;
                    if (p.wakeMode == 1) awakeExtra += dur;
                    else if (p.wakeMode == 2) { onset = e.t - (stillRun - 1) * MIN; awakeExtra = 0; }
                    inLongWake = false;
                    wakeRun = 0;
                }
            } else wakeRun = 0;
            if (hrOk && st != WAKE) { sleepHr.add(e.hr); sleepSd.add(e.hrSd); if (sleepHr.size() > 240) { sleepHr.remove(0); sleepSd.remove(0); } }
        }
        return st;
    }

    private int stillRunNow() { return stillRun; }

    /** Durante un risveglio lungo ancora in corso la finestra resta valida. */
    public boolean inLongWake() { return inLongWake; }

    static float median(List<Float> l) {
        if (l.isEmpty()) return 0;
        float[] a = new float[l.size()];
        for (int i = 0; i < a.length; i++) a[i] = l.get(i);
        Arrays.sort(a);
        return a[a.length / 2];
    }
}
