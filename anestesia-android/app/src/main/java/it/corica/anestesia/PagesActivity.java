package it.corica.anestesia;

import android.app.Activity;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.pdf.PdfRenderer;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.ParcelFileDescriptor;
import android.util.LruCache;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.BaseAdapter;
import android.widget.Button;
import android.widget.HorizontalScrollView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ListView;
import android.widget.TextView;
import android.widget.Toast;

import java.io.File;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * Mostra solo alcune pagine di un PDF salvato nell'app (es. le pagine di un libro che riguardano un intervento).
 * Extra: "file" (nome nella cartella pdf), "spec" ("12-18|Titolo sezione;40-41|Altra sezione", pagine da 1), "title".
 * Il PDF non viene caricato tutto in memoria: PdfRenderer legge solo le pagine visibili.
 */
public class PagesActivity extends Activity {
    private PdfRenderer renderer;
    private ParcelFileDescriptor pfd;
    private final ExecutorService exec = Executors.newSingleThreadExecutor();
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final List<Object> rows = new ArrayList<>(); // String = intestazione di sezione, Integer = pagina (0-based)
    private LruCache<Integer, Bitmap> cache;
    private final float[] ZOOMS = {1f, 1.5f, 2f, 2.5f, 3f};
    private int zi = 0, screenW;
    private ListView list;
    private BaseAdapter adapter;
    private final java.util.HashMap<Integer, Float> ratio = new java.util.HashMap<>();

