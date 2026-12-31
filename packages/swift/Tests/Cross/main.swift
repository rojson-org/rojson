import Foundation
import TestSupport
import Rojson

guard CommandLine.arguments.count == 2, ["read", "write"].contains(CommandLine.arguments[1]) else {
    FileHandle.standardError.write(Data("usage: cross read|write\n".utf8))
    exit(2)
}

let isReading = CommandLine.arguments[1] == "read"
let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
var lines = input.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
if lines.last == "" { lines.removeLast() }
var output = ""
for line in lines {
    if isReading {
        do {
            guard let data = MarkedJSON.bytes(hex: line) else { throw MarkedJSON.ParseError() }
            output += MarkedJSON.write(try RojsonDecoder().decode(RojsonValue.self, from: data))
        } catch is RojsonError {
            output += "ERROR"
        }
    } else {
        output += MarkedJSON.hex(try RojsonEncoder().encode(try MarkedJSON.parse(line)))
    }
    output += "\n"
}
FileHandle.standardOutput.write(Data(output.utf8))
