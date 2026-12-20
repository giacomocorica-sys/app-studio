package it.corica.app_studio

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.print.PageRange
import android.print.PrintAttributes
import android.print.PrintDocumentAdapter
import android.print.PrintDocumentInfo
import android.print.PrintManager
import java.io.FileInputStream
import java.io.FileOutputStream
import io.flutter.embedding.android.FlutterFragmentActivity
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.net.Uri
import androidx.core.content.FileProvider
import java.io.File
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.os.Handler
import android.os.Looper
import java.util.concurrent.Executors

class MainActivity : FlutterFragmentActivity() {
    private var channel: MethodChannel? = null
    private var pending: String? = null
    private var encoder: VideoEncoder? = null
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        pending = intent?.getStringExtra("app_studio_action")
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app_studio/launch")
        channel!!.setMethodCallHandler { call, result ->
            if (call.method == "takeAction") {
                result.success(pending)
                pending = null
            } else {
                result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "folio/install").setMethodCallHandler { call, result ->
            try {
                val f = File(call.argument<String>("path")!!)
                val uri: Uri = FileProvider.getUriForFile(this, "it.corica.app_studio.folio.files", f)
                val i = Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(uri, "application/vnd.android.package-archive")
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(i)
                result.success(true)
            } catch (e: Exception) {
                result.error("install", e.toString(), null)
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "folio/widget").setMethodCallHandler { call, result ->
            try {
                getSharedPreferences("folio_widget", Context.MODE_PRIVATE).edit().putString("info", call.argument<String>("text") ?: "").apply()
                val mgr = AppWidgetManager.getInstance(this)
                val ids = mgr.getAppWidgetIds(ComponentName(this, QuickWidget::class.java))
                if (ids.isNotEmpty()) {
                    val upd = Intent(this, QuickWidget::class.java).apply {
                        action = AppWidgetManager.ACTION_APPWIDGET_UPDATE
                        putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids)
                    }
                    sendBroadcast(upd)
                }
                result.success(true)
            } catch (e: Exception) {
                result.error("widget", e.toString(), null)
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "folio/servus").setMethodCallHandler { call, result ->
            when (call.method) {
                "installed" -> result.success(try { packageManager.getPackageInfo("it.corica.servus.app", 0); true } catch (e: Exception) { false })
                // Ogni parola va a Servus con un messaggio "con ricevuta": se Servus non risponde
                // (app addormentata dal risparmio energetico o versione vecchia) apro Servus con le parole.
                "addWord", "addWords" -> {
                    @Suppress("UNCHECKED_CAST")
                    val list: List<Map<String, String>> = if (call.method == "addWords")
                        (call.argument<List<Map<String, String>>>("list") ?: emptyList())
                    else listOf(mapOf("de" to (call.argument<String>("de") ?: ""), "it" to (call.argument<String>("it") ?: ""), "ex" to (call.argument<String>("ex") ?: "")))
                    servusSend(list, 0, ArrayList()) { missed ->
                        if (missed.isEmpty()) { result.success("ok"); return@servusSend }
                        try {
                            val arr = org.json.JSONArray()
                            for (w in missed) arr.put(org.json.JSONObject(w))
                            startActivity(Intent("it.corica.servus.ADD_WORD").apply {
                                component = ComponentName("it.corica.servus.app", "it.corica.servus.MainActivity")
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                putExtra("list", arr.toString())
                            })
                            result.success("opened")
                        } catch (e: Exception) { result.success("fail") }
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "folio/apps").setMethodCallHandler { call, result ->
            when (call.method) {
                // apre un'app installata cercandola per nome (es. "Anestesia")
                "launchLabel" -> try {
                    val want = (call.argument<String>("label") ?: "").lowercase()
                    val main = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
                    val hit = packageManager.queryIntentActivities(main, 0).firstOrNull {
                        it.loadLabel(packageManager).toString().lowercase().contains(want) && it.activityInfo.packageName != packageName
                    }
                    if (hit == null) result.success(false) else {
                        val i = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
                            .setComponent(ComponentName(hit.activityInfo.packageName, hit.activityInfo.name))
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(i)
                        result.success(true)
                    }
                } catch (e: Exception) { result.success(false) }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "folio/print").setMethodCallHandler { call, result ->
            try {
                val path = call.argument<String>("path")!!
                val name = call.argument<String>("name") ?: "Folio"
                val pm = getSystemService(Context.PRINT_SERVICE) as PrintManager
                pm.print(name, object : PrintDocumentAdapter() {
                    override fun onLayout(oldAttributes: PrintAttributes?, newAttributes: PrintAttributes?, cancellationSignal: CancellationSignal?, callback: LayoutResultCallback?, extras: Bundle?) {
                        if (cancellationSignal?.isCanceled == true) {
                            callback?.onLayoutCancelled()
                            return
                        }
                        callback?.onLayoutFinished(PrintDocumentInfo.Builder(name).setContentType(PrintDocumentInfo.CONTENT_TYPE_DOCUMENT).build(), true)
                    }

                    override fun onWrite(pages: Array<out PageRange>?, destination: ParcelFileDescriptor?, cancellationSignal: CancellationSignal?, callback: WriteResultCallback?) {
                        try {
                            FileInputStream(path).use { input -> FileOutputStream(destination!!.fileDescriptor).use { input.copyTo(it) } }
                            callback?.onWriteFinished(arrayOf(PageRange.ALL_PAGES))
                        } catch (e: Exception) {
                            callback?.onWriteFailed(e.toString())
                        }
                    }
                }, null)
                result.success(true)
            } catch (e: Exception) {
                result.error("print", e.toString(), null)
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "folio/video").setMethodCallHandler { call, result ->
            worker.execute {
                try {
                    when (call.method) {
                        "start" -> {
                            encoder?.cancel()
                            encoder = VideoEncoder(
                                call.argument<String>("path")!!,
                                call.argument<Int>("w")!!,
                                call.argument<Int>("h")!!,
                                call.argument<Int>("bitrate")!!,
                                call.argument<String>("audio"),
                            )
                            main.post { result.success(true) }
                        }
                        "frame" -> {
                            encoder!!.frame(call.argument<ByteArray>("rgba"), (call.argument<Number>("pts")!!).toLong())
                            main.post { result.success(true) }
                        }
                        "finish" -> {
                            encoder!!.finish((call.argument<Number>("end")!!).toLong())
                            encoder = null
                            main.post { result.success(true) }
                        }
                        "cancel" -> {
                            encoder?.cancel()
                            encoder = null
                            main.post { result.success(true) }
                        }
                        else -> main.post { result.notImplemented() }
                    }
                } catch (e: Exception) {
                    try { encoder?.cancel() } catch (ignored: Exception) {}
                    encoder = null
                    main.post { result.error("video", e.toString(), null) }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        val a = intent.getStringExtra("app_studio_action")
        if (a != null) channel?.invokeMethod("action", a)
    }

    /** Invia le parole una alla volta e raccoglie quelle che Servus non ha confermato. */
    private fun servusSend(list: List<Map<String, String>>, k: Int, missed: ArrayList<Map<String, String>>, done: (List<Map<String, String>>) -> Unit) {
        if (k >= list.size) { done(missed); return }
        val w = list[k]
        val h = Handler(Looper.getMainLooper())
        var finished = false
        val next = { ok: Boolean ->
            if (!finished) {
                finished = true
                if (!ok) missed.add(w)
                servusSend(list, k + 1, missed, done)
            }
        }
        try {
            val i = Intent("it.corica.servus.ADD_WORD").apply {
                component = ComponentName("it.corica.servus.app", "it.corica.servus.WordReceiver")
                addFlags(Intent.FLAG_INCLUDE_STOPPED_PACKAGES)
                putExtra("de", w["de"] ?: "")
                putExtra("it", w["it"] ?: "")
                putExtra("ex", w["ex"] ?: "")
            }
            sendOrderedBroadcast(i, null, object : android.content.BroadcastReceiver() {
                override fun onReceive(c: Context?, x: Intent?) { next(resultData == "ok") }
            }, h, 0, null, null)
            h.postDelayed({ next(false) }, 3000)
        } catch (e: Exception) { next(false) }
    }
}
