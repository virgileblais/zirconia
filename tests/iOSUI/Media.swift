import AVFoundation
import UIKit
import XCTest

/// Build a tiny local movie, silence and a two-page document in the test
/// runner. The app receives them only when using a disposable test notebook.
enum MediaFixtures {
    static func files() async throws -> String {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let sound = root.appendingPathComponent("Silence.m4a")
        let video = root.appendingPathComponent("Sample.mp4")
        try makeSilence(sound)
        try await makeFilm(video)
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 320, height: 360))
        let document = pdf.pdfData { render in
            for page in 1...2 {
                render.beginPage()
                ("Page \(page)" as NSString).draw(
                    at: CGPoint(x: 24, y: 24), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 32)])
            }
        }
        let source = """
            # Media

            ![[Silence.m4a#t=1,3]]

            ![[Sample.mp4#t=1,2|310x170]]

            ![[Paper.pdf#page=2|300x224]]

            ![[https://example.invalid|310x192]]
            """
        let files = [
            "Silence.m4a": try Data(contentsOf: sound), "Sample.mp4": try Data(contentsOf: video),
            "Paper.pdf": document, "Media.md": Data(source.utf8),
        ]
        return String(decoding: try JSONEncoder().encode(files), as: UTF8.self)
    }

    private static func makeSilence(_ file: URL) throws {
        let output = try AVAudioFile(
            forWriting: file,
            settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100.0, AVNumberOfChannelsKey: 1,
            ])
        let count: AVAudioFrameCount = 44100 * 4
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: count))
        buffer.frameLength = count
        buffer.floatChannelData?[0].initialize(repeating: 0, count: Int(count))
        try output.write(from: buffer)
    }

    private static func makeFilm(_ file: URL) async throws {
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 96,
            ])
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        for index in 0...3 {
            var pixel: CVPixelBuffer?
            CVPixelBufferCreate(nil, 160, 96, kCVPixelFormatType_32BGRA, nil, &pixel)
            let raw = try XCTUnwrap(pixel)
            CVPixelBufferLockBaseAddress(raw, [])
            memset(CVPixelBufferGetBaseAddress(raw), 48 + Int32(index) * 32, CVPixelBufferGetDataSize(raw))
            CVPixelBufferUnlockBaseAddress(raw, [])
            try await receiver.append(
                CVReadOnlyPixelBuffer(unsafeBuffer: raw), with: CMTime(value: Int64(index), timescale: 1))
        }
        receiver.finish()
        await writer.finishWriting()
        if let error = writer.error { throw error }
    }
}
