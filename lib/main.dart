import 'dart:typed_data' show Endian;
import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:record/record.dart';

import 'music.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  final prefs = await SharedPreferences.getInstance();
  final assets = await AssetManifest.loadFromAssetBundle(rootBundle);
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: Colors.black,
        colorScheme: const ColorScheme.dark(
          primary: Colors.white,
          onPrimary: Colors.black,
        ),
      ),
      home: Lesson(prefs, assets.listAssets().contains('assets/intro.wav')),
    ),
  );
}

class Lesson extends StatefulWidget {
  final SharedPreferences prefs;
  final bool recording;
  const Lesson(this.prefs, this.recording, {super.key});
  @override
  State<Lesson> createState() => _LessonState();
}

class _LessonState extends State<Lesson> with WidgetsBindingObserver {
  AudioPlayer? audio;
  AudioRecorder? recorder;
  AudioRecorder get rec => recorder ??= AudioRecorder();
  late final p = widget.prefs;
  late int bar = (p.getInt('bar') ?? 0).clamp(0, bars.length - 1),
      bpm = p.getInt('tempo') ?? 78;
  late bool hint = p.getBool('hint') ?? true;
  bool splash = true,
      playing = false,
      loop = false,
      click = false,
      original = false,
      auto = false;
  int step = -1, mic = 0, token = 0, hits = 0;
  String reading = '';
  StreamSubscription<Uint8List>? sub;
  int get part => section(bar);
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  AudioPlayer initAudio() {
    final player = AudioPlayer();
    player.onPositionChanged.listen((t) {
      if (!mounted || !playing || original) return;
      final i = (t.inMilliseconds * bpm ~/ 30000).clamp(0, 7);
      if (step != i) setState(() => step = i);
    });
    player.onPlayerComplete.listen((_) {
      if (!mounted || !playing) return;
      final advance = auto && !original && !loop && bar < bars.length - 1;
      final repeat = loop && !original;
      setState(() {
        playing = false;
        step = -1;
        original = false;
        if (advance) {
          bar++;
          save();
        }
      });
      if (advance || repeat) listen();
    });
    return player;
  }

