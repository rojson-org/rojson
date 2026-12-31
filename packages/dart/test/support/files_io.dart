import 'dart:convert';
import 'dart:io';

String readText(String path) => File(path).readAsStringSync();

Future<List<String>> readInput() =>
    stdin.transform(utf8.decoder).transform(const LineSplitter()).toList();

void writeOutput(String text) => stdout.write(text);

List<String> arguments(List<String> given) => given;
