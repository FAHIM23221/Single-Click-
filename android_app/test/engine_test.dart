import 'package:flutter_test/flutter_test.dart';
import 'package:one_click_editor/editor_engine.dart';

void main() {
  group('parseSilences', () {
    test('parses start/end pairs and trailing silence', () {
      const log =
          '[silencedetect @ 0x1] silence_start: 2.0\n'
          '[silencedetect @ 0x1] silence_end: 4.0 | silence_duration: 2.0\n'
          '[silencedetect @ 0x1] silence_start: 9.5\n';
      final s = parseSilences(log, 12.0);
      expect(s.length, 2);
      expect(s[0].start, 2.0);
      expect(s[0].end, 4.0);
      expect(s[1].start, 9.5);
      expect(s[1].end, 12.0);
    });
  });

  group('speechSegments', () {
    test('cuts silence with padding', () {
      final speech = speechSegments(12.0, [const Segment(2.0, 4.0)]);
      expect(speech.length, 2);
      expect(speech[0].end, closeTo(2.15, 0.001));
      expect(speech[1].start, closeTo(3.85, 0.001));
      expect(speech[1].end, 12.0);
    });

    test('no silence gives one segment', () {
      final speech = speechSegments(10.0, []);
      expect(speech.length, 1);
      expect(speech[0].duration, 10.0);
    });

    test('short silences are ignored', () {
      final speech = speechSegments(10.0, [const Segment(5.0, 5.2)]);
      expect(speech.length, 1);
    });
  });

  group('distributeWords', () {
    test('words span the output timeline in order', () {
      final timeline = outputTimeline([
        const Segment(0, 2.15),
        const Segment(3.85, 12.0),
      ]);
      final words = distributeWords(
        'আসসালামু আলাইকুম আজকে আমরা শিখবো',
        timeline,
      );
      expect(words.length, 5);
      expect(words.first.start, closeTo(0, 0.01));
      for (var i = 1; i < words.length; i++) {
        expect(words[i].start, greaterThanOrEqualTo(words[i - 1].start));
        expect(words[i].end, greaterThan(words[i].start));
      }
      expect(words.last.end, closeTo(totalDurationOf(timeline), 0.05));
    });

    test('empty script gives no words', () {
      expect(distributeWords('  ', [const Segment(0, 5)]), isEmpty);
    });
  });

  group('buildAss', () {
    test('contains karaoke highlight, title and watermark', () {
      final words = distributeWords('এক ক্লিকে এডিট', [const Segment(0, 3)]);
      final ass = buildAss(
        words: words,
        outputDuration: 3,
        title: 'হুক টাইটেল',
        watermark: 'nexorashopbd.bond',
      );
      expect(ass, contains('Style: Caption,Hind Siliguri,74'));
      expect(ass, contains(r'\c&H00D7FF&'));
      expect(ass, contains('হুক টাইটেল'));
      expect(ass, contains('nexorashopbd.bond'));
      expect(ass, contains('Dialogue:'));
    });
  });

  group('buildFfmpegArgs', () {
    test('concat, zoom alternate, subtitles, loudnorm', () {
      final args = buildFfmpegArgs(
        inputPath: '/tmp/in.mp4',
        outputPath: '/tmp/out.mp4',
        speech: [const Segment(0, 2), const Segment(4, 9)],
        zoom: true,
        assPath: '/tmp/c.ass',
        fontsDir: '/tmp/fonts',
      );
      final joined = args.join(' ');
      expect(joined, contains('concat=n=2:v=1:a=1'));
      expect(joined, contains('scale=1318:2342'));
      expect(joined, contains('subtitles='));
      expect(joined, contains('loudnorm=I=-14'));
      expect(joined, contains('libx264'));
      expect(args.last, '/tmp/out.mp4');
    });

    test('music adds sidechain ducking and second input', () {
      final args = buildFfmpegArgs(
        inputPath: '/tmp/in.mp4',
        outputPath: '/tmp/out.mp4',
        speech: [const Segment(0, 5)],
        zoom: false,
        musicPath: '/tmp/music.mp3',
      );
      final joined = args.join(' ');
      expect(joined, contains('sidechaincompress'));
      expect(joined, contains('-stream_loop'));
      expect(joined, isNot(contains('scale=1318')));
    });
  });
}
