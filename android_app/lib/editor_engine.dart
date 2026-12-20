/// Pure editing logic: silence parsing, speech segments, word timing,
/// ASS karaoke caption generation and FFmpeg filter-graph building.
/// No Flutter / FFmpegKit imports here so it is unit-testable.
library;

class Segment {
  final double start;
  final double end;
  const Segment(this.start, this.end);
  double get duration => end - start;
  @override
  String toString() => 'Segment($start, $end)';
}

class TimedWord {
  final String word;
  final double start;
  final double end;
  const TimedWord(this.word, this.start, this.end);
}

/// Parse `silencedetect` log lines into silence intervals.
/// Lines look like:
///   [silencedetect @ 0x..] silence_start: 2.012
///   [silencedetect @ 0x..] silence_end: 4.105 | silence_duration: 2.093
List<Segment> parseSilences(String log, double totalDuration) {
  final silences = <Segment>[];
  double? pendingStart;
  final startRe = RegExp(r'silence_start:\s*([0-9.]+)');
  final endRe = RegExp(r'silence_end:\s*([0-9.]+)');
  for (final line in log.split('\n')) {
    final s = startRe.firstMatch(line);
    if (s != null) pendingStart = double.parse(s.group(1)!);
    final e = endRe.firstMatch(line);
    if (e != null && pendingStart != null) {
      silences.add(Segment(pendingStart, double.parse(e.group(1)!)));
      pendingStart = null;
    }
  }
  if (pendingStart != null && totalDuration > pendingStart) {
    silences.add(Segment(pendingStart, totalDuration));
  }
  return silences;
}

/// Speech = total minus silences, keeping [padding] seconds around speech
/// so words are not clipped. Very short speech blips (<0.25s) are merged
/// into neighbours by simply dropping silences shorter than [minSilence].
List<Segment> speechSegments(
  double totalDuration,
  List<Segment> silences, {
  double padding = 0.15,
  double minSilence = 0.35,
}) {
  final cuts = silences.where((s) => s.duration >= minSilence).toList()
    ..sort((a, b) => a.start.compareTo(b.start));
  final speech = <Segment>[];
  var cursor = 0.0;
  for (final cut in cuts) {
    final segEnd = (cut.start + padding).clamp(0.0, totalDuration);
    if (segEnd - cursor > 0.2) speech.add(Segment(cursor, segEnd));
    cursor = (cut.end - padding).clamp(0.0, totalDuration);
    if (cursor < 0) cursor = 0;
  }
  if (totalDuration - cursor > 0.2) {
    speech.add(Segment(cursor, totalDuration));
  }
  if (speech.isEmpty) return [Segment(0, totalDuration)];
  // Merge overlaps created by padding.
  final merged = <Segment>[speech.first];
  for (final seg in speech.skip(1)) {
    final last = merged.last;
    if (seg.start <= last.end) {
      merged[merged.length - 1] = Segment(
        last.start,
        seg.end > last.end ? seg.end : last.end,
      );
    } else {
      merged.add(seg);
    }
  }
  return merged;
}

/// Map speech segments onto the output timeline (after silence removal).
List<Segment> outputTimeline(List<Segment> speech) {
  final out = <Segment>[];
  var t = 0.0;
  for (final seg in speech) {
    out.add(Segment(t, t + seg.duration));
    t += seg.duration;
  }
  return out;
}

double totalDurationOf(List<Segment> segments) =>
    segments.fold(0.0, (sum, s) => sum + s.duration);

