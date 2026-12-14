// Widths of words at the bubble's text size, measured the way PillWordsView.width measures them.
// Usage: swift measure.swift <words.txt> <out.json>   (one word per line)
import AppKit

let args = CommandLine.arguments
let words = Set(try String(contentsOfFile: args[1], encoding: .utf8).split(separator: "\n").map(String.init))
let font = NSFont.systemFont(ofSize: 11)
var widths: [String: Double] = [:]
for word in words.union([" "]) {
    widths[word] = ceil((word as NSString).size(withAttributes: [.font: font]).width)
}
try JSONSerialization.data(withJSONObject: widths).write(to: URL(fileURLWithPath: args[2]))
