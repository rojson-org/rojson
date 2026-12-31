const bool isJavaScript = identical(0, 0.0);

const int version = 5;
const int compressed = 0x80;
const int maxDepth = 128;
const int maxDigits = 4300;
const int maxScale = 9;
const int maxSafeInteger = 9007199254740991;
const int zeroTerminated = 3;
const int maxDocumentBytes = 1 << 30;

const List<int> magic = [0x52, 0x4f, 0x4a];
const int sequenceMark = 0x53;

const List<double> powersOfTen = [
  1,
  1e1,
  1e2,
  1e3,
  1e4,
  1e5,
  1e6,
  1e7,
  1e8,
  1e9
];

const List<int> unitsPerDay = [1, 86400, 86400000, 86400000000];
const int firstDay = -719162;
const int lastDay = 2932896;

abstract final class Tag {
  static const int nothing = 0;
  static const int integer = 1;
  static const int float = 2;
  static const int decimal = 3;
  static const int text = 4;
  static const int dictionary = 5;
  static const int boolean = 6;
  static const int list = 7;
  static const int object = 8;
  static const int mixed = 9;
  static const int bigInteger = 10;
  static const int date = 11;
  static const int uuid = 12;
  static const int map = 13;
  static const int bytes = 14;
  static const int records = 15;

  static const int hasNulls = 0x10;
  static const int hasAbsent = 0x20;
  static const int hasSize = 0x40;

  static const int recordBlock = 0x0f;
  static const int recordSize = 0x10;
  static const int recordEnd = 0x1f;
}

int widthFor(int bits) {
  if (bits <= 2) {
    return bits;
  }
  var width = 4;
  while (width < bits) {
    width *= 2;
  }
  return width;
}

int packedSize(int n, int width) => (n * width + 7) ~/ 8;

bool isOffset(String s) {
  if (s.isEmpty || s == 'Z') {
    return true;
  }
  final sign = s.codeUnitAt(0);
  return s.length == 6 &&
      (sign == 0x2b || sign == 0x2d) &&
      s.codeUnitAt(3) == 0x3a &&
      _isDigit(s, 1) &&
      _isDigit(s, 2) &&
      _isDigit(s, 4) &&
      _isDigit(s, 5);
}

bool _isDigit(String s, int i) => (s.codeUnitAt(i) ^ 0x30) <= 9;
