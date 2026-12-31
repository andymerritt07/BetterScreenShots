import CoreGraphics
import Foundation
import Vision

public struct RecognizedWord: Sendable, Hashable {
    public let text: String
    /// Image pixels, origin at the top left.
    public let rect: CGRect
    public let line: Int
}

public struct RecognizedText: Sendable {
    public var words: [RecognizedWord] = []
    public var codes: [String] = []

    public init() {}

    public var string: String { Self.join(words) }

    public static func join(_ words: [RecognizedWord]) -> String {
        var lines: [(id: Int, text: String)] = []
        for word in words {
            if let last = lines.last, last.id == word.line {
                lines[lines.count - 1].text += " " + word.text
            } else {
                lines.append((word.line, word.text))
            }
        }
        return lines.map(\.text).joined(separator: "\n")
    }
}

/// On-device OCR and QR reading. Nothing leaves the Mac.
public enum TextReader {
    @concurrent
    public static func read(_ image: CGImage) async throws -> RecognizedText {
        var result = RecognizedText()
        // Vision shrinks very tall images until text is unreadable, so read them in overlapping tiles.
        let tile = 2600, overlap = 200
        var top = 0, line = 0
        while top < image.height {
            try Task.checkCancellation()
            let height = min(tile, image.height - top)
            let isLast = top + height >= image.height
            guard let part = image.cropping(to: CGRect(x: 0, y: top, width: image.width, height: height)) else { break }

            let text = VNRecognizeTextRequest()
            text.recognitionLevel = .accurate
            text.usesLanguageCorrection = true
            text.automaticallyDetectsLanguage = true
            let codes = VNDetectBarcodesRequest()
            try VNImageRequestHandler(cgImage: part).perform([text, codes])

            // Each line belongs to exactly one tile: the one holding its middle.
            let from = top == 0 ? 0 : CGFloat(top + overlap / 2)
            let to = isLast ? CGFloat(image.height) : CGFloat(top + height - overlap / 2)
            func toImage(_ box: CGRect) -> CGRect {
                CGRect(
                    x: box.minX * CGFloat(part.width), y: CGFloat(top) + (1 - box.maxY) * CGFloat(part.height),
                    width: box.width * CGFloat(part.width), height: box.height * CGFloat(part.height)
                )
            }
            for observation in text.results ?? [] {
                let mid = toImage(observation.boundingBox).midY
                guard mid >= from, mid < to || isLast, let best = observation.topCandidates(1).first else { continue }
                for word in best.string.split(separator: " ") {
                    let box = (try? best.boundingBox(for: word.startIndex..<word.endIndex))?.boundingBox ?? observation.boundingBox
                    result.words.append(RecognizedWord(text: String(word), rect: toImage(box), line: line))
                }
                line += 1
            }
            for code in codes.results ?? [] {
                if let payload = code.payloadStringValue, !result.codes.contains(payload) { result.codes.append(payload) }
            }
            if isLast { break }
            top += height - overlap
        }
        return result
    }
}