  bool prepared = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (prepared) return;
    prepared = true;
    precacheImage(const AssetImage('assets/ap.webp'), context).then((_) {
      if (!mounted) return;
      setState(() => ready = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        Future.delayed(const Duration(seconds: 1), () {
          if (mounted) setState(() => splash = false);
        });
      });
    });
  }

  bool ready = false;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      stop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    sub?.cancel();
    recorder?.dispose();
    audio?.dispose();
    super.dispose();
  }

  void save() {
    p.setInt('bar', bar);
  }

  Future<void> stop() async {
    token++;
    final hadMic = mic != 0;
    setState(() {
      playing = false;
      original = false;
      mic = 0;
      step = -1;
      hits = 0;
      reading = '';
    });
    await sub?.cancel();
    sub = null;
    if (hadMic) await rec.stop();
    await audio?.stop();
  }

  void message(String t) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
    }
  }

  Future<void> listen([bool source = false]) async {
    await stop();
    if (!mounted) return;
    setState(() {
      playing = true;
      original = source;
      step = source ? -1 : 0;
    });
    try {
      await (audio ??= initAudio()).play(
        source
            ? AssetSource('intro.wav')
            : BytesSource(renderBar(bar, bpm, click), mimeType: 'audio/wav'),
      );
    } catch (_) {
      await stop();
      message('Не удалось запустить звук');
    }
  }

  void go(int n) {
    stop();
    setState(() {
      bar = n.clamp(0, bars.length - 1);
      save();
    });
  }

  Future<void> microphone(int mode) async {
    await stop();
    final id = token;
    try {
      if (!await rec.hasPermission()) {
        message('Для тюнера и проверки нот нужен доступ к микрофону');
        return;
      }
      if (!mounted || token != id) return;
      final stream = await rec.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: 16000,
          numChannels: 1,
        ),
      );
      if (!mounted || token != id) {
        await rec.stop();
        return;
      }
      setState(() {
        mic = mode;
        step = mode == 2 ? 0 : -1;
        reading = 'Сыграй одну ноту';
      });
      final buffer = <int>[];
      sub = stream.listen(
        (bytes) {
          if (mic == 0 || !mounted) return;
          final data = ByteData.sublistView(bytes);
          for (int i = 0; i + 1 < bytes.length; i += 2) {
            buffer.add(data.getInt16(i, Endian.little));
          }
          if (buffer.length < 1024) return;
          final frame = buffer.sublist(buffer.length - 1024);
          buffer.clear();
          final f = frame.any((v) => v.abs() > 180) ? pitch(frame) : null;
          if (f == null) {
            hits = 0;
            return;
          }
          final s = mic == 1
              ? List.generate(6, (i) => i).reduce(
                  (a, b) => log(f / tuning[a]).abs() < log(f / tuning[b]).abs()
                      ? a
                      : b,
                )
              : stringAt(bar, step);
          final target = mic == 1 ? tuning[s] : hz(bar, step, s);
          final cents = (1200 * log(f / target) / ln2).round();
          setState(() {
            reading =
                '${mic == 1 ? ['E2', 'A2', 'D3', 'G3', 'B3', 'E4'][s] : 'Струна ${6 - s}'}   ${f.round()} Гц   ${cents.abs() < 6 ? '✓' : '${cents > 0 ? '+' : ''}$cents ц'}';
            hits = cents.abs() < 40 ? hits + 1 : 0;
            if (mic == 2 && hits >= 2) {
              hits = 0;
              step++;
              if (step == 8) {
                step = 0;
                if (!loop) {
                  if (bar == 17) {
                    go(18);
                  } else {
                    bar++;
                    save();
                  }
                }
              }
            }
          });
        },
        onError: (_) {
          stop();
          message('Микрофон недоступен');
        },
      );
    } catch (_) {
      await stop();
      message('Не удалось включить микрофон');
    }
  }

  Widget icon(
    IconData i,
    String label,
    VoidCallback action, [
    bool active = false,
  ]) => IconButton(
    tooltip: label,
    onPressed: action,
    icon: Icon(i, color: active ? Colors.white : Colors.grey.shade500),
  );
  void menu() {
    stop();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ListTile(
                title: Text('Синий дым  ·  Многоточие'),
                subtitle: Text('Учебная аранжировка   /   Tap to Play 1.0.0'),
              ),
              for (int i = 0; i < 3; i++)
                ListTile(
                  leading: Icon(
                    i == part ? Icons.play_arrow : Icons.music_note,
                  ),
                  title: Text(parts[i]),
                  trailing: Text(i == 2 ? 'Бой' : 'Перебор'),
                  onTap: () {
                    Navigator.pop(ctx);
                    go([0, 7, 18][i]);
                  },
                ),
              if (widget.recording)
                ListTile(
                  leading: const Icon(Icons.headphones),
                  title: const Text('Вступление из MP3  ·  0:21'),
                  onTap: () {
                    Navigator.pop(ctx);
                    listen(true);
                  },
                ),
              ListTile(
                leading: const Icon(Icons.tune),
                title: const Text('Тюнер  ·  E A D G B E'),
                onTap: () {
                  Navigator.pop(ctx);
                  microphone(1);
                },
              ),
              if (part < 2)
                ListTile(
                  leading: const Icon(Icons.mic),
                  title: const Text('Переход по сыгранным нотам'),
                  onTap: () {
                    Navigator.pop(ctx);
                    microphone(2);
                  },
                ),
              SwitchListTile(
                title: const Text('Метроном при прослушивании'),
                value: click,
                onChanged: (v) {
                  Navigator.pop(ctx);
                  setState(() => click = v);
                },
              ),
              SwitchListTile(
                title: const Text('Играть такты подряд'),
                value: auto,
                onChanged: (v) {
                  Navigator.pop(ctx);
                  setState(() => auto = v);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (splash) {
      return Scaffold(
        body: Center(
          child: ready
              ? Image.asset(
                  'assets/ap.webp',
                  width: min(MediaQuery.sizeOf(context).width * .62, 340),
                )
              : null,
        ),
      );
    }
    final name = chord(bar, max(0, step));
    final next = bars[bar].contains(' ') && step < 4
        ? chord(bar, 4)
        : bar + 1 < bars.length
        ? chord(bar + 1, 0)
        : 'Финиш';
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          child: Column(
            children: [
              Row(
                children: [
                  icon(Icons.menu, 'Урок и настройки', menu, true),
                  const Expanded(
                    child: Text(
                      'Синий дым',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 18,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: menu,
                    child: Text(
                      '${parts[part]}  ·  ${part == 2 ? 'Бой' : 'Перебор'}  ⌄',
                    ),
                  ),
                  Expanded(
                    child: Text(
                      '${bar + 1} / ${bars.length}',
                      textAlign: TextAlign.end,
                    ),
                  ),
                  icon(Icons.grid_on, 'Подсказка аккорда', () {
                    setState(() => hint = !hint);
                    p.setBool('hint', hint);
                  }, hint),
                ],
              ),
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onLongPress: menu,
                  onHorizontalDragEnd: (d) {
                    if ((d.primaryVelocity ?? 0).abs() > 80) {
                      go(bar + (d.primaryVelocity! < 0 ? 1 : -1));
                    }
                  },
                  child: LayoutBuilder(
                    builder: (context, c) => GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapUp: (d) => go(
                        bar + (d.localPosition.dx < c.maxWidth * .25 ? -1 : 1),
                      ),
                      child: Row(
                        children: [
                          if (hint)
                            SizedBox(
                              width: c.maxWidth * .19,
                              child: Column(
                                children: [
                                  Text(
                                    name,
                                    style: TextStyle(
                                      fontSize: min(32, c.maxHeight * .2),
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  Expanded(
                                    child: AspectRatio(
                                      aspectRatio: 1.2,
                                      child: CustomPaint(
                                        painter: Diagram(name),
                                      ),
                                    ),
                                  ),
                                  Text(
                                    'Далее  $next',
                                    style: const TextStyle(
                                      color: Colors.white60,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          Expanded(
                            child: CustomPaint(
                              size: Size.infinite,
                              painter: Score(bar, step, hint),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (mic != 0 || original)
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(original ? 'Вступление из MP3' : reading),
                    icon(Icons.close, 'Остановить', stop, true),
                  ],
                )
              else
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    TextButton(
                      onPressed: () {
                        stop();
                        setState(
                          () => bpm = switch (bpm) {
                            78 => 39,
                            39 => 59,
                            59 => 20,
                            _ => 78,
                          },
                        );
                        p.setInt('tempo', bpm);
                      },
                      child: Text('$bpm BPM'),
                    ),
                    icon(
                      Icons.repeat_one,
                      'Повтор такта',
                      () => setState(() => loop = !loop),
                      loop,
                    ),
                    FilledButton.icon(
                      onPressed: playing ? stop : listen,
                      icon: Icon(playing ? Icons.stop : Icons.play_arrow),
                      label: Text(playing ? 'Стоп' : 'Слушать'),
                    ),
                    icon(
                      Icons.mic,
                      part == 2 ? 'Тюнер' : 'Проверять ноты',
                      () => microphone(part == 2 ? 1 : 2),
                    ),
                    TextButton(
                      onPressed: () => go(bar == bars.length - 1 ? 0 : bar + 1),
                      child: Text(
                        bar == bars.length - 1 ? 'Сначала' : 'Дальше  ›',
                      ),
                    ),
                  ],
                ),
              LinearProgressIndicator(
                value: (bar + 1) / bars.length,
                minHeight: 2,
                backgroundColor: Colors.white12,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

void label(
  Canvas c,
  String t,
  double x,
  double y,
  double size, [
  Color color = Colors.white,
]) {
  final painter = TextPainter(
    text: TextSpan(
      text: t,
      style: TextStyle(
        color: color,
        fontSize: size,
        fontWeight: FontWeight.w600,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  painter.paint(c, Offset(x - painter.width / 2, y - painter.height / 2));
}

class Diagram extends CustomPainter {
  final String name;
  Diagram(this.name);
  @override
  bool shouldRepaint(Diagram old) => old.name != name;
  @override
  void paint(Canvas c, Size size) {
    final u = min(size.width / 7, size.height / 5.5),
        x = size.width / 2 - 2.5 * u,
        y = size.height / 2 - 1.5 * u;
    final line = Paint()..color = Colors.white54;
    for (int i = 0; i <= 4; i++) {
      line.strokeWidth = i == 0 ? 3 : 1;
      c.drawLine(Offset(x, y + i * u), Offset(x + 5 * u, y + i * u), line);
    }
    for (int i = 0; i < 6; i++) {
      final a = x + u * i;
      c.drawLine(Offset(a, y), Offset(a, y + 4 * u), line);
      final f = int.tryParse(shapes[name]![i]) ?? -1;
      if (f > 0) {
        c.drawCircle(
          Offset(a, y + (f - .5) * u),
          u * .36,
          Paint()..color = Colors.white,
        );
      } else {
        label(c, f == 0 ? '○' : '×', a, y - .6 * u, u * .75);
      }
    }
  }
}

class Score extends CustomPainter {
  final int bar, step;
  final bool hint;
  Score(this.bar, this.step, this.hint);
  @override
  bool shouldRepaint(Score old) =>
      old.bar != bar || old.step != step || old.hint != hint;
  @override
  void paint(Canvas c, Size size) {
    final w = size.width,
        h = size.height,
        u = h / 8.8,
        fs = min(w / 18, u * .94);
    if (section(bar) < 2) {
      for (int j = 0; j < 6; j++) {
        final y = u * (j + 1.6);
        label(c, 'eBGDAE'[j], w * .045, y, fs * .69, Colors.white60);
        c.drawLine(
          Offset(w * .08, y),
          Offset(w * .98, y),
          Paint()
            ..color = Colors.white38
            ..strokeWidth = 1 + j * .18,
        );
      }
    }
    for (int i = 0; i < 8; i++) {
      final x = w * (.14 + i * .112);
      if (i == 0 || i == 4 && bars[bar].contains(' ')) {
        label(c, chord(bar, i), x, u * .48, fs * .92);
      }
      final active = i == step;
      if (active) {
        c.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x - w * .043, u, w * .086, u * 6.2),
            const Radius.circular(12),
          ),
          Paint()..color = Colors.white12,
        );
      }
      if (section(bar) == 2) {
        label(
          c,
          strokes[i].isEmpty ? '·' : strokes[i],
          x,
          h * .47,
          fs * 1.85,
          active ? Colors.white : Colors.white70,
        );
      } else {
        final s = stringAt(bar, i), y = (6.6 - s) * u;
        c.drawCircle(
          Offset(x, y),
          fs * .63,
          Paint()..color = active ? Colors.white : Colors.black,
        );
        label(
          c,
          '${fret(bar, i, s)}',
          x,
          y,
          fs,
          active ? Colors.black : Colors.white,
        );
      }
      label(
        c,
        section(bar) == 2 || !hint ? '1и2и3и4и'[i] : 'pimiaimi'[i],
        x,
        h * .91,
        fs * .76,
        active ? Colors.white : Colors.white54,
      );
    }
  }
}
