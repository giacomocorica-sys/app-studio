package it.corica.anestesia.wear;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;

/** Avvio immediato dal riquadro: fa partire il cronometro e apre la schermata. */
public class AvviaActivity extends Activity {
    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        boolean wasOn = Rcp.get(this).on;
        Rcp.start(this);
        if (!wasOn) RcpService.vibrate(this, RcpService.VIB_TOCCO);
        startActivity(new Intent(this, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP));
        finish();
    }
}