    private int dp(float v) { return (int) TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, getResources().getDisplayMetrics()); }

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        String file = getIntent().getStringExtra("file"), spec = getIntent().getStringExtra("spec"), title = getIntent().getStringExtra("title");
        try {
            File f = new File(new File(getFilesDir(), "pdf"), new File(file).getName());
            pfd = ParcelFileDescriptor.open(f, ParcelFileDescriptor.MODE_READ_ONLY);
            renderer = new PdfRenderer(pfd);
        } catch (Exception e) {
            Toast.makeText(this, "PDF non leggibile: allegalo di nuovo", Toast.LENGTH_LONG).show();
            finish();
            return;
        }
        int n = renderer.getPageCount();
        for (String part : (spec == null ? "" : spec).split(";")) {
            if (part.trim().isEmpty()) continue;
            String[] p = part.split("\\|", 2);
            String[] r = p[0].split("-");
            try {
                int a = Integer.parseInt(r[0].trim()), z = r.length > 1 ? Integer.parseInt(r[1].trim()) : a;
                a = Math.max(1, a); z = Math.min(n, Math.max(a, z));
                if (a > n) continue;
                rows.add((p.length > 1 ? p[1] : "") + "  ·  pp. " + a + (z > a ? "–" + z : ""));
                for (int i = a; i <= z; i++) {
                    rows.add(i - 1);
                    PdfRenderer.Page pg = renderer.openPage(i - 1);
                    ratio.put(i - 1, (float) pg.getHeight() / pg.getWidth());
                    pg.close();
                }
            } catch (NumberFormatException ignored) { }
        }
        screenW = getResources().getDisplayMetrics().widthPixels;
        cache = new LruCache<Integer, Bitmap>((int) (Runtime.getRuntime().maxMemory() / 6)) {
            @Override protected int sizeOf(Integer k, Bitmap v) { return v.getByteCount(); }
        };

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(Color.rgb(32, 33, 36));
        LinearLayout bar = new LinearLayout(this);
        bar.setGravity(Gravity.CENTER_VERTICAL);
        bar.setPadding(dp(8), dp(8), dp(8), dp(8));
        TextView tt = new TextView(this);
        tt.setText(title == null ? "" : title);
        tt.setTextColor(Color.WHITE);
        tt.setTextSize(15);
        tt.setMaxLines(2);
        bar.addView(tt, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        Button minus = new Button(this), plus = new Button(this), close = new Button(this);
        minus.setText("−"); plus.setText("+"); close.setText("✕");
        for (Button x : new Button[]{minus, plus, close}) bar.addView(x, new LinearLayout.LayoutParams(dp(48), dp(44)));
        root.addView(bar);

        HorizontalScrollView hs = new HorizontalScrollView(this);
        list = new ListView(this);
        list.setDividerHeight(dp(6));
        list.setDivider(null);
        adapter = new BaseAdapter() {
            public int getCount() { return rows.size(); }
            public Object getItem(int i) { return rows.get(i); }
            public long getItemId(int i) { return i; }
            public int getViewTypeCount() { return 2; }
            public int getItemViewType(int i) { return rows.get(i) instanceof String ? 0 : 1; }
            public View getView(int i, View v, ViewGroup parent) {
                Object o = rows.get(i);
                if (o instanceof String) {
                    TextView h = v instanceof TextView ? (TextView) v : new TextView(PagesActivity.this);
                    h.setText((String) o);
                    h.setTextColor(Color.rgb(138, 180, 248));
                    h.setTextSize(14);
                    h.setPadding(dp(12), dp(14), dp(12), dp(6));
                    return h;
                }
                int page = (Integer) o;
                ImageView iv = v instanceof ImageView ? (ImageView) v : new ImageView(PagesActivity.this);
                iv.setAdjustViewBounds(true);
                iv.setBackgroundColor(Color.WHITE);
                iv.setTag(page);
                int w = (int) (screenW * ZOOMS[zi]);
                Float rt = ratio.get(page);
                int ph = (int) (w * (rt == null ? 1.41f : rt));
                iv.setLayoutParams(new ListView.LayoutParams(w, ph));
                Bitmap bm = cache.get(page * 10 + zi);
                if (bm != null) iv.setImageBitmap(bm);
                else { iv.setImageBitmap(null); render(page, zi, w, iv); }
                return iv;
            }
        };
        list.setAdapter(adapter);
        hs.addView(list, new ViewGroup.LayoutParams(screenW, ViewGroup.LayoutParams.MATCH_PARENT));
        root.addView(hs, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
        setContentView(root);

        View.OnClickListener zoom = x -> {
            int nz = Math.max(0, Math.min(ZOOMS.length - 1, zi + (x == plus ? 1 : -1)));
            if (nz == zi) return;
            int first = list.getFirstVisiblePosition();
            zi = nz;
            ViewGroup.LayoutParams lp = list.getLayoutParams();
            lp.width = (int) (screenW * ZOOMS[zi]);
            list.setLayoutParams(lp);
            adapter.notifyDataSetChanged();
            list.setSelection(first);
        };
        minus.setOnClickListener(zoom);
        plus.setOnClickListener(zoom);
        close.setOnClickListener(x -> finish());
    }

    private void render(int page, int z, int w, ImageView iv) {
        exec.execute(() -> {
            Bitmap bm = null;
            try {
                synchronized (PagesActivity.this) {
                    if (renderer == null) return;
                    PdfRenderer.Page pg = renderer.openPage(page);
                    int h = (int) ((float) w * pg.getHeight() / pg.getWidth());
                    bm = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888);
                    bm.eraseColor(Color.WHITE);
                    pg.render(bm, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY);
                    pg.close();
                }
            } catch (Exception | OutOfMemoryError e) { return; }
            final Bitmap out = bm;
            cache.put(page * 10 + z, out);
            ui.post(() -> { if (Integer.valueOf(page).equals(iv.getTag()) && z == zi) iv.setImageBitmap(out); });
        });
    }

    @Override
    protected void onDestroy() {
        super.onDestroy();
        exec.shutdownNow();
        synchronized (this) {
            try { if (renderer != null) renderer.close(); } catch (Exception ignored) { }
            renderer = null;
            try { if (pfd != null) pfd.close(); } catch (Exception ignored) { }
        }
    }
}
