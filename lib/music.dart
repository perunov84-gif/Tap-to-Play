import 'exercise.dart';
export 'exercise.dart';

import 'dart:math';
import 'dart:typed_data';

const shapes = {
  'Am': 'x02210',
  'Dm': 'xx0231',
  'C': 'x32010',
  'E': '022100',
  'F': 'xx3211',
  'G': '320003',
  'Em': '022000',
  'Emadd9': '024000',
  'Fadd9': 'xx3213',
};
const tuning = [82.407, 110.0, 146.832, 195.998, 246.942, 329.628];
final bars = phrases.map((f) => f.name).toList();
final basePatterns = basePhrases.map((f) => f.pattern.split(' ')).toList();
final fillPatterns = withFills.map((f) => f.pattern.split(' ')).toList();
List<List<String>> get patterns => lessonFills ? fillPatterns : basePatterns;

enum Technique { hammer, pull }

Technique? technique(int b, int i) {
  if (strum(b) || attacks(b) < 6 || i < 4 || i > 5) return null;
  final motif = patterns[b].sublist(3, 6).join(' ');
  if (!const {'10 11 10', '20 21 20', '11 13 11', '21 23 21'}.contains(motif)) {
    return null;
  }
  return i == 4 ? Technique.hammer : Technique.pull;
}

int groupEnd(int b, int i) {
  while (i + 1 < attacks(b) && technique(b, i + 1) != null) {
    i++;
  }
  return i;
}

String fingerHint(int b, int i, bool showHands) {
  if (strum(b)) return '${i + 1}';
  if (technique(b, i) != null) return '';
  if (notes(b, i).length > 1) {
    return lessonFills && b >= 0 && b < 2 && i >= basePhrases[b].onsets.length
        ? (i == basePhrases[b].onsets.length ? '↓' : '↑')
        : '＋';
  }
  return showHands ? 'pppima'[stringAt(b, i)] : '${i + 1}';
}

int section(int b) => partStarts.lastIndexWhere((start) => start <= b);
bool strum(int b) => phrases[b].strum;
int attacks(int b) => phrases[b].onsets.length;
int stopMs(int b) => b + 1 < bars.length ? phrases[b + 1].offset : endMs;
int span(int b) => stopMs(b) - phrases[b].offset;
double startOf(int b, int i) =>
    i == attacks(b) ? 1 : (phrases[b].onsets[i] - phrases[b].offset) / span(b);
int currentNote(int b, double fraction) {
  for (int i = 0; i < attacks(b); i++) {
    if (fraction < startOf(b, i)) return i - 1;
  }
  return attacks(b) - 1;
}

String chord(int b, int i) =>
    i < 3 ? bars[b].split(' ').first : bars[b].split(' ').last;
List<String> notes(int b, int i) => patterns[b][i].split('+');
int stringAt(int b, int i) => 6 - int.parse(notes(b, i).first[0]);
int fret(int b, int i, int s) => strum(b)
    ? int.tryParse(shapes[chord(b, i)]![s]) ?? -1
    : int.parse(notes(b, i).firstWhere((n) => n[0] == '${6 - s}')[1]);
double hz(int b, int i, int s) => tuning[s] * pow(2, fret(b, i, s) / 12);

/// Cut PCM on sample boundaries. Adjacent phrases share a boundary.
Uint8List trackSlice(ByteData source, int first, int last, bool click) {
  final from = (phrases[first].offset * rate / 1000).round();
  final to = min(
    (stopMs(last) * rate / 1000).round(),
    (source.lengthInBytes - 44) ~/ 2,
  );
  final size = (to - from) * 2;
  final data = Uint8List(size + 44);
  final input = Uint8List.sublistView(source);
  data.setRange(0, 44, input);
  data.setRange(44, data.length, input, 44 + 2 * from);
  final bytes = ByteData.sublistView(data);
  bytes.setUint32(4, size + 36, Endian.little);
  bytes.setUint32(40, size, Endian.little);
  if (click) {
    for (int b = first; b <= last; b++) {
      final beats = (span(b) * 78 / 60000).round().clamp(1, 5);
      for (int k = 0; k < beats; k++) {
        final at =
            ((phrases[b].onsets.first + k * 60000 / 78) * rate / 1000).round() -
            from;
        for (int i = 0; i < 650 && at + i < to - from; i++) {
          final off = 44 + 2 * (at + i);
          final tick =
              sin(2 * pi * i * (k == 0 ? 1450 : 950) / rate) *
              6500 *
              exp(-i / 145);
          bytes.setInt16(
            off,
            (bytes.getInt16(off, Endian.little) + tick).round().clamp(
              -32768,
              32767,
            ),
            Endian.little,
          );
        }
      }
    }
  }
  return data;
}

