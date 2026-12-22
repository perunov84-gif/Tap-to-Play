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
      home: Lesson(
        prefs,
        assets.listAssets().contains('assets/lesson/intro.wav'),
        hasGuitar: assets.listAssets().contains('assets/lesson/track.wav'),
      ),
    ),
  );
}

class Lesson extends StatefulWidget {
  final SharedPreferences prefs;
  final bool recording;
  final bool hasGuitar;
  const Lesson(this.prefs, this.recording, {this.hasGuitar = false, super.key});
  @override
  State<Lesson> createState() => _LessonState();
}

class _LessonState extends State<Lesson>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  late final progress = AnimationController(vsync: this);
  late bool automatic = p.getBool('autoTempo') ?? false;
  int get speed => bpm <= 39
      ? 1
      : bpm < 78
      ? 2
      : 3;
  bool reference = false, waiting = false;
  void changeSpeed(int value) {
    stop();
    setState(() {
      automatic = value == 0;
      bpm = [78, 39, 59, 78][value];
    });
    p.setInt('tempo', bpm);
    p.setBool('autoTempo', automatic);
  }

  AudioPlayer? audio;
  AudioRecorder? recorder;
  AudioRecorder get rec => recorder ??= AudioRecorder();
  late final p = widget.prefs;
  int restoreBar() {
    final b = p.getInt('bar') ?? 0;
    if (p.getInt('scoreVersion') == 2) return b.clamp(0, bars.length - 1);
    final migrated = b + (b >= 6 ? 1 : 0) + (b >= 17 ? 1 : 0);
    p.setInt('bar', migrated);
    p.setInt('scoreVersion', 2);
    return migrated.clamp(0, bars.length - 1);
  }

  ByteData? track;
  bool synth = false;
  bool preview = false;
  int soundTempo = 78;
  int playbackFirst = 0, playbackLast = 0;
  late int bar = restoreBar(), bpm = p.getInt('tempo') ?? 78;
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
    lessonFills = false;
    WidgetsBinding.instance.addObserver(this);
  }

  AudioPlayer initAudio() {
    final player = AudioPlayer();
    player.onPositionChanged.listen((t) {
      if (!mounted || !playing || original) return;
      final position =
          phrases[playbackFirst].offset +
          t.inMicroseconds / 1000 * (reference ? 1 : soundTempo / 78);
      var b = bar;
      while (b < playbackLast && position >= stopMs(b)) {
        b++;
      }
      final fraction = ((position - phrases[b].offset) / span(b)).clamp(
        0.0,
        1.0,
      );
      progress.value = fraction;
      final i = currentNote(b, fraction);
      if (step != i || b != bar) {
        setState(() {
          if (bar != b) {
            bar = b;
            save();
          }
          step = i;
        });
      }
    });
    player.onPlayerComplete.listen((_) {
      if (!mounted || !playing) return;
      if (reference && bar != playbackLast) {
        bar = playbackLast;
        save();
      }
      progress.reset();
      final advance =
          !preview &&
          (auto || automatic) &&
          !original &&
          !loop &&
          bar < bars.length - 1;
      final repeat = loop && !original && !preview;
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

  bool splashStarted = false;
  Timer? splashTimer;
  void startSplash() {
    if (splashStarted) return;
    splashStarted = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      splashTimer = Timer(const Duration(seconds: 1), () {
        if (!mounted) return;
        setState(() => splash = false);
        // Clear the portrait artwork before asking Android to rotate the activity.
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          if (!mounted) return;
          await SystemChrome.setPreferredOrientations(const [
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ]);
          if (!mounted) return;
          {
            splashTimer = Timer(const Duration(milliseconds: 1200), () {
              if (mounted) setState(() => allowLetterbox = true);
            });
          }
        });
      });
    });
  }

  bool allowLetterbox = false;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      stop();
    }
  }

  @override
  void dispose() {
    splashTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    progress.dispose();
    sub?.cancel();
    recorder?.dispose();
    audio?.dispose();
    super.dispose();
  }

  void save() {
    p.setInt('bar', bar);
  }

  Future<void> stop() async {
    progress.stop();
    progress.reset();
    waiting = false;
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

  Future<void> listen([
    bool source = false,
    bool guitar = false,
    bool demo = false,
  ]) async {
    await stop();
    if (!mounted) return;
    final id = token;
    setState(() {
      playing = true;
      preview = demo;
      soundTempo = demo ? 39 : bpm;
      original = source && !guitar;
      reference = !demo && !original && widget.hasGuitar && (guitar || !synth);
      step = -1;
      playbackFirst = bar;
      playbackLast = reference && (auto || automatic) && !loop
          ? bars.length - 1
          : bar;
    });
    try {
      final player = audio ??= initAudio();
      Source data;
      if (original) {
        data = AssetSource('lesson/intro.wav');
      } else if (reference) {
        track ??= await rootBundle.load('assets/lesson/track.wav');
        if (!mounted || id != token) return;
        data = BytesSource(
          trackSlice(track!, bar, playbackLast, click),
          mimeType: 'audio/wav',
        );
      } else {
        data = BytesSource(
          renderBar(bar, soundTempo, click && !demo),
          mimeType: 'audio/wav',
        );
      }
      await player.setSource(data);
      if (!mounted || id != token) return;
      await player.setPlaybackRate(reference ? bpm / 78 : 1);
      if (!mounted || id != token) return;
      await player.resume();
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
          if (mic == 0 || !mounted || waiting) return;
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
              waiting = true;
              final current = step;
              final last = groupEnd(bar, current);
              progress.value = startOf(bar, current);
              progress
                  .animateTo(
                    startOf(bar, last + 1),
                    duration: Duration(
                      microseconds:
                          (span(bar) *
                                  78000 *
                                  (startOf(bar, last + 1) -
                                      startOf(bar, current)) /
                                  bpm)
                              .round(),
                    ),
                    curve: Curves.linear,
                  )
                  .then((_) {
                    if (!mounted || token != id || mic != 2) return;
                    if (last == attacks(bar) - 1 &&
                        !loop &&
                        (bar + 1 >= bars.length || strum(bar + 1))) {
                      go(bar + 1);
                      return;
                    }
                    setState(() {
                      waiting = false;
                      step = (last + 1) % attacks(bar);
                      if (step == 0) {
                        progress.reset();
                        if (!loop) {
                          bar++;
                          save();
                        }
                      }
                      reading = 'Струна ${6 - stringAt(bar, step)}';
                    });
                  });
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
  Future<void> explain(int index) async {
    final b = bar;
    final pull = technique(b, index) == Technique.pull;
    final n = patterns[b][index];
    final low = int.parse(patterns[b][3][1]),
        high = int.parse(patterns[b][4][1]);
    final finger = high == 3 ? 'мизинцем' : 'указательным пальцем';
    final target = low == 0 ? 'открытая струна' : 'лад $low';
    final hold = low == 0 ? '' : 'Удерживай первый лад указательным пальцем. ';
    final pause = phrases[b].onsets[6] - phrases[b].onsets[5];
    await stop();
    if (!mounted) return;
    final demo = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      pull ? 'P  ·  Срыв' : 'H  ·  Hammer-on',
                      style: const TextStyle(
                        color: Color(0xffca9bff),
                        fontSize: 21,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Закрыть',
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              Text('${bars[b]}   ·   Струна ${n[0]}   ·   ${low}h${high}p$low'),
              const SizedBox(height: 10),
              Text(
                pull
                    ? '$hold Слегка подцепи струну $finger на $high-м ладу и сними палец. Должна зазвучать $target. Следующий щипок через $pause мс при обычной скорости.'
                    : '$hold Щипни струну один раз ($target). Сразу ударь $finger по $high-му ладу рядом с порожком. Затем сделай срыв. Правой рукой повторно не щипай.',
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: () => Navigator.pop(ctx, true),
                icon: const Icon(Icons.slow_motion_video),
                label: const Text('Фрагмент вдвое медленнее'),
              ),
            ],
          ),
        ),
      ),
    );
    if (demo == true && mounted) {
      await listen(false, false, true);
    }
  }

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
                title: Text('Упражнения для гитары'),
                subtitle: Text('Учебная аранжировка   /   Tap to Play 1.3.2'),
              ),
              for (int i = 0; i < parts.length; i++)
                ListTile(
                  leading: Icon(
                    i == part ? Icons.play_arrow : Icons.music_note,
                  ),
                  title: Text(parts[i]),
                  trailing: Text(strum(partStarts[i]) ? 'Бой' : 'Перебор'),
                  onTap: () {
                    Navigator.pop(ctx);
                    go(partStarts[i]);
                  },
                ),
              SwitchListTile(
                title: const Text('Дополнительные ноты'),
                subtitle: const Text('Усложнить первые два фрагмента'),
                value: lessonFills,
                onChanged: (v) {
                  Navigator.pop(ctx);
                  setState(() {
                    lessonFills = v;
                    synth = v;

                    save();
                  });
                },
              ),
              if (widget.hasGuitar)
                SwitchListTile(
                  title: const Text('Учебный синтез вместо записи'),
                  subtitle: const Text('По умолчанию звучит гитара из записи'),
                  value: synth,
                  onChanged: (v) {
                    Navigator.pop(ctx);
                    setState(() {
                      synth = v;
                      if (!v) lessonFills = false;
                    });
                  },
                ),
              if (widget.recording)
                ListTile(
                  leading: const Icon(Icons.headphones),
                  title: const Text('Вступление'),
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
              if (!strum(bar))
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
                title: const Text('Играть фрагменты подряд'),
                value: auto || automatic,
                onChanged: (v) {
                  Navigator.pop(ctx);
                  setState(() {
                    auto = v;
                    if (!v) {
                      automatic = false;
                      p.setBool('autoTempo', false);
                    }
                  });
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
    final size = MediaQuery.sizeOf(context);
    if (splash) {
      final side = min(size.width * .62, 340.0);
      return ColoredBox(
        color: Colors.black,
        child: Center(
          child: Image.asset(
            'assets/ap.webp',
            width: side,
            height: side,
            fit: BoxFit.contain,
            excludeFromSemantics: true,
            frameBuilder: (context, child, frame, synchronous) {
              if (frame != null) startSplash();
              return child;
            },
          ),
        ),
      );
    }
    if (size.width < size.height) {
      if (!allowLetterbox) return const ColoredBox(color: Colors.black);
      return RotatedBox(quarterTurns: 1, child: lessonView());
    }
    return lessonView();
  }

  Widget lessonView() {
    final name = chord(bar, max(0, step));
    final next = bars[bar].contains(' ') && step < 3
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
                      'Упражнения',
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
                      '${parts[part]}  ·  ${strum(bar) ? 'Бой' : 'Перебор'}  ⌄',
                    ),
                  ),
                  Expanded(
                    child: Text(
                      '${bar + 1} / ${bars.length}',
                      textAlign: TextAlign.end,
                    ),
                  ),
                  if (widget.hasGuitar)
                    icon(Icons.headphones, 'Гитара из записи', () {
                      if (lessonFills) {
                        setState(() {
                          lessonFills = false;
                          synth = false;
                        });
                      }
                      listen(true, true);
                    }, reference && playing),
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
                            child: LayoutBuilder(
                              builder: (context, box) {
                                final cell =
                                    box.maxWidth * .89 / max(8, attacks(bar));
                                final u = box.maxHeight / 8.8;
                                return Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    CustomPaint(
                                      painter: Score(
                                        bar,
                                        step,
                                        hint,
                                        progress,
                                        (playing && !original) || waiting,
                                      ),
                                    ),
                                    for (int i = 4; i <= 5; i++)
                                      if (technique(bar, i) != null)
                                        Positioned(
                                          left:
                                              box.maxWidth * .085 +
                                              cell * i -
                                              min(22.0, cell / 2),
                                          top: max(
                                            0.0,
                                            (int.parse(patterns[bar][i][0]) -
                                                        .38) *
                                                    u -
                                                22,
                                          ),
                                          width: min(44.0, cell),
                                          height: 44,
                                          child: Semantics(
                                            button: true,
                                            label: i == 4
                                                ? 'Hammer-on'
                                                : 'Срыв',
                                            child: GestureDetector(
                                              key: ValueKey('tech$i'),
                                              behavior: HitTestBehavior.opaque,
                                              onTap: () => explain(i),
                                              child: const SizedBox.expand(),
                                            ),
                                          ),
                                        ),
                                  ],
                                );
                              },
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
                    Text(
                      original
                          ? (reference
                                ? 'Гитара · такт ${bar + 1}'
                                : 'Вступление из MP3')
                          : reading,
                    ),
                    icon(Icons.close, 'Остановить', stop, true),
                  ],
                )
              else
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      TextButton(
                        onPressed: bar == 0 ? null : () => go(bar - 1),
                        child: const Text('‹  Назад'),
                      ),
                      PopupMenuButton<int>(
                        tooltip: 'Скорость',
                        onSelected: changeSpeed,
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 1, child: Text('1 · Медленно')),
                          PopupMenuItem(value: 2, child: Text('2 · Умеренно')),
                          PopupMenuItem(
                            value: 3,
                            child: Text('3 · Обычный темп'),
                          ),
                          PopupMenuItem(
                            value: 0,
                            child: Text('Авто · подряд в обычном темпе'),
                          ),
                        ],
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: 12,
                            horizontal: 4,
                          ),
                          child: Text(
                            automatic ? 'Авто ▾' : 'Скорость $speed ▾',
                          ),
                        ),
                      ),
                      icon(Icons.repeat_one, 'Повтор фрагмента', () {
                        final restart = playing;
                        setState(() => loop = !loop);
                        if (restart) listen();
                      }, loop),
                      FilledButton.icon(
                        onPressed: playing ? stop : listen,
                        icon: Icon(playing ? Icons.stop : Icons.play_arrow),
                        label: Text(
                          playing
                              ? 'Стоп'
                              : synth
                              ? 'Синтез'
                              : 'Слушать',
                        ),
                      ),
                      icon(
                        Icons.mic,
                        strum(bar) ? 'Тюнер' : 'Проверять ноты',
                        () => microphone(strum(bar) ? 1 : 2),
                      ),
                      TextButton(
                        onPressed: () =>
                            go(bar == bars.length - 1 ? 0 : bar + 1),
                        child: Text(
                          bar == bars.length - 1 ? 'Сначала' : 'Далее  ›',
                        ),
                      ),
                    ],
                  ),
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
  final bool teaching = lessonFills;
  final int bar, step;
  final bool hint;
  final Animation<double> progress;
  final bool running;
  Score(this.bar, this.step, this.hint, this.progress, this.running)
    : super(repaint: progress);
  @override
  bool shouldRepaint(Score old) =>
      old.teaching != teaching ||
      old.bar != bar ||
      old.step != step ||
      old.hint != hint ||
      old.running != running;
  @override
  void paint(Canvas c, Size size) {
    final w = size.width,
        h = size.height,
        u = h / 8.8,
        fs = min(w / max(18, attacks(bar) * 2.1), u * .94);
    if (!strum(bar)) {
      for (int j = 0; j < 6; j++) {
        final y = u * (j + 1.6);
        label(c, '123456'[j], w * .045, y, fs * .69, Colors.white60);
        c.drawLine(
          Offset(w * .08, y),
          Offset(w * .98, y),
          Paint()
            ..color = Colors.white38
            ..strokeWidth = 1 + j * .18,
        );
      }
    }
    for (int i = 0; i < attacks(bar); i++) {
      final cell = .89 / max(8, attacks(bar));
      final x = w * (.085 + (i + .5) * cell);
      if (i == 0 || i == 3 && bars[bar].contains(' ')) {
        label(c, chord(bar, i), x, u * .48, fs * .92);
      }
      if (i == attacks(bar) - 1 && startOf(bar, i) < .68 && i <= 7) {
        label(c, 'Держи', w * .87, u * .5, fs * .68, const Color(0xffc79aff));
      }
      final active = running
          ? currentNote(bar, progress.value) == i
          : i == step;
      if (running || step >= 0) {
        final v = running
            ? ((progress.value - startOf(bar, i)) /
                      (startOf(bar, i + 1) - startOf(bar, i)))
                  .clamp(0.0, 1.0)
            : (i < step ? 1.0 : 0.0);
        final rect = Rect.fromLTWH(
          x - w * cell * .47,
          u * 7.49,
          w * (i == attacks(bar) - 1 ? .975 - x / w + cell * .47 : cell * .94),
          4,
        );
        c.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(2)),
          Paint()..color = Colors.white24,
        );
        if (v > 0) {
          c.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(rect.left, rect.top, rect.width * v, 4),
              const Radius.circular(2),
            ),
            Paint()..color = const Color(0xffb87aff),
          );
        }
      }
      if (active) {
        c.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x - w * .043, u, w * .086, u * 6.2),
            const Radius.circular(12),
          ),
          Paint()..color = const Color(0x554c219d),
        );
      }
      final tech = technique(bar, i);
      if (tech != null) {
        final y = (int.parse(patterns[bar][i][0]) + .6) * u;
        final dx = w * cell;
        final mid = x - dx / 2;
        final violet = active
            ? const Color(0xffe7caff)
            : const Color(0xffbc83ff);
        final path = Path()
          ..moveTo(x - dx + fs * .39, y - fs * .45)
          ..quadraticBezierTo(mid, y - u * 1.03, x - fs * .39, y - fs * .45);
        c.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..color = violet
            ..strokeWidth = active ? 2.8 : 1.7,
        );
        c.drawCircle(
          Offset(mid, y - 1.14 * u),
          fs * .40,
          Paint()..color = Colors.black,
        );
        label(
          c,
          tech == Technique.hammer ? 'H' : 'P',
          mid,
          y - 1.14 * u,
          fs * .71,
          violet,
        );
      }
      if (strum(bar)) {
        label(
          c,
          patterns[bar][i],
          x,
          h * .47,
          fs * 1.85,
          active ? Colors.white : Colors.white70,
        );
      } else {
        for (final tone in notes(bar, i)) {
          final s = 6 - int.parse(tone[0]), y = (6.6 - s) * u;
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
      }
      label(
        c,
        fingerHint(bar, i, hint),
        x,
        h * .91,
        fs * .76,
        active ? Colors.white : Colors.white54,
      );
    }
  }
}
