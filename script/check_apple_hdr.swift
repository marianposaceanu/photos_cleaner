import AVFoundation
import CryptoKit
import Foundation

// Decode both files into 10-bit video-range buffers using Apple's media stack.
func inspect(_ path: String) throws -> (Int, SHA256.Digest) {
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    let tracks = asset.tracks(withMediaType: .video)
    guard tracks.count == 1, tracks[0].hasMediaCharacteristic(.containsHDRVideo) else {
        throw CheckError.expectedHDR
    }

    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: tracks[0], outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
    ])
    guard reader.canAdd(output) else { throw CheckError.decode }
    reader.add(output)
    guard reader.startReading() else { throw CheckError.decode }

    var frames = 0
    var hash = SHA256()
    while let sample = output.copyNextSampleBuffer() {
        guard let image = CMSampleBufferGetImageBuffer(sample),
              let info = CVBufferCopyAttachments(image, .shouldPropagate) as? [String: Any],
              info["AmbientViewingEnvironment"] != nil,
              let data = info["DolbyVisionRPUData"] as? Data, !data.isEmpty else {
            throw CheckError.missingMetadata
        }
        hash.update(data: data)
        frames += 1
    }
    guard reader.status == .completed, frames > 0 else { throw CheckError.decode }
    return (frames, hash.finalize())
}

enum CheckError: Error {
    case expectedHDR, decode, missingMetadata, mismatch
}

guard CommandLine.arguments.count == 3 else {
    print("Usage: swift script/check_apple_hdr.swift ORIGINAL.mov COPY.mov")
    exit(2)
}
do {
    let source = try inspect(CommandLine.arguments[1])
    let copy = try inspect(CommandLine.arguments[2])
    guard source == copy else { throw CheckError.mismatch }
    print("Apple decoded matching Dolby Vision metadata across \(source.0) frames.")
} catch {
    print("HDR check failed (\(error)).")
    exit(1)
}
