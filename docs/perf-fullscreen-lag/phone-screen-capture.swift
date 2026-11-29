import AVFoundation
import CoreMediaIO
import Foundation

// Usage: cap <seconds> <outPrefix> — records the USB-connected iPhone's screen
// as small grayscale frames (<prefix>.raw) + timestamps/size (<prefix>.txt).
let secs = Double(CommandLine.arguments[1]) ?? 10
let prefix = CommandLine.arguments[2]

var prop = CMIOObjectPropertyAddress(
    mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
    mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
    mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
var allow: UInt32 = 1
CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &prop, 0, nil, UInt32(MemoryLayout<UInt32>.size), &allow)

var device: AVCaptureDevice?
for _ in 0 ..< 30 {
    let d = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .muxed, position: .unspecified).devices
    if let first = d.first { device = first; break }
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
}
guard let device else { print("NO DEVICE"); exit(2) }

final class Sink: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let raw: FileHandle
    var meta = ""
    var count = 0
    var w = 0, h = 0
    let step = 6
    init(prefix: String) {
        FileManager.default.createFile(atPath: prefix + ".raw", contents: nil)
        raw = FileHandle(forWritingAtPath: prefix + ".raw")!
    }
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let t = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let planar = CVPixelBufferIsPlanar(pb)
        let fw = planar ? CVPixelBufferGetWidthOfPlane(pb, 0) : CVPixelBufferGetWidth(pb)
        let fh = planar ? CVPixelBufferGetHeightOfPlane(pb, 0) : CVPixelBufferGetHeight(pb)
        let bpr = planar ? CVPixelBufferGetBytesPerRowOfPlane(pb, 0) : CVPixelBufferGetBytesPerRow(pb)
        guard let base = planar ? CVPixelBufferGetBaseAddressOfPlane(pb, 0) : CVPixelBufferGetBaseAddress(pb) else { return }
        let px = planar ? 1 : 4
        let p = base.assumingMemoryBound(to: UInt8.self)
        w = fw / step; h = fh / step
        var buf = [UInt8](repeating: 0, count: w * h)
        for y in 0 ..< h {
            let row = p + (y * step) * bpr
            for x in 0 ..< w { buf[y * w + x] = row[(x * step) * px + (planar ? 0 : 1)] }
        }
        raw.write(Data(buf))
        meta += String(format: "%.6f\n", t)
        count += 1
    }
}
let session = AVCaptureSession()
session.addInput(try AVCaptureDeviceInput(device: device))
let output = AVCaptureVideoDataOutput()
output.alwaysDiscardsLateVideoFrames = false
let sink = Sink(prefix: prefix)
output.setSampleBufferDelegate(sink, queue: DispatchQueue(label: "cap"))
session.addOutput(output)
session.startRunning()
print("RECORDING \(device.localizedName)")
RunLoop.current.run(until: Date().addingTimeInterval(secs))
session.stopRunning()
try? "\(sink.w) \(sink.h)\n\(sink.meta)".write(toFile: prefix + ".txt", atomically: true, encoding: .utf8)
print("frames \(sink.count) size \(sink.w)x\(sink.h)")
