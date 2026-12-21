import 'dart:io';
import 'dart:typed_data';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tap_to_play/music.dart';
import 'package:tap_to_play/main.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('Both arrangements preserve connected notes and waits', () {
    addTearDown(() => lessonFills = false);
    for (final mode in [false, true]) {
      lessonFills = mode;
      int pairs = 0;
      for (int b = 0; b < phrases.length; b++) {
        expect(patterns[b].length, attacks(b));
        expect(
          technique(b, 5),
          technique(b, 4) == null ? null : Technique.pull,
        );
        for (int i = 0; i < attacks(b); i++) {
          expect(startOf(b, i), lessThan(startOf(b, i + 1)), reason: '$b / $i');
          if (technique(b, i) == Technique.hammer) {
            pairs++;
            expect(groupEnd(b, i - 1), i + 1);
            expect(fingerHint(b, i, true), '');
            expect(fingerHint(b, i + 1, true), '');
            expect(patterns[b][i - 1], patterns[b][i + 1]);
            expect(stringAt(b, i), stringAt(b, i - 1));
          }
        }
        expect(renderBar(b, 39, false).length, greaterThan(44));
      }
      expect(pairs, 2);
      expect(attacks(0), mode ? 9 : 7);
      expect(attacks(1), mode ? 9 : 7);
    }
  });

  test('Every note fits the recording and every fragment is contiguous', () {
    expect(phrases.length, 6);
    expect(phrases.first.offset, 0);
    expect(currentNote(0, 0), -1);
    expect(currentNote(0, .99), 6);
    expect(chord(4, 0), 'Em');
    expect(partStarts.length, parts.length);
    for (int b = 0; b < phrases.length; b++) {
      expect(patterns[b].length, attacks(b));
      for (int i = 0; i < attacks(b); i++) {
        expect(startOf(b, i), greaterThanOrEqualTo(0));
        expect(startOf(b, i + 1), greaterThan(startOf(b, i)));
        expect(currentNote(b, startOf(b, i)), i);
        expect(shapes.containsKey(chord(b, i)), true);
        if (!strum(b)) {
          for (final n in notes(b, i)) {
            final k = 6 - int.parse(n[0]);
            expect(fret(b, i, k), inInclusiveRange(0, 12));
          }
        }
      }
    }
  });
  final file = File('assets/lesson/track.wav');
  if (file.existsSync()) {
    test('PCM fragments join exactly to the original track', () {
      final raw = file.readAsBytesSync();
      final source = ByteData.sublistView(raw);
      int pos = 44;
      for (int b = 0; b < phrases.length; b++) {
        final cut = trackSlice(source, b, b, false);
        final next = pos + cut.length - 44;
        if (!Uint8List.sublistView(
          raw,
          pos,
          next,
        ).asMap().entries.every((v) => cut[44 + v.key] == v.value)) {
          fail('audio mismatch at $b');
        }
        pos = next;
      }
      expect(pos, raw.length);
      expect(
        trackSlice(source, 0, phrases.length - 1, true).length,
        raw.length,
      );
    });
  }
  test('tuning and notes', () {
    for (final f in tuning) {
      final actual = pitch(
        List.generate(
          1024,
          (i) => (9000 * sin(i * f * 2 * pi / 16000)).round(),
        ),
      );
      expect(actual, closeTo(f, 1));
    }
    expect(pitch(List.filled(1024, 0)), isNull);
    for (int b = 0; b < bars.length; b++) {
      for (int i = 0; i < attacks(b) && !strum(b); i++) {
        expect(fret(b, i, stringAt(b, i)), greaterThanOrEqualTo(0));
      }
      expect(
        renderBar(b, 78, true).length,
        44 + 2 * (22050 * span(b) / 1000).round(),
      );
    }
  });
  testWidgets('landscape and chord hints', (t) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 640);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(MaterialApp(home: Lesson(prefs, false)));
    await t.runAsync(() async {
      await precacheImage(
        const AssetImage('assets/ap.webp'),
        t.element(find.byType(Lesson)),
      );
    });
    await t.pump();
    await t.pump();
    final logo = find.byType(Image);
    expect(t.getSize(logo).width, closeTo(198.4, .01));
    expect(t.getCenter(logo), const Offset(160, 320));
    await t.pump(const Duration(milliseconds: 999));
    expect(logo, findsOneWidget);
    await t.pump(const Duration(milliseconds: 1));
    expect(logo, findsNothing);
    expect(find.text('Dm'), findsNothing);
    t.view.physicalSize = const Size(640, 320);
    await t.pump();
    await t.pump(const Duration(milliseconds: 1250));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    expect(logo, findsNothing);
    expect(find.text('Dm'), findsOneWidget);
    for (final k in [4, 5]) {
      await t.tap(find.byKey(ValueKey('tech$k')));
      await t.pumpAndSettle();
      expect(
        find.text(k == 4 ? 'H  ·  Hammer-on' : 'P  ·  Срыв'),
        findsOneWidget,
      );
      await t.tap(find.byTooltip('Закрыть'));
      await t.pumpAndSettle();
      expect(find.text('Dm'), findsOneWidget);
    }
    await t.tap(find.byTooltip('Подсказка аккорда'));
    await t.pump();
    expect(find.text('Dm'), findsNothing);
    expect(prefs.getBool('hint'), false);
    await t.tapAt(const Offset(450, 145));
    await t.pump();
    expect(prefs.getInt('bar'), 1);
    await t.tapAt(const Offset(70, 145));
    await t.pump();
    expect(prefs.getInt('bar'), 0);
    await t.tap(find.text('Далее  ›'));
    await t.pump();
    expect(prefs.getInt('bar'), 1);
    await t.tap(find.text('‹  Назад'));
    await t.pump();
    expect(prefs.getInt('bar'), 0);
    await t.tap(find.byTooltip('Скорость'));
    await t.pumpAndSettle();
    await t.tap(find.text('1 · Медленно'));
    await t.pumpAndSettle();
    expect(prefs.getInt('tempo'), 39);
    expect(find.text('Скорость 1 ▾'), findsOneWidget);
  });
}
