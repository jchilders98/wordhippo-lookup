import Foundation
import Cocoa

@main
struct DetectCLI {
    static func pad(_ s: String, _ n: Int) -> String { return s + String(repeating: " ", count: max(0, n - s.count)) }

    static func main() {
        var cases = CommandLine.arguments.dropFirst().map { $0 }
        if cases.isEmpty {
            cases = ["Plato", "the New York Times", "The Washington Post's", "Heritage Foundation",
                     "Fauci", "happy", "However", "New York", "Happy", "Apple", "Amazon"]
        }

        print("query                          clean                    on-device              candidate  entity")
        print(String(repeating: "-", count: 100))

        for raw in cases {
            let cleaned = NameDetector.clean(raw)
            let detected = NameDetector.detect(raw)
            let onDev = detected.map { "\($0.kind.rawValue): \($0.name)" } ?? "—"
            let cand = NameDetector.isEntityCheckCandidate(raw)
            var entity = "skipped"
            if detected == nil && cand {
                var done = false
                var answer = "declined"
                EntityCheck.confirm(name: cleaned) { g in
                    if let g = g { answer = "\(g.kind.rawValue): \(g.name)" }
                    done = true
                }
                let deadline = Date().addingTimeInterval(6)
                while !done, Date() < deadline {
                    RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
                }
                if !done { answer = "timeout" }
                entity = answer
            } else if detected != nil {
                entity = "(on-device)"
            }
            print(pad("“\(raw)”", 32) + pad(cleaned, 24) + pad(onDev, 23) + pad(cand ? "yes" : "no", 11) + entity)
        }
    }
}