int? nextAttackOnString(int b, int i, String string, int length) {
  for (int k = i + 1; k < attacks(b); k++) {
    if (notes(b, k).any((n) => n[0] == string)) {
      return (length * startOf(b, k)).round();
    }
  }
  return null;
}

const rate = 22050;
Uint8List renderBar(int bar, int bpm, bool click) {
  final beat = rate * span(bar) * 78 / (8000 * bpm);
  final samples = Float64List((beat * 8).round());
  void pluck(
    double f,
    int start,
    double volume, {
    bool tick = false,
    Technique? legato,
    int? cut,
  }) {
    final limit = min((cut ?? samples.length) - start, tick ? 900 : 45000);
    final w = 2 * pi * f / rate;
    for (int i = 0; i < limit; i++) {
      final phase = i * w;
      samples[start + i] +=
          volume *
          min(1, i / (legato == null ? 55 : 110)) *
          min(1, (limit - i) / 80) *
          exp(-i / (tick ? 150 : 8300)) *
          (sin(phase) +
              .37 * sin(phase * 2.001) +
              .19 * sin(phase * 3.002) +
              .09 * sin(phase * 4.003));
    }
  }

  if (click) {
    for (int i = 0; i < samples.length; i += (rate * 60 / bpm).round()) {
      pluck(i == 0 ? 1400 : 950, i, .25, tick: true);
    }
  }
  for (int i = 0; i < attacks(bar); i++) {
    final at = (samples.length * startOf(bar, i)).round();
    if (!strum(bar)) {
      for (final note in notes(bar, i)) {
        pluck(
          hz(bar, i, 6 - int.parse(note[0])),
          at,
          (technique(bar, i) == null ? .4 : .31) / sqrt(notes(bar, i).length),
          legato: technique(bar, i),
          cut: nextAttackOnString(bar, i, note[0], samples.length),
        );
      }
    } else {
      for (int k = 0; k < 6; k++) {
        final s = patterns[bar][i] == '↓' ? k : 5 - k;
        if (fret(bar, i, s) >= 0) pluck(hz(bar, i, s), at + k * 180, .12);
      }
    }
  }
  final bytes = ByteData(44 + samples.length * 2);
  void put(int pos, int value, [int len = 4]) {
    if (len == 4) {
      bytes.setUint32(pos, value, Endian.little);
    } else {
      bytes.setUint16(pos, value, Endian.little);
    }
  }

  void tag(int pos, String s) {
    for (int i = 0; i < s.length; i++) {
      bytes.setUint8(pos + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  put(4, bytes.lengthInBytes - 8);
  tag(8, 'WAVEfmt ');
  put(16, 16);
  put(20, 1, 2);
  put(22, 1, 2);
  put(24, rate);
  put(28, rate * 2);
  put(32, 2, 2);
  put(34, 16, 2);
  tag(36, 'data');
  put(40, samples.length * 2);
  for (int i = 0; i < samples.length; i++) {
    bytes.setInt16(
      44 + i * 2,
      (samples[i] * min(1, (samples.length - i) / 220) * 30000).round().clamp(
        -32767,
        32767,
      ),
      Endian.little,
    );
  }
  return bytes.buffer.asUint8List();
}

// First strong minimum of the cumulative normalized difference (YIN).
double? pitch(List<int> a) {
  if (a.length < 1024) return null;
  double total = 0, prev = 1, best = 1;
  for (int lag = 1; lag < 248; lag++) {
    double diff = 0;
    for (int i = 0; i < 768; i++) {
      final d = a[i] - a[i + lag];
      diff += d * d;
    }
    total += diff;
    if (total == 0) return null;
    final v = diff * lag / total;
    if (lag > 32 && prev < .16 && v > prev) {
      final denominator = best - 2 * prev + v;
      return 16000 / (lag - 1 + (best - v) / (2 * denominator));
    }
    best = prev;
    prev = v;
  }
  return null;
}
