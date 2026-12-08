package it.corica.anestesia.wear;

import android.content.Context;
import android.content.res.ColorStateList;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

/** Piccoli mattoni dell'interfaccia, costruita in codice per lo schermo rotondo. */
final class Ui {
    static final int ROSSO = 0xFFD32F2F, GIALLO = 0xFFFFC400, VERDE = 0xFF2E7D32, TEAL = 0xFF0B4F5C,
            VIOLA = 0xFF6A1B9A, GRIGIO = 0xFF37474F, BLU = 0xFF1565C0, TESTO = 0xFFFFFFFF, TENUE = 0xFFA7B6BB;

    static int dp(Context c, float v) {
        return Math.round(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, c.getResources().getDisplayMetrics()));
    }

    static TextView text(Context c, String s, float sp, int color, boolean bold) {
        TextView t = new TextView(c);
        t.setText(s);
        t.setTextSize(TypedValue.COMPLEX_UNIT_SP, sp);
        t.setTextColor(color);
        t.setGravity(Gravity.CENTER);
        if (bold) t.setTypeface(Typeface.create("sans-serif-condensed", Typeface.BOLD));
        return t;
    }

    static GradientDrawable round(int color, float radiusPx) {
        GradientDrawable g = new GradientDrawable();
        g.setColor(color);
        g.setCornerRadius(radiusPx);
        return g;
    }

    static TextView button(Context c, String label, int bg, int fg, View.OnClickListener l) {
        TextView b = text(c, label, 16, fg, true);
        b.setBackground(new RippleDrawable(ColorStateList.valueOf(0x55FFFFFF), round(bg, dp(c, 26)), null));
        b.setMinHeight(dp(c, 52));
        b.setPadding(dp(c, 8), dp(c, 6), dp(c, 8), dp(c, 6));
        b.setClickable(true);
        b.setFocusable(false);
        b.setOnClickListener(l);
        return b;
    }

    static LinearLayout row(Context c, View... vs) {
        LinearLayout r = new LinearLayout(c);
        r.setOrientation(LinearLayout.HORIZONTAL);
        for (int i = 0; i < vs.length; i++) {
            LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1);
            if (i > 0) p.leftMargin = dp(c, 6);
            r.addView(vs[i], p);
        }
        return r;
    }

    static LinearLayout column(Context c) {
        LinearLayout l = new LinearLayout(c);
        l.setOrientation(LinearLayout.VERTICAL);
        l.setGravity(Gravity.CENTER_HORIZONTAL);
        return l;
    }

    /** Colonna scorrevole con margini adatti allo schermo rotondo; la corona/ghiera la fa scorrere. */
    static ScrollView scroller(Context c, LinearLayout content) {
        ScrollView sv = new ScrollView(c);
        sv.setFillViewport(true);
        sv.setVerticalScrollBarEnabled(true);
        sv.setFocusable(true);
        sv.setFocusableInTouchMode(true);
        int side = Math.round(c.getResources().getDisplayMetrics().widthPixels * 0.11f);
        content.setPadding(side, dp(c, 26), side, dp(c, 48));
        sv.addView(content, new ScrollView.LayoutParams(ScrollView.LayoutParams.MATCH_PARENT, ScrollView.LayoutParams.WRAP_CONTENT));
        return sv;
    }

    static LinearLayout.LayoutParams wide(Context c, int topDp) {
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        p.topMargin = dp(c, topDp);
        return p;
    }
}
