import 'package:quill_native_bridge_platform_interface/quill_native_bridge_platform_interface.dart';

/// Versione semplificata: su Windows si usano gli appunti standard di Flutter.
class QuillNativeBridgeWindows extends QuillNativeBridgePlatform {
  static void registerWith() {
    QuillNativeBridgePlatform.instance = QuillNativeBridgeWindows();
  }
}
