package it.corica.servus;

import com.google.android.gms.wearable.MessageEvent;
import com.google.android.gms.wearable.WearableListenerService;

import org.json.JSONArray;
import org.json.JSONObject;

import java.nio.charset.StandardCharsets;

/** Riceve dall'orologio i risultati del ripasso e li mette in coda per la pagina. */
public class WearService extends WearableListenerService {
    @Override
    public void onMessageReceived(MessageEvent m) {
        if (!"/risultati".equals(m.getPath())) return;
        try {
            JSONArray a = new JSONArray(new String(m.getData(), StandardCharsets.UTF_8));
            for (int i = 0; i < a.length(); i++) {
                JSONObject o = a.getJSONObject(i);
                Quiz.addResult(this, o.optString("k"), o.optBoolean("ok"), "orologio");
            }
            MainActivity live = MainActivity.live;
            if (live != null && live.web != null)
                live.runOnUiThread(() -> live.web.evaluateJavascript("window.quizPull&&quizPull()", null));
        } catch (Exception ignored) { }
    }
}
