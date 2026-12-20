import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:gal/gal.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

import 'ffmpeg_runner.dart';

const bg = Color(0xFF101216);
const card = Color(0xFF1A1D24);
const card2 = Color(0xFF22262F);
const line = Color(0xFF2E333F);
const muted = Color(0xFF9AA3B2);
const accent = Color(0xFFFFB020);
const accent2 = Color(0xFFFF7A1A);

void main() => runApp(const OneClickApp());

class OneClickApp extends StatelessWidget {
  const OneClickApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ওয়ান-ক্লিক এডিটর',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: bg,
        fontFamily: 'HindSiliguri',
        colorScheme: const ColorScheme.dark(primary: accent, surface: card),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: card,
          hintStyle: const TextStyle(color: muted),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: line),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: line),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: accent),
          ),
        ),
      ),
      home: const HomePage(),
    );
  }
}

class HistoryItem {
  final String path;
  final String title;
  final int createdAt;
  final double duration;
  const HistoryItem(this.path, this.title, this.createdAt, this.duration);

  Map<String, dynamic> toJson() => {
    'path': path,
    'title': title,
    'createdAt': createdAt,
    'duration': duration,
  };
  factory HistoryItem.fromJson(Map<String, dynamic> j) => HistoryItem(
    j['path'] as String,
    (j['title'] as String?) ?? '',
    (j['createdAt'] as num?)?.toInt() ?? 0,
    (j['duration'] as num?)?.toDouble() ?? 0,
  );
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  String? _videoPath;
  String? _videoName;
  double? _videoDuration;
  String? _musicPath;
  String? _musicName;
  bool _zoom = true;
  bool _busy = false;
  EditStage _stage = EditStage.probing;
  double _progress = 0;
  String? _error;
  EditResult? _result;
  List<HistoryItem> _history = [];
  VideoPlayerController? _preview;
  VideoPlayerController? _resultPreview;

  final _titleCtl = TextEditingController();
  final _scriptCtl = TextEditingController();
  final _watermarkCtl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  @override
  void dispose() {
    _preview?.dispose();
    _resultPreview?.dispose();
    _titleCtl.dispose();
    _scriptCtl.dispose();
    _watermarkCtl.dispose();
    super.dispose();
  }

