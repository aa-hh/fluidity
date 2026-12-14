// AA-547 spike: capture the live previews Fluid Speech Pro sends while Alec talks, so the ways of keeping
// the bubble above the pill still can be measured and replayed. Writes transcript text, so the output
// belongs outside the repo.
//
// Usage: LiveWordsRevisions <mode> <clip-list> <out.jsonl> [model-dir]
//   full       the app's loop (Transcriber.previewGap): a pass on the whole recording so far, 250 ms, the next pass
//   tail <s>   option S1: words that ended more than <s> seconds ago stay fixed; each pass re-runs only the audio
//              after the last fixed word
// Clip list: one "<seconds> <path>" per line. Time is simulated: audio arrives in real time and each pass
// takes as long as it really takes, but the 250 ms gaps are not slept.

import FluidAudio
import Foundation

let args = CommandLine.arguments
let mode = args[1]
var argi = 2
var tailSeconds = 0.0
if mode == "tail" {
    tailSeconds = Double(args[2])!
    argi = 3
}
let clips: [String] = (try? String(contentsOfFile: args[argi], encoding: .utf8))?
    .split(separator: "\n").compactMap { $0.split(separator: " ", maxSplits: 1).last.map(String.init) } ?? []
let outURL = URL(fileURLWithPath: args[argi + 1])
let modelDir = URL(fileURLWithPath: args.count > argi + 2 ? args[argi + 2]
    : NSHomeDirectory() + "/Library/Application Support/FluidAudio/Models/fluid-speech-pro-coreml")
FileManager.default.createFile(atPath: outURL.path, contents: nil)
let out = try FileHandle(forWritingTo: outURL)

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
func emit(_ obj: [String: Any]) {
    out.write(try! JSONSerialization.data(withJSONObject: obj))
    out.write("\n".data(using: .utf8)!)
}

struct Word { var text: String; var start: Double; var end: Double }

/// Joins word pieces the way the app's `WordTiming.joining` does.
func words(_ result: ASRResult, offset: Double) -> [Word] {
    var list: [Word] = []
    for t in result.tokenTimings ?? [] where !t.token.isEmpty && t.token != "<blank>" && t.token != "<pad>" {
        let boundary = t.token.hasPrefix("\u{2581}") || t.token.hasPrefix(" ")
        let piece = t.token.replacingOccurrences(of: "\u{2581}", with: "")
        if boundary || list.isEmpty {
            list.append(Word(text: piece, start: t.startTime + offset, end: t.endTime + offset))
        } else {
            list[list.count - 1].text += piece
            list[list.count - 1].end = t.endTime + offset
        }
    }
    return list.map { Word(text: $0.text.trimmingCharacters(in: .whitespaces), start: $0.start, end: $0.end) }
        .filter { !$0.text.isEmpty }
}

// The app's Parakeet TDT v2 folder loads as v2; anything else as Fluid Speech Pro.
let version: AsrModelVersion = modelDir.lastPathComponent.contains("tdt-0.6b-v2") ? .v2 : .fluidParakeetPro
let models = try await AsrModels.load(from: modelDir, version: version)
let asr = AsrManager()
try await asr.initialize(models: models)
_ = try await asr.transcribe([Float](repeating: 0.001, count: 16000))
let converter = AudioConverter()
print("loaded; \(clips.count) clips, mode \(mode) \(tailSeconds)")

for path in clips {
    let audio = try converter.resampleAudioFile(path: path)
    let duration = Double(audio.count) / 16000
    var clock = 0.0
    var previews: [[Any]] = []
    var computes: [Double] = []
    var fixed: [Word] = []
    var cut = 0.0
    while true {
        clock += 0.25
        if clock >= duration { break }
        let start = mode == "tail" ? Int(cut * 16000) : 0
        let slice = Array(audio[start..<Int(clock * 16000)])
        let began = now()
        // Like Transcriber.previewPass, a failed pass (under a second of audio, say) is dropped.
        guard let result = try? await asr.transcribe(slice) else {
            clock += now() - began
            continue
        }
        let compute = now() - began
        computes.append(compute)
        var text = result.text
        if mode == "tail" {
            let heard = words(result, offset: cut)
            // A word that ended more than `tailSeconds` before the newest audio is fixed from now on.
            let settled = heard.prefix { $0.end < clock - tailSeconds }
            if let last = settled.last {
                fixed += settled
                cut = last.end
            }
            text = (fixed.map(\.text) + heard.dropFirst(settled.count).map(\.text)).joined(separator: " ")
        }
        clock += compute
        previews.append([clock, text])
    }
    let final = try await asr.transcribe(audio)
    emit([
        "clip": (path as NSString).lastPathComponent, "duration": duration, "mode": mode, "tail": tailSeconds,
        "previews": previews, "final": final.text, "computes": computes,
        "finalWords": words(final, offset: 0).map { [$0.text, $0.start, $0.end] },
    ])
    print(String(format: "%@ %.1f s, %d previews, pass median %.0f ms", (path as NSString).lastPathComponent,
                 duration, previews.count, (computes.sorted()[computes.count / 2]) * 1000))
}
