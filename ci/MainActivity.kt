package it.corica.app_studio

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.os.Handler
import android.os.Looper
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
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
}
