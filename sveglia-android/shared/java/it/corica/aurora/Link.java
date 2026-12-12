package it.corica.aurora;

import android.content.Context;

import com.google.android.gms.tasks.Tasks;
import com.google.android.gms.wearable.Node;
import com.google.android.gms.wearable.PutDataMapRequest;
import com.google.android.gms.wearable.PutDataRequest;
import com.google.android.gms.wearable.Wearable;

import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.concurrent.TimeUnit;

/** Comunicazione telefono ⇄ orologio (Wearable Data Layer). */
public final class Link {
    private Link() { }

    /** Invia un messaggio a tutti i dispositivi collegati (in un thread a parte). */
    public static void send(Context ctx, String path, String body) {
        final Context c = ctx.getApplicationContext();
        new Thread(() -> {
            try {
                List<Node> nodes = Tasks.await(Wearable.getNodeClient(c).getConnectedNodes(), 10, TimeUnit.SECONDS);
                byte[] b = body == null ? new byte[0] : body.getBytes(StandardCharsets.UTF_8);
                for (Node n : nodes) Wearable.getMessageClient(c).sendMessage(n.getId(), path, b);
            } catch (Exception ignored) { }
        }).start();
    }

    /** Salva un dato sincronizzato (arriva anche se l'altro dispositivo si collega dopo). */
    public static void put(Context ctx, String path, String json) {
        final Context c = ctx.getApplicationContext();
        PutDataMapRequest r = PutDataMapRequest.create(path);
        r.getDataMap().putString("json", json);
        r.getDataMap().putLong("t", System.currentTimeMillis());
        PutDataRequest req = r.asPutDataRequest().setUrgent();
        try { Wearable.getDataClient(c).putDataItem(req); } catch (Exception ignored) { }
    }

    public interface JsonCb { void got(String path, String json); }

    /** Legge i dati sincronizzati già presenti (es. al primo avvio). Callback sul thread principale. */
    public static void read(Context ctx, String path, boolean prefix, JsonCb cb) {
        final Context c = ctx.getApplicationContext();
        android.net.Uri u = android.net.Uri.parse("wear://*" + path);
        Wearable.getDataClient(c).getDataItems(u, prefix ? com.google.android.gms.wearable.DataClient.FILTER_PREFIX
                        : com.google.android.gms.wearable.DataClient.FILTER_LITERAL)
                .addOnSuccessListener(buf -> {
                    try {
                        for (com.google.android.gms.wearable.DataItem it : buf) {
                            String j = com.google.android.gms.wearable.DataMapItem.fromDataItem(it).getDataMap().getString("json");
                            if (j != null) cb.got(it.getUri().getPath(), j);
                        }
                    } finally { buf.release(); }
                });
    }

    public static String text(byte[] b) { return b == null ? "" : new String(b, StandardCharsets.UTF_8); }
}
