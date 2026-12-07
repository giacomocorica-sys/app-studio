package it.corica.app_studio

import io.flutter.embedding.android.FlutterActivity

/// Nota rapida: si apre anche sopra la schermata di blocco e mostra solo una
/// pagina nuova (punto di avvio Dart separato "quickNoteMain").
class QuickNoteActivity : FlutterActivity() {
    override fun getDartEntrypointFunctionName(): String = "quickNoteMain"
}
