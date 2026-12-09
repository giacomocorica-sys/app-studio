import 'dart:io' as io;

import 'package:cross_file/cross_file.dart';
import 'package:flutter/widgets.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:video_player/video_player.dart';

XFile xFile(String path, {String? mimeType, String? name, int? length, DateTime? lastModified}) =>
    XFile(path, mimeType: mimeType, name: name, length: length, lastModified: lastModified);

Widget imageFile(io.File file,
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
        int? cacheHeight}) =>
    Image.file(file,
        key: key, scale: scale, errorBuilder: errorBuilder, width: width, height: height, fit: fit, alignment: alignment,
        gaplessPlayback: gaplessPlayback, filterQuality: filterQuality, cacheWidth: cacheWidth, cacheHeight: cacheHeight);

Future<PdfDocument> openPdfFile(String path) => PdfDocument.openFile(path);

VideoPlayerController videoFromPath(String path) => VideoPlayerController.file(io.File(path));

void openIcs(String content, String fileName) {}
