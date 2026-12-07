package it.corica.app_studio

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pending: String? = null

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
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        val a = intent.getStringExtra("app_studio_action")
        if (a != null) channel?.invokeMethod("action", a)
    }
}
