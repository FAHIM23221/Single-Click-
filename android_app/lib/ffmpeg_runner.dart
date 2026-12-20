import 'dart:async';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

import 'editor_engine.dart';

enum EditStage { probing, silence, captions, rendering, done, failed }

class EditRequest {
  final String inputPath;
  final String? title;
  final String? script;
  final String? watermark;
  final String? musicPath;
  final bool zoom;
  const EditRequest({
    required this.inputPath,
    this.title,
    this.script,
    this.watermark,
    this.musicPath,
    this.zoom = true,
  });
}

class EditResult {
  final String outputPath;
  final double inputDuration;
  final double outputDuration;
  final int segmentCount;
  const EditResult({
    required this.outputPath,
    required this.inputDuration,
    required this.outputDuration,
    required this.segmentCount,
  });
}

Future<Directory> _ensureFonts() async {
  final docs = await getApplicationDocumentsDirectory();
  final dir = Directory('${docs.path}/fonts');
  await dir.create(recursive: true);
  for (final name in ['HindSiliguri-Regular.ttf', 'HindSiliguri-Bold.ttf']) {
    final file = File('${dir.path}/$name');
    if (!await file.exists()) {
      final data = await rootBundle.load('assets/fonts/$name');
      await file.writeAsBytes(data.buffer.asUint8List(), flush: true);
    }
  }
  return dir;
}

Future<double> probeDuration(String path) async {
  final session = await FFprobeKit.getMediaInformation(path);
  final info = session.getMediaInformation();
  final dur = double.tryParse(info?.getDuration() ?? '');
  if (dur == null || dur <= 0) {
    throw Exception('ভিডিওর দৈর্ঘ্য পড়া যায়নি');
  }
  return dur;
}

Future<EditResult> runEdit(
  EditRequest req, {
  required void Function(EditStage stage, double progress) onProgress,
}) async {
  onProgress(EditStage.probing, 0);
  final inputDuration = await probeDuration(req.inputPath);

  onProgress(EditStage.silence, 0.05);
  final silenceSession = await FFmpegKit.executeWithArguments([
    '-i',
    req.inputPath,
    '-af',
    'silencedetect=noise=-35dB:d=0.35',
    '-f',
    'null',
    '-',
  ]);
  final logs = await silenceSession.getAllLogsAsString() ?? '';
  final silences = parseSilences(logs, inputDuration);
  final speech = speechSegments(inputDuration, silences);
  final timeline = outputTimeline(speech);
  final outputDuration = totalDurationOf(speech);

  onProgress(EditStage.captions, 0.15);
  final docs = await getApplicationDocumentsDirectory();
  final outDir = Directory('${docs.path}/outputs');
  await outDir.create(recursive: true);
  final stamp = DateTime.now().millisecondsSinceEpoch;
  final outputPath = '${outDir.path}/edited-$stamp.mp4';

  String? assPath;
  String? fontsDir;
  final hasScript = req.script != null && req.script!.trim().isNotEmpty;
  final hasTitle = req.title != null && req.title!.trim().isNotEmpty;
  final hasWatermark =
      req.watermark != null && req.watermark!.trim().isNotEmpty;
  if (hasScript || hasTitle || hasWatermark) {
    final words = hasScript
        ? distributeWords(req.script!, timeline)
        : <TimedWord>[];
    final ass = buildAss(
      words: words,
      outputDuration: outputDuration,
      title: req.title,
      watermark: req.watermark,
    );
    final assFile = File('${outDir.path}/captions-$stamp.ass');
    await assFile.writeAsString(ass, flush: true);
    assPath = assFile.path;
    fontsDir = (await _ensureFonts()).path;
  }

  onProgress(EditStage.rendering, 0.2);
  final args = buildFfmpegArgs(
    inputPath: req.inputPath,
    outputPath: outputPath,
    speech: speech,
    zoom: req.zoom,
    assPath: assPath,
    fontsDir: fontsDir,
    musicPath: req.musicPath,
  );

  final completer = Completer<void>();
  await FFmpegKit.executeWithArgumentsAsync(
    args,
    (session) async {
      final rc = await session.getReturnCode();
      if (ReturnCode.isSuccess(rc)) {
        if (!completer.isCompleted) completer.complete();
      } else {
        final failLogs = await session.getAllLogsAsString() ?? '';
        final tail = failLogs.length > 800
            ? failLogs.substring(failLogs.length - 800)
            : failLogs;
        if (!completer.isCompleted) {
          completer.completeError(Exception('এডিট ব্যর্থ হয়েছে।\n$tail'));
        }
      }
    },
    null,
    (statistics) {
      final timeMs = statistics.getTime();
      if (outputDuration > 0) {
        final p = 0.2 + 0.78 * (timeMs / 1000 / outputDuration).clamp(0.0, 1.0);
        onProgress(EditStage.rendering, p);
      }
    },
  );
  await completer.future;

  onProgress(EditStage.done, 1);
  return EditResult(
    outputPath: outputPath,
    inputDuration: inputDuration,
    outputDuration: outputDuration,
    segmentCount: speech.length,
  );
}
