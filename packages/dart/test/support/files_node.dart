import 'dart:convert';
import 'dart:js_interop';

@JS('process.getBuiltinModule')
external _FileSystem _builtin(String name);

@JS('process.argv')
external JSArray<JSString> get _argv;

extension type _FileSystem(JSObject _) implements JSObject {
  external String readFileSync(JSAny path, String encoding);
}

String readText(String path) => _builtin('fs').readFileSync(path.toJS, 'utf8');

Future<List<String>> readInput() async =>
    const LineSplitter().convert(_builtin('fs').readFileSync(0.toJS, 'utf8'));

@JS('process.stdout.write')
external void _write(String text);

void writeOutput(String text) => _write(text);

List<String> arguments(List<String> given) =>
    [for (final x in _argv.toDart.skip(2)) x.toDart];
