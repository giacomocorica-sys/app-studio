package it.corica.servus;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.Intent;
import android.os.Build;
import android.os.IBinder;

/**
 * Tiene attiva l'app mentre l'accesso a Google avviene nel browser:
 * senza, Android "congela" l'app in secondo piano e il browser non riesce
 * a restituirle il codice di accesso (127.0.0.1 non risponde).
 */
public class SignInService extends Service {
    @Override
    @SuppressWarnings("deprecation")
    public int onStartCommand(Intent i, int flags, int id) {
        try {
            Notification.Builder b;
            if (Build.VERSION.SDK_INT >= 26) {
                NotificationChannel ch = new NotificationChannel("login", "Accesso", NotificationManager.IMPORTANCE_LOW);
                ((NotificationManager) getSystemService(NOTIFICATION_SERVICE)).createNotificationChannel(ch);
                b = new Notification.Builder(this, "login");
            } else b = new Notification.Builder(this);
            b.setSmallIcon(R.drawable.ic_notif).setContentTitle("Servus Deutsch").setContentText("Accesso a Google in corso…").setOngoing(true);
            startForeground(77, b.build());
        } catch (Exception ignored) { }
        return START_NOT_STICKY;
    }

    @Override public IBinder onBind(Intent i) { return null; }
}