/// Distribute script words across the output speech timeline,
/// proportional to word length (longer words get more time).
List<TimedWord> distributeWords(String script, List<Segment> outTimeline) {
  final words = script
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .split(' ')
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.isEmpty || outTimeline.isEmpty) return const [];
  final totalSpeech = totalDurationOf(outTimeline);
  final weights = words.map((w) => w.length + 2.0).toList();
  final totalWeight = weights.fold(0.0, (a, b) => a + b);

  // Flatten timeline into a function: speech-time -> output-time.
  double toOutput(double speechTime) {
    var acc = 0.0;
    for (final seg in outTimeline) {
      if (speechTime <= acc + seg.duration) {
        return seg.start + (speechTime - acc);
      }
      acc += seg.duration;
    }
    return outTimeline.last.end;
  }

  final result = <TimedWord>[];
  var cursor = 0.0;
  for (var i = 0; i < words.length; i++) {
    final dur = totalSpeech * weights[i] / totalWeight;
    final start = toOutput(cursor);
    cursor += dur;
    final end = toOutput(cursor);
    result.add(TimedWord(words[i], start, end > start ? end : start + 0.1));
  }
  return result;
}

List<List<TimedWord>> chunkWords(
  List<TimedWord> words, {
  int maxWords = 4,
  double maxDur = 1.6,
}) {
  final chunks = <List<TimedWord>>[];
  var cur = <TimedWord>[];
  for (final w in words) {
    if (cur.isNotEmpty &&
        (cur.length >= maxWords || w.end - cur.first.start > maxDur)) {
      chunks.add(cur);
      cur = [];
    }
    cur.add(w);
  }
  if (cur.isNotEmpty) chunks.add(cur);
  return chunks;
}

String assTimestamp(double seconds) {
  if (seconds < 0) seconds = 0;
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  final s = seconds % 60;
  final sec = s.floor();
  final cs = ((s - sec) * 100).round();
  String two(int v) => v.toString().padLeft(2, '0');
  return '$h:${two(m)}:${two(sec)}.${two(cs)}';
}

String _escapeAss(String text) =>
    text.replaceAll('{', '(').replaceAll('}', ')').replaceAll('\n', r'\N');

/// Build the .ass subtitle file: karaoke word highlight captions,
/// hook title (first 3s) and watermark. Style matches the web engine.
String buildAss({
  required List<TimedWord> words,
  required double outputDuration,
  String? title,
  String? watermark,
}) {
  final b = StringBuffer()
    ..writeln('[Script Info]')
    ..writeln('ScriptType: v4.00+')
    ..writeln('PlayResX: 1080')
    ..writeln('PlayResY: 1920')
    ..writeln('WrapStyle: 2')
    ..writeln()
    ..writeln('[V4+ Styles]')
    ..writeln(
      'Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding',
    )
    ..writeln(
      'Style: Caption,Hind Siliguri,74,&H00FFFFFF,&H0000D7FF,&H00000000,&H96000000,-1,0,0,0,100,100,0,0,1,4,2,2,60,60,400,1',
    )
    ..writeln(
      'Style: Title,Hind Siliguri,78,&H00FFFFFF,&H0000D7FF,&H00000000,&HC0000000,-1,0,0,0,100,100,0,0,3,14,0,8,70,70,150,1',
    )
    ..writeln(
      'Style: Watermark,Hind Siliguri,34,&H70FFFFFF,&H70FFFFFF,&H70000000,&H00000000,0,0,0,0,100,100,0,0,1,2,0,3,40,40,60,1',
    )
    ..writeln()
    ..writeln('[Events]')
    ..writeln(
      'Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text',
    );

  for (final chunk in chunkWords(words)) {
    for (var i = 0; i < chunk.length; i++) {
      final start = chunk[i].start;
      final end = i + 1 < chunk.length
          ? chunk[i + 1].start
          : chunk[i].end + 0.08;
      final text = [
        for (var j = 0; j < chunk.length; j++)
          if (j == i)
            r'{\c&H00D7FF&\fscx115\fscy115}' +
                _escapeAss(chunk[j].word) +
                r'{\r}'
          else
            _escapeAss(chunk[j].word),
      ].join(' ');
      b.writeln(
        'Dialogue: 0,${assTimestamp(start)},${assTimestamp(end)},Caption,,0,0,0,,$text',
      );
    }
  }
  if (title != null && title.trim().isNotEmpty) {
    final end = outputDuration < 3.0 ? outputDuration : 3.0;
    b.writeln(
      'Dialogue: 1,${assTimestamp(0)},${assTimestamp(end)},Title,,0,0,0,,${_escapeAss(title.trim())}',
    );
  }
  if (watermark != null && watermark.trim().isNotEmpty) {
    b.writeln(
      'Dialogue: 1,${assTimestamp(0)},${assTimestamp(outputDuration)},Watermark,,0,0,0,,${_escapeAss(watermark.trim())}',
    );
  }
  return b.toString();
}

