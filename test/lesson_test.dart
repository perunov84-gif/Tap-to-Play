import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tap_to_play/music.dart';
import 'package:tap_to_play/main.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:material_ui/material_ui.dart';

void main() {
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
      for (int i = 0; i < 8; i++) {
        expect(fret(b, i, stringAt(b, i)), greaterThanOrEqualTo(0));
      }
      expect(
        renderBar(b, 78, true).length,
        44 + 2 * (22050 * 240 / 78).round(),
      );
    }
  });
  testWidgets('landscape and chord hints', (t) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await t.binding.setSurfaceSize(const Size(640, 320));
    await t.pumpWidget(MaterialApp(home: Lesson(prefs, false)));
    await t.runAsync(() async {
      await precacheImage(
        const AssetImage('assets/ap.webp'),
        t.element(find.byType(Lesson)),
      );
    });
    await t.pump();
    await t.pump(const Duration(seconds: 2));
    await t.pump();
    expect(find.text('Dm'), findsOneWidget);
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
  });
}
