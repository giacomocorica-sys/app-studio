package it.corica.anestesia.wear;

import androidx.annotation.NonNull;
import androidx.concurrent.futures.CallbackToFutureAdapter;
import androidx.wear.protolayout.ActionBuilders;
import androidx.wear.protolayout.ColorBuilders;
import androidx.wear.protolayout.DimensionBuilders;
import androidx.wear.protolayout.LayoutElementBuilders;
import androidx.wear.protolayout.ModifiersBuilders;
import androidx.wear.protolayout.ResourceBuilders;
import androidx.wear.protolayout.TimelineBuilders;
import androidx.wear.tiles.RequestBuilders;
import androidx.wear.tiles.TileBuilders;
import androidx.wear.tiles.TileService;

import com.google.common.util.concurrent.ListenableFuture;

/** Riquadro: un tocco e il cronometro dell'arresto parte subito. */
public class RcpTile extends TileService {
    private static final String RES = "1";

    private static LayoutElementBuilders.Text text(String s, float sp, int color, boolean bold) {
        LayoutElementBuilders.FontStyle.Builder f = new LayoutElementBuilders.FontStyle.Builder()
                .setSize(DimensionBuilders.sp(sp))
                .setColor(ColorBuilders.argb(color));
        if (bold) f.setWeight(LayoutElementBuilders.FONT_WEIGHT_BOLD);
        return new LayoutElementBuilders.Text.Builder().setText(s).setFontStyle(f.build()).setMaxLines(2).build();
    }

    private static LayoutElementBuilders.Spacer gap(float dp) {
        return new LayoutElementBuilders.Spacer.Builder().setHeight(DimensionBuilders.dp(dp)).build();
    }

    @NonNull
    @Override
    protected ListenableFuture<TileBuilders.Tile> onTileRequest(@NonNull RequestBuilders.TileRequest req) {
        Rcp r = Rcp.get(this);
        boolean on = r.on;
        ActionBuilders.LaunchAction launch = new ActionBuilders.LaunchAction.Builder()
                .setAndroidActivity(new ActionBuilders.AndroidActivity.Builder()
                        .setPackageName(getPackageName())
                        .setClassName(AvviaActivity.class.getName())
                        .build())
                .build();
        ModifiersBuilders.Modifiers mod = new ModifiersBuilders.Modifiers.Builder()
                .setClickable(new ModifiersBuilders.Clickable.Builder().setId("avvia").setOnClick(launch).build())
                .setBackground(new ModifiersBuilders.Background.Builder()
                        .setColor(ColorBuilders.argb(on ? 0xFF2E7D32 : 0xFFD32F2F))
                        .setCorner(new ModifiersBuilders.Corner.Builder().setRadius(DimensionBuilders.dp(52)).build())
                        .build())
                .build();
        LayoutElementBuilders.Box button = new LayoutElementBuilders.Box.Builder()
                .setWidth(DimensionBuilders.dp(104))
                .setHeight(DimensionBuilders.dp(104))
                .setHorizontalAlignment(LayoutElementBuilders.HORIZONTAL_ALIGN_CENTER)
                .setVerticalAlignment(LayoutElementBuilders.VERTICAL_ALIGN_CENTER)
                .setModifiers(mod)
                .addContent(text(on ? "APRI" : "AVVIA\nRCP", 20, 0xFFFFFFFF, true))
                .build();
        String sotto = on ? (r.inRosc() ? "ROSC · dalle " : "RCP in corso · dalle ") + Rcp.ora(r.t0).substring(0, 5)
                : "Vibra ogni 2 min e a 3 min dall'adrenalina";
        LayoutElementBuilders.Column col = new LayoutElementBuilders.Column.Builder()
                .setHorizontalAlignment(LayoutElementBuilders.HORIZONTAL_ALIGN_CENTER)
                .addContent(text("Arresto cardiaco", 15, 0xFFA7B6BB, true))
                .addContent(gap(8))
                .addContent(button)
                .addContent(gap(8))
                .addContent(text(sotto, 12, 0xFFA7B6BB, false))
                .build();
        LayoutElementBuilders.Box root = new LayoutElementBuilders.Box.Builder()
                .setWidth(DimensionBuilders.expand())
                .setHeight(DimensionBuilders.expand())
                .setHorizontalAlignment(LayoutElementBuilders.HORIZONTAL_ALIGN_CENTER)
                .setVerticalAlignment(LayoutElementBuilders.VERTICAL_ALIGN_CENTER)
                .addContent(col)
                .build();
        TileBuilders.Tile tile = new TileBuilders.Tile.Builder()
                .setResourcesVersion(RES)
                .setTileTimeline(TimelineBuilders.Timeline.fromLayoutElement(root))
                .build();
        return CallbackToFutureAdapter.getFuture(c -> c.set(tile));
    }

    @NonNull
    @Override
    protected ListenableFuture<ResourceBuilders.Resources> onTileResourcesRequest(@NonNull RequestBuilders.ResourcesRequest req) {
        ResourceBuilders.Resources res = new ResourceBuilders.Resources.Builder().setVersion(RES).build();
        return CallbackToFutureAdapter.getFuture(c -> c.set(res));
    }
}