  Future<void> _loadHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList('history') ?? [];
    final items = <HistoryItem>[];
    for (final s in raw) {
      try {
        final item = HistoryItem.fromJson(
          jsonDecode(s) as Map<String, dynamic>,
        );
        if (await File(item.path).exists()) items.add(item);
      } catch (_) {}
    }
    if (mounted) setState(() => _history = items);
  }

  Future<void> _saveHistory() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      'history',
      _history.map((e) => jsonEncode(e.toJson())).toList(),
    );
  }

  Future<void> _pickVideo() async {
    final file = await _pickFile('video/*');
    if (file == null) return;
    await _preview?.dispose();
    final controller = VideoPlayerController.file(File(file.$1));
    await controller.initialize();
    if (!mounted) return;
    setState(() {
      _videoPath = file.$1;
      _videoName = file.$2;
      _videoDuration = controller.value.duration.inMilliseconds / 1000;
      _preview = controller;
      _result = null;
      _error = null;
    });
  }

  Future<void> _pickMusic() async {
    final file = await _pickFile('audio/*');
    if (file == null) return;
    setState(() {
      _musicPath = file.$1;
      _musicName = file.$2;
    });
  }

  Future<void> _edit() async {
    if (_videoPath == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
      _progress = 0;
    });
    try {
      final result = await runEdit(
        EditRequest(
          inputPath: _videoPath!,
          title: _titleCtl.text,
          script: _scriptCtl.text,
          watermark: _watermarkCtl.text,
          musicPath: _musicPath,
          zoom: _zoom,
        ),
        onProgress: (stage, progress) {
          if (mounted) {
            setState(() {
              _stage = stage;
              _progress = progress;
            });
          }
        },
      );
      await _resultPreview?.dispose();
      final controller = VideoPlayerController.file(File(result.outputPath));
      await controller.initialize();
      _history.insert(
        0,
        HistoryItem(
          result.outputPath,
          _titleCtl.text.trim(),
          DateTime.now().millisecondsSinceEpoch,
          result.outputDuration,
        ),
      );
      await _saveHistory();
      if (!mounted) return;
      setState(() {
        _result = result;
        _resultPreview = controller;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '$e';
      });
    }
  }

  Future<void> _saveToGallery(String path) async {
    try {
      if (!await Gal.hasAccess()) await Gal.requestAccess();
      await Gal.putVideo(path, album: 'One Click Editor');
      _snack('গ্যালারিতে সেভ হয়েছে ✓');
    } catch (e) {
      _snack('সেভ করা যায়নি: $e');
    }
  }

  static const _shareChannel = MethodChannel('one_click_editor/share');

  Future<(String, String)?> _pickFile(String mime) async {
    try {
      final res = await _shareChannel.invokeMapMethod<String, String>(
        'pickFile',
        {'mime': mime},
      );
      if (res == null || res['path'] == null) return null;
      return (res['path']!, res['name'] ?? 'file');
    } catch (e) {
      _snack('ফাইল বাছা যায়নি: $e');
      return null;
    }
  }

  Future<void> _shareFile(String path) async {
    try {
      await _shareChannel.invokeMethod('shareFile', {'path': path});
    } catch (e) {
      _snack('শেয়ার করা যায়নি: $e');
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  String _fmtDur(double? s) {
    if (s == null) return '';
    final m = s ~/ 60;
    final sec = (s % 60).round();
    return m > 0 ? '$m মি. $sec সে.' : '$sec সেকেন্ড';
  }

  String get _stageText => switch (_stage) {
    EditStage.probing => 'ভিডিও পড়া হচ্ছে…',
    EditStage.silence => 'চুপ থাকা অংশ খোঁজা হচ্ছে…',
    EditStage.captions => 'ক্যাপশন তৈরি হচ্ছে…',
    EditStage.rendering => 'এডিট চলছে… ফোন গরম হতে পারে, অপেক্ষা করুন',
    EditStage.done => 'হয়ে গেছে!',
    EditStage.failed => 'ব্যর্থ হয়েছে',
  };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 40),
          children: [
            Row(
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(13),
                    gradient: const LinearGradient(
                      colors: [accent, accent2],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                  ),
                  child: const Icon(
                    Icons.play_arrow,
                    color: Color(0xFF1A1200),
                    size: 30,
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'ওয়ান-ক্লিক এডিটর',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        'ভিডিও দিন, বাকিটা নিজে নিজে',
                        style: TextStyle(color: muted, fontSize: 13),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            _sectionTitle('টেমপ্লেট বেছে নিন'),
            Row(
              children: [
                _templateCard(
                  '🎙️',
                  'টকিং-হেড',
                  'কথা বলা ভিডিওতে ক্যাপশন + জুম',
                  active: true,
                ),
                const SizedBox(width: 10),
                _templateCard(
                  '📝',
                  'স্ক্রিপ্ট-টু-ভিডিও',
                  'স্ক্রিপ্ট + ভয়েস থেকে ভিডিও',
                ),
                const SizedBox(width: 10),
                _templateCard(
                  '🛍️',
                  'প্রোডাক্ট প্রোমো',
                  'পণ্যের ছবি থেকে প্রোমো',
                ),
              ],
            ),
            _sectionTitle('ভিডিও'),
            if (_videoPath == null)
              InkWell(
                onTap: _pickVideo,
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 34),
                  decoration: BoxDecoration(
                    color: card,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: line, width: 1.5),
                  ),
                  child: const Column(
                    children: [
                      Text('🎬', style: TextStyle(fontSize: 36)),
                      SizedBox(height: 10),
                      Text(
                        'ভিডিও বেছে নিতে ট্যাপ করুন',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      SizedBox(height: 4),
                      Text(
                        'গ্যালারি থেকে কথা বলা ভিডিও দিন',
                        style: TextStyle(color: muted, fontSize: 13),
                      ),
                    ],
                  ),
                ),
              )
            else ...[
              if (_preview != null)
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: AspectRatio(
                    aspectRatio: _preview!.value.aspectRatio == 0
                        ? 9 / 16
                        : _preview!.value.aspectRatio,
                    child: VideoPlayer(_preview!),
                  ),
                ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '$_videoName · ${_fmtDur(_videoDuration)}',
                      style: const TextStyle(color: muted, fontSize: 13),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton(
                    onPressed: _busy ? null : _pickVideo,
                    child: const Text('বদলান', style: TextStyle(color: accent)),
                  ),
                ],
              ),
            ],
            _label('হুক টাইটেল', 'প্রথম ৩ সেকেন্ডে বড় করে দেখাবে (ঐচ্ছিক)'),
            TextField(
              controller: _titleCtl,
              decoration: const InputDecoration(
                hintText: 'যেমন: এক ক্লিকে ভিডিও এডিট!',
              ),
            ),
            _label(
              'স্ক্রিপ্ট',
              'দিলে ক্যাপশন হুবহু এই লেখা হবে, ভুল হবে না (ঐচ্ছিক)',
            ),
            TextField(
              controller: _scriptCtl,
              maxLines: 4,
              decoration: const InputDecoration(
                hintText: 'ভিডিওতে যা বলেছেন, তা এখানে লিখে দিন…',
              ),
            ),
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                'স্ক্রিপ্ট ছাড়া অটো-ক্যাপশন (ভয়েস শুনে লেখা) পরের ভার্সনে আসবে — '
                'তখন Whisper মডেল ডাউনলোড করতে হবে। এখন স্ক্রিপ্ট না দিলে '
                'ক্যাপশন ছাড়াই এডিট হবে।',
                style: TextStyle(color: muted, fontSize: 12, height: 1.5),
              ),
            ),
            _label('ওয়াটারমার্ক', 'হালকা করে কোণায় থাকবে (ঐচ্ছিক)'),
            TextField(
              controller: _watermarkCtl,
              decoration: const InputDecoration(
                hintText: 'যেমন: nexorashopbd.bond',
              ),
            ),
            _label(
              'ব্যাকগ্রাউন্ড মিউজিক',
              'কথা বলার সময় নিজে কমে যাবে (ঐচ্ছিক)',
            ),
            InkWell(
              onTap: _busy ? null : _pickMusic,
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: card,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: line),
                ),
                child: Row(
                  children: [
                    const Text('🎵 '),
                    Expanded(
                      child: Text(
                        _musicName ?? 'মিউজিক বেছে নিন',
                        style: TextStyle(
                          color: _musicName == null ? muted : Colors.white,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (_musicName != null)
                      GestureDetector(
                        onTap: () => setState(() {
                          _musicPath = null;
                          _musicName = null;
                        }),
                        child: const Icon(Icons.close, size: 18, color: muted),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(
                color: card,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: line),
              ),
              child: Row(
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'অটো জুম',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          'বাক্য অনুযায়ী ক্যামেরা কাছে-দূরে হবে',
                          style: TextStyle(color: muted, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  Switch(
                    value: _zoom,
                    activeThumbColor: accent,
                    onChanged: _busy ? null : (v) => setState(() => _zoom = v),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 22),
            SizedBox(
              height: 56,
              child: ElevatedButton(
                onPressed: (_videoPath == null || _busy) ? null : _edit,
                style: ElevatedButton.styleFrom(
                  backgroundColor: accent,
                  foregroundColor: const Color(0xFF1A1200),
                  disabledBackgroundColor: card2,
                  disabledForegroundColor: muted,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  textStyle: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                child: Text(_busy ? 'এডিট চলছে…' : 'এক ক্লিকে এডিট করুন'),
              ),
            ),
            if (_busy) ...[
              const SizedBox(height: 18),
              LinearProgressIndicator(
                value: _progress.clamp(0.0, 1.0),
                color: accent,
                backgroundColor: card2,
                minHeight: 8,
                borderRadius: BorderRadius.circular(8),
              ),
              const SizedBox(height: 10),
              Text(
                '$_stageText  ${(_progress * 100).round()}%',
                style: const TextStyle(color: muted),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF2A1618),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFF5C2626)),
                ),
                child: Text(
                  _error!,
                  style: const TextStyle(
                    color: Color(0xFFFF8A8A),
                    fontSize: 13,
                    height: 1.5,
                  ),
                ),
              ),
            ],
            if (_result != null) ...[
              _sectionTitle('তৈরি ভিডিও'),
              if (_resultPreview != null)
                GestureDetector(
                  onTap: () {
                    final c = _resultPreview!;
                    c.value.isPlaying ? c.pause() : c.play();
                    setState(() {});
                  },
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: AspectRatio(
                      aspectRatio: 9 / 16,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          VideoPlayer(_resultPreview!),
                          if (!_resultPreview!.value.isPlaying)
                            const Icon(
                              Icons.play_circle_fill,
                              size: 64,
                              color: Colors.white70,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 10),
              Text(
                '${_fmtDur(_result!.inputDuration)} → ${_fmtDur(_result!.outputDuration)} · '
                '${_result!.segmentCount} অংশ জোড়া দেওয়া হয়েছে',
                style: const TextStyle(color: muted, fontSize: 13),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: () => _saveToGallery(_result!.outputPath),
                      icon: const Icon(Icons.download),
                      label: const Text('গ্যালারিতে সেভ'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: const Color(0xFF1A1200),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _shareFile(_result!.outputPath),
                      icon: const Icon(Icons.share),
                      label: const Text('শেয়ার'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: line),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (_history.isNotEmpty) ...[
              _sectionTitle('আগের এডিট'),
              for (final item in _history)
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: card,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: line),
                  ),
                  child: Row(
                    children: [
                      const Text('🎞️', style: TextStyle(fontSize: 22)),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.title.isEmpty ? 'টকিং-হেড এডিট' : item.title,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              _fmtDur(item.duration),
                              style: const TextStyle(
                                color: muted,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.download, color: accent),
                        onPressed: () => _saveToGallery(item.path),
                      ),
                      IconButton(
                        icon: const Icon(Icons.share, color: muted),
                        onPressed: () => _shareFile(item.path),
                      ),
                    ],
                  ),
                ),
            ],
            const SizedBox(height: 24),
            const Text(
              'সব এডিট ফোনেই হয় — ইন্টারনেট লাগে না, ভিডিও কোথাও আপলোড হয় না।',
              textAlign: TextAlign.center,
              style: TextStyle(color: muted, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(0, 26, 0, 12),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 15,
        color: muted,
        fontWeight: FontWeight.w600,
      ),
    ),
  );

  Widget _label(String text, String hint) => Padding(
    padding: const EdgeInsets.fromLTRB(0, 18, 0, 8),
    child: RichText(
      text: TextSpan(
        style: const TextStyle(
          fontFamily: 'HindSiliguri',
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: Colors.white,
        ),
        children: [
          TextSpan(text: text),
          TextSpan(
            text: ' — $hint',
            style: const TextStyle(
              fontWeight: FontWeight.w400,
              color: muted,
              fontSize: 12,
            ),
          ),
        ],
      ),
    ),
  );

  Widget _templateCard(
    String icon,
    String name,
    String desc, {
    bool active = false,
  }) {
    return Expanded(
      child: Opacity(
        opacity: active ? 1 : 0.45,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 16),
          decoration: BoxDecoration(
            color: active ? card2 : card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: active ? accent : line,
              width: active ? 2 : 1,
            ),
          ),
          child: Column(
            children: [
              Text(icon, style: const TextStyle(fontSize: 26)),
              const SizedBox(height: 8),
              Text(
                name,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                active ? desc : 'শীঘ্রই আসছে',
                textAlign: TextAlign.center,
                style: const TextStyle(color: muted, fontSize: 11, height: 1.4),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
