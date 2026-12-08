// Record the screen of a USB-connected iPhone to a .mov, from a Mac.
//
// THE PROBLEM
// App Review asks for a screen recording from a physical device.
// `xcrun devicectl device capture screen-record` can fail with "capability not
// supported by this device". The phone's screen is also a CoreMediaIO device,
// and this reads it with AVCaptureSession.
//
//   swiftc -O iphone-record.swift -o iphone-record
//   iphone-record <out.mov> [max-seconds]    default 60 s; Ctrl-C or SIGINT stops early
//
// Exit codes: 0 saved, 2 no phone found, 3 the phone gave no usable input,
// 4 the recording failed or the file is empty. It takes the first USB screen
// device it finds, so unplug a second phone first.
//
// TRAPS
//   - Starting the capture kills the USB port forward to WebDriverAgent. Drive
//     WebDriverAgent over the phone's Wi-Fi address (WDA_URL=http://<ip>:8100).
//   - Press Home through WebDriverAgent only after the capture, never before an
//     app launch: the server can hang.
//   - The capture can stop early ("maximum allowable length"). Check a contact
//     sheet of frames before you upload, and record again if it is short.
//   - Never record the Home Screen. Widgets can show private calendar items.
//     Start with the app already open.
//   - The phone must be unlocked, with auto-lock off. This tool never unlocks it.
import AVFoundation
import CoreMediaIO
import Foundation

var prop = CMIOObjectPropertyAddress(
    mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
    mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
    mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
var allow: UInt32 = 1
CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &prop, 0, nil, UInt32(MemoryLayout<UInt32>.size), &allow)

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/iphone-record.mov"
let seconds = CommandLine.arguments.count > 2 ? Double(CommandLine.arguments[2]) ?? 60 : 60

func findPhone() -> AVCaptureDevice? {
    AVCaptureDevice.devices(for: .muxed).first ?? AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .muxed, position: .unspecified).devices.first
}
var device: AVCaptureDevice? = nil
for _ in 0..<20 { device = findPhone(); if device != nil { break }; RunLoop.main.run(until: Date().addingTimeInterval(0.5)) }
guard let dev = device else { print("NO_DEVICE: connect, unlock and trust the phone"); exit(2) }
print("DEVICE found")

let session = AVCaptureSession()
let movie = AVCaptureMovieFileOutput()
guard let input = try? AVCaptureDeviceInput(device: dev), session.canAddInput(input), session.canAddOutput(movie) else { print("NO_INPUT"); exit(3) }
session.addInput(input); session.addOutput(movie)
session.startRunning()
try? FileManager.default.removeItem(atPath: out)
final class Done: NSObject, AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ o: AVCaptureFileOutput, didFinishRecordingTo u: URL, from c: [AVCaptureConnection], error: Error?) {
        // A stop request sets an error with AVErrorRecordingSuccessfullyFinishedKey = true.
        let finished = (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? (error == nil)
        let size = (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0
        guard finished, size > 0 else { print("FAILED size=\(size)"); exit(4) }
        print("DONE \(u.path)"); exit(0)
    }
}
let d = Done()
movie.startRecording(to: URL(fileURLWithPath: out), recordingDelegate: d)
print("RECORDING")
fflush(stdout)
var sources: [DispatchSourceSignal] = []
for number in [SIGINT, SIGTERM] {
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler { movie.stopRecording() }
    source.resume()
    sources.append(source)
}
DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { movie.stopRecording() }
// If the file never finalizes, exit instead of hanging.
DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 15) { print("TIMEOUT"); exit(4) }
RunLoop.main.run()
