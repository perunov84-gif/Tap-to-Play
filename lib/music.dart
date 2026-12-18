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
};
const tuning = [82.407, 110.0, 146.832, 195.998, 246.942, 329.628];
const parts = ['Вступление', 'Куплет', 'Припев'];
const bars = [
  'Dm',
  'Am',
  'Dm',
  'C',
  'E',
  'F C',
  'E',
  'Am',
  'Am',
  'Am',
  'Am',
  'Dm',
  'Am',
  'Dm',
  'C',
  'E',
  'F C',
  'E',
  'Am',
  'Dm',
  'E',
  'F',
  'C',
  'Dm',
  'Am E',
  'Dm E',
];
String chord(int bar, int step) =>
    step < 4 ? bars[bar].split(' ').first : bars[bar].split(' ').last;
int section(int bar) => bar < 7
    ? 0
    : bar < 18
    ? 1
    : 2;
int stringAt(int bar, int i) =>
    [shapes[chord(bar, i)]!.indexOf(RegExp('[0-9]')), 3, 4, 3, 5, 3, 4, 3][i];
int fret(int bar, int i, int s) =>
    int.tryParse(shapes[chord(bar, i)]![s]) ?? -1;
double hz(int bar, int i, int s) => tuning[s] * pow(2, fret(bar, i, s) / 12);
const strokes = ['↓', '', '↓', '↑', '', '↑', '↓', '↑'];
const rate = 22050;
Uint8List renderBar(int bar, int bpm, bool click) {
  final beat = rate * 30 / bpm;
  final samples = Float64List((beat * 8).round());
  void pluck(double f, int start, double volume, {bool tick = false}) {
    final w = 2 * pi * f / rate;
    for (int i = 0; i < min(samples.length - start, tick ? 900 : 18000); i++) {
      final phase = i * w;
      samples[start + i] +=
          volume *
          min(1, i / 55) *
          exp(-i / (tick ? 150 : 5400)) *
          (sin(phase) +
              .37 * sin(phase * 2.001) +
              .19 * sin(phase * 3.002) +
              .09 * sin(phase * 4.003));
    }
  }

  for (int i = 0; i < 8; i++) {
    final at = (beat * i).round();
    if (click && i.isEven) pluck(i == 0 ? 1400 : 950, at, .25, tick: true);
    if (section(bar) < 2) {
      pluck(hz(bar, i, stringAt(bar, i)), at, .47);
    } else if (strokes[i] != '') {
      for (int k = 0; k < 6; k++) {
        final s = i.isEven ? k : 5 - k;
        if (fret(bar, i, s) >= 0) pluck(hz(bar, i, s), at + k * 240, .12);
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
