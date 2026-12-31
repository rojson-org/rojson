int _step(int state, int unit) {
  var h = (state + unit) & 0xffffffff;
  h = (h + (h << 10)) & 0xffffffff;
  return h ^ h >>> 6;
}

List<String> collidingNames(int blocks) {
  var names = [''];
  var state = 0;
  for (var block = 0; block < blocks; block++) {
    final seen = <int, String>{};
    for (var i = 0;; i++) {
      var next = state;
      final units = [
        for (var x = i, k = 0; k < 4; k++, x ~/= 90) 0x21 + x % 90
      ];
      for (final unit in units) {
        next = _step(next, unit);
      }
      final text = String.fromCharCodes(units);
      final twin = seen[next];
      if (twin != null) {
        names = [
          for (final name in names) ...[name + text, name + twin],
        ];
        state = next;
        break;
      }
      seen[next] = text;
    }
  }
  return names;
}
