import '../test/support/files_node.dart'
    if (dart.library.io) '../test/support/files_io.dart';
import '../test/support/json.dart';

Future<void> main(List<String> given) async {
  final mode = arguments(given).first;
  final out = StringBuffer();
  for (final line in await readInput()) {
    out.writeln(answer(mode, line));
  }
  writeOutput(out.toString());
}
