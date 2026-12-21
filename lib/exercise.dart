class Phrase {
  final String name, pattern;
  final int offset;
  final List<int> onsets;
  final bool strum;
  const Phrase(this.name, this.offset, this.onsets, this.pattern, this.strum);
}

const parts = ['Легато', 'Перебор', 'Бой'];
const partStarts = [0, 2, 4];
const endMs = 18462;
bool lessonFills = false;
List<Phrase> get phrases => lessonFills ? withFills : basePhrases;
const basePhrases = [
  Phrase(
    'Dm',
    0,
    [80, 465, 850, 1235, 1427, 1619, 2004],
    '40 23 32 10 11 10 32',
    false,
  ),
  Phrase(
    'F',
    3077,
    [3157, 3542, 3927, 4312, 4504, 4696, 5081],
    '43 21 32 11 13 11 32',
    false,
  ),
  Phrase(
    'Am',
    6154,
    [6234, 6619, 7004, 7389, 7774, 8159, 8544, 8929],
    '50 32 10 21 42 32 10 21',
    false,
  ),
  Phrase(
    'G',
    9231,
    [9311, 9696, 10081, 10466, 10851, 11236, 11621, 12006],
    '63 30 13 20 40 30 13 20',
    false,
  ),
  Phrase('Em', 12308, [12388, 13157, 13542, 14311, 14696], '↓ ↓ ↑ ↑ ↓', true),
  Phrase('Dm', 15385, [15465, 16234, 16619, 17388, 17773], '↓ ↓ ↑ ↑ ↓', true),
];
final withFills = [
  Phrase(
    'Dm',
    0,
    [80, 465, 850, 1235, 1427, 1619, 2004, 2388, 2773],
    '40 23 32 10 11 10 32 23+11 32',
    false,
  ),
  Phrase(
    'F',
    3077,
    [3157, 3542, 3927, 4312, 4504, 4696, 5081, 5465, 5850],
    '43 21 32 11 13 11 32 21+11 32',
    false,
  ),
  ...[basePhrases[2], basePhrases[3], basePhrases[4], basePhrases[5]],
];