String _escapeFilterPath(String path) => path
    .replaceAll(r'\', r'\\')
    .replaceAll(':', r'\:')
    .replaceAll("'", r"\'")
    .replaceAll('[', r'\[')
    .replaceAll(']', r'\]');

/// Build the full FFmpeg argument list for the edit.
/// Input 0 = video, optional input 1 = music.
List<String> buildFfmpegArgs({
  required String inputPath,
  required String outputPath,
  required List<Segment> speech,
  required bool zoom,
  String? assPath,
  String? fontsDir,
  String? musicPath,
}) {
  final outDur = totalDurationOf(speech);
  final filters = <String>[];
  final concatInputs = StringBuffer();
  for (var i = 0; i < speech.length; i++) {
    final seg = speech[i];
    final zoomed = zoom && i.isOdd;
    final scale = zoomed
        ? 'scale=1318:2342:force_original_aspect_ratio=increase'
        : 'scale=1080:1920:force_original_aspect_ratio=increase';
    filters.add(
      '[0:v]trim=start=${seg.start.toStringAsFixed(3)}:'
      'end=${seg.end.toStringAsFixed(3)},setpts=PTS-STARTPTS,'
      '$scale,crop=1080:1920,fps=30,format=yuv420p,setsar=1[v$i]',
    );
    filters.add(
      '[0:a]atrim=start=${seg.start.toStringAsFixed(3)}:'
      'end=${seg.end.toStringAsFixed(3)},asetpts=PTS-STARTPTS,'
      'aresample=48000[a$i]',
    );
    concatInputs.write('[v$i][a$i]');
  }
  filters.add('${concatInputs}concat=n=${speech.length}:v=1:a=1[vc][ac]');

  var videoLabel = 'vc';
  if (assPath != null) {
    final fonts = fontsDir != null
        ? ":fontsdir='${_escapeFilterPath(fontsDir)}'"
        : '';
    filters.add(
      "[vc]subtitles=filename='${_escapeFilterPath(assPath)}'$fonts[vout]",
    );
    videoLabel = 'vout';
  }

  String audioLabel;
  if (musicPath != null) {
    filters.add(
      '[1:a]atrim=0:${outDur.toStringAsFixed(3)},'
      'asetpts=PTS-STARTPTS,aresample=48000,volume=0.55[mus]',
    );
    filters.add(
      '[mus][ac]sidechaincompress=threshold=0.02:ratio=8:'
      'attack=20:release=300[ducked]',
    );
    filters.add(
      '[ac][ducked]amix=inputs=2:duration=first:'
      'dropout_transition=0,loudnorm=I=-14:TP=-1.5:LRA=11[aout]',
    );
    audioLabel = 'aout';
  } else {
    filters.add('[ac]loudnorm=I=-14:TP=-1.5:LRA=11[aout]');
    audioLabel = 'aout';
  }

  return [
    '-y',
    '-i',
    inputPath,
    if (musicPath != null) ...['-stream_loop', '-1', '-i', musicPath],
    '-filter_complex',
    filters.join(';'),
    '-map',
    '[$videoLabel]',
    '-map',
    '[$audioLabel]',
    '-c:v',
    'libx264',
    '-preset',
    'veryfast',
    '-crf',
    '20',
    '-c:a',
    'aac',
    '-b:a',
    '160k',
    '-movflags',
    '+faststart',
    outputPath,
  ];
}
