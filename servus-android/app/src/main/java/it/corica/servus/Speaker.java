package it.corica.servus;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.speech.tts.TextToSpeech;
import android.speech.tts.UtteranceProgressListener;
import android.speech.tts.Voice;
import android.widget.Toast;

import java.util.Locale;

/** Pronuncia la parola del giorno dal widget, senza aprire l'app. */
final class Speaker implements TextToSpeech.OnInitListener {
    final Context c;
    final String text;
    final BroadcastReceiver.PendingResult pr;
    final Handler h = new Handler(Looper.getMainLooper());
    TextToSpeech tts;
    boolean finished;

    private Speaker(Context c, String text, BroadcastReceiver.PendingResult pr) { this.c = c; this.text = text; this.pr = pr; }

    static void say(Context ctx, String text, BroadcastReceiver.PendingResult pr) {
        Speaker s = new Speaker(ctx.getApplicationContext(), text, pr);
        try {
            String eng = s.c.getSharedPreferences("servus_notif", 0).getString("engine", "");
            s.tts = eng.length() > 0 ? new TextToSpeech(s.c, s, eng) : new TextToSpeech(s.c, s);
            s.h.postDelayed(s::end, 9000);
        } catch (Exception e) { s.end(); }
    }

    void end() {
        if (finished) return;
        finished = true;
        try { if (tts != null) { tts.stop(); tts.shutdown(); } } catch (Exception ignored) { }
        try { if (pr != null) pr.finish(); } catch (Exception ignored) { }
    }

    void fail() {
        h.post(() -> { try { Toast.makeText(c, "Voce tedesca non disponibile: apri l'app per configurarla", Toast.LENGTH_SHORT).show(); } catch (Exception ignored) { } });
        end();
    }

    @Override
    public void onInit(int st) {
        try {
            if (st != TextToSpeech.SUCCESS) { fail(); return; }
            int r = tts.setLanguage(new Locale("de", "AT"));
            if (r < 0) r = tts.setLanguage(Locale.GERMANY);
            if (r < 0) { fail(); return; }
            float rate = 0.9f;
            try { rate = c.getSharedPreferences("servus_widget", 0).getFloat("rate", 0.9f); } catch (Exception ignored) { }
            if (rate <= 0.2f || rate >= 3f) rate = 0.9f;
            tts.setSpeechRate(rate);
            String vn = c.getSharedPreferences("servus_widget", 0).getString("voice", "");
            if (vn.length() > 0 && tts.getVoices() != null) {
                for (Voice v : tts.getVoices()) {
                    if (vn.equals(v.getName()) && (!v.isNetworkConnectionRequired() || Bridge.online(c))) { tts.setVoice(v); break; }
                }
            }
            tts.setOnUtteranceProgressListener(new UtteranceProgressListener() {
                @Override public void onStart(String id) { }
                @Override public void onDone(String id) { h.post(Speaker.this::end); }
                @Override @Deprecated public void onError(String id) { h.post(Speaker.this::end); }
            });
            tts.speak(text, TextToSpeech.QUEUE_FLUSH, null, "w");
        } catch (Exception e) { fail(); }
    }
}
