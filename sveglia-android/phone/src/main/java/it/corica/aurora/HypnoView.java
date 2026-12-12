package it.corica.aurora;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.view.View;

/** Ipnogramma semplice: una barra per minuto, più in basso = sonno più profondo. */
public final class HypnoView extends View {
    private final String st;
    private final Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final float winA, winB; // finestra in frazione (0..1), -1 se assente

    public HypnoView(Context c, String stages, float winA, float winB) {
        super(c);
        this.st = stages == null ? "" : stages;
        this.winA = winA; this.winB = winB;
    }

    @Override protected void onMeasure(int w, int h) {
        int width = MeasureSpec.getSize(w);
        setMeasuredDimension(width, (int) (64 * getResources().getDisplayMetrics().density));
    }

    @Override protected void onDraw(Canvas c) {
        int n = st.length();
        float W = getWidth(), H = getHeight();
        p.setColor(Color.parseColor("#241A45"));
        c.drawRoundRect(0, 0, W, H, 16, 16, p);
        if (n == 0) return;
        if (winA >= 0 && winB > winA) {
            p.setColor(Color.parseColor("#3D2F1A"));
            c.drawRect(winA * W, 0, winB * W, H, p);
        }
        float bw = W / n;
        for (int i = 0; i < n; i++) {
            char ch = st.charAt(i);
            float top; int col;
            switch (ch) {
                case 'W': top = 0.10f; col = Color.parseColor("#FF7A7A"); break;
                case 'L': top = 0.40f; col = Color.parseColor("#9C8CFF"); break;
                case 'D': top = 0.70f; col = Color.parseColor("#4B3BCF"); break;
                default: top = 0.85f; col = Color.parseColor("#55506E");
            }
            p.setColor(col);
            c.drawRect(i * bw, top * H, (i + 1) * bw + 0.5f, H, p);
        }
    }
}
