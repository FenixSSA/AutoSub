import AVFoundation
import CoreVideo
import Foundation

@main struct FixtureVideo {
    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let temp = directory.appendingPathComponent("contrast-silent.mov")
        let complete = directory.appendingPathComponent("contrast.mov")
        try? FileManager.default.removeItem(at: temp)
        try? FileManager.default.removeItem(at: complete)
        let writer = try AVAssetWriter(outputURL: temp, fileType: .mov)
        let w = 640, h = 360
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h
        ])
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<280 {
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adapter.pixelBufferPool!, &buffer)
            guard let buffer else { exit(1) }
            CVPixelBufferLockBaseAddress(buffer, [])
            let pixels = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let pitch = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<h {
                for x in 0..<w {
                    let offset = y * pitch + x * 4
                    let bright = frame < 140
                    let stripe = ((x + frame * 4) / 70 + y / 75) % 3
                    pixels[offset] = UInt8(bright ? 243 - stripe * 14 : 72 + stripe * 21)
                    pixels[offset + 1] = UInt8(bright ? 237 - stripe * 14 : 32 + stripe * 16)
                    pixels[offset + 2] = UInt8(bright ? 225 - stripe * 14 : 20 + stripe * 12)
                    pixels[offset + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(10)) }
            guard adapter.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 10)) else { exit(1) }
        }
        input.markAsFinished()
        await writer.finishWriting()
        let composition = AVMutableComposition()
        for (asset, type) in [(AVURLAsset(url: temp), AVMediaType.video),
                              (AVURLAsset(url: directory.appendingPathComponent("long.aiff")), AVMediaType.audio)] {
            guard let track = try await asset.loadTracks(withMediaType: type).first,
                  let output = composition.addMutableTrack(withMediaType: type,
                                                          preferredTrackID: kCMPersistentTrackID_Invalid) else { exit(1) }
            try output.insertTimeRange(CMTimeRange(start: .zero, duration: try await asset.load(.duration)),
                                       of: track, at: .zero)
        }
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else { exit(1) }
        if #available(macOS 15.0, *) { try await exporter.export(to: complete, as: .mov) }
        else { exit(1) }
        try FileManager.default.removeItem(at: temp)
    }
}
