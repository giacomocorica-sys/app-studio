// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use
import 'dart:html' as html;

import 'package:cross_file/cross_file.dart';
import 'package:flutter/widgets.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:video_player/video_player.dart';

import 'io_web.dart';

String _base(String p) => p.split(RegExp(r'[\\/]')).last;

String _mime(String p) {
  final e = p.toLowerCase().split('.').last;
  return const {
        'pdf': 'application/pdf', 'png': 'image/png', 'jpg': 'image/jpeg', 'jpeg': 'image/jpeg', 'mp4': 'video/mp4', 'm4a': 'audio/mp4',
        'mp3': 'audio/mpeg', 'wav': 'audio/wav', 'webm': 'video/webm', 'zip': 'application/zip', 'txt': 'text/plain', 'csv': 'text/csv',
        'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
      }[e] ??
      'application/octet-stream';
}

XFile xFile(String path, {String? mimeType, String? name, int? length, DateTime? lastModified}) =>
    XFile.fromData(File(path).readAsBytesSync(), name: name ?? _base(path), mimeType: mimeType ?? _mime(path), path: path);

Widget imageFile(File file,
    {Key? key,
    double scale = 1.0,
    ImageErrorWidgetBuilder? errorBuilder,
    double? width,
    double? height,
    BoxFit? fit,
    Alignment alignment = Alignment.center,
    bool gaplessPlayback = false,
    FilterQuality filterQuality = FilterQuality.low,
    int? cacheWidth,
    int? cacheHeight}) {
  if (!file.existsSync()) {
    return errorBuilder != null ? Builder(builder: (c) => errorBuilder(c, 'missing', null)) : SizedBox(width: width, height: height);
  }
  return Image.memory(file.readAsBytesSync(),
      key: key, scale: scale, errorBuilder: errorBuilder, width: width, height: height, fit: fit, alignment: alignment,
      gaplessPlayback: gaplessPlayback, filterQuality: filterQuality, cacheWidth: cacheWidth, cacheHeight: cacheHeight);
}

Future<PdfDocument> openPdfFile(String path) => PdfDocument.openData(File(path).readAsBytesSync(), sourceName: path);

VideoPlayerController videoFromPath(String path) {
  final blob = html.Blob([File(path).readAsBytesSync()], _mime(path));
  return VideoPlayerController.networkUrl(Uri.parse(html.Url.createObjectUrlFromBlob(blob)));
}

/// Apre un file .ics: su iPhone Safari propone «Aggiungi al Calendario» (con l'avviso).
void openIcs(String content, String fileName) {
  final blob = html.Blob([content], 'text/calendar');
  final url = html.Url.createObjectUrlFromBlob(blob);
  final a = html.AnchorElement(href: url)..download = fileName;
  html.document.body?.append(a);
  a.click();
  a.remove();
  Future<void>.delayed(const Duration(seconds: 30), () => html.Url.revokeObjectUrl(url));
}
