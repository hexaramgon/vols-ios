//
//  PerfProbe.swift
//  SharedUtilities
//
//  PERF-PROBE (temporary diagnostics — remove once the first-track
//  full-screen lag is understood). Debug builds only.
//
//  • A frame monitor (CADisplayLink) logs every main-thread hitch.
//  • `window(_:)` summarises the next second: frames, hitches, worst frame,
//    process CPU — so a lagging toggle with a clean main thread points at the
//    render server (GPU: shadows / blur / video), not our code.
//  • `mark` / `span` put a timeline of what the app is doing beside them.
//
//  Everything goes to the Xcode console AND Documents/perf.log (pulled off a
//  device with `xcrun devicectl device copy from`), plus os_signposts
//  (subsystem com.volspire.perf, Points of Interest) for Instruments.
//

import Foundation
import os
import QuartzCore
import UIKit

public final class PerfProbe: @unchecked Sendable {
    public static let shared = PerfProbe()

    public let enabled: Bool = {
        #if DEBUG
            return true
        #else
            return ProcessInfo.processInfo.environment["QA_PERF"] != nil
        #endif
    }()

    private let queue = DispatchQueue(label: "com.volspire.perf.log")
    private let origin = CACurrentMediaTime()
    private let signposter = OSSignposter(subsystem: "com.volspire.perf", category: .pointsOfInterest)
    private var file: FileHandle?

    // Frame monitor state (main thread only).
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private var windowName: String?
    private var windowEnd: CFTimeInterval = 0
    private var windowFrames = 0
    private var windowHitches = 0
    private var windowWorst: Double = 0
    private var windowDropped = 0
    private var windowCPU: [Double] = []
    /// Per-thread CPU samples in the current window (name → [%]).
    private var windowThreads: [String: [Double]] = [:]
    private var mainMachThread: mach_port_t = 0

    private init() {}

    /// Opens the log and starts the frame monitor. Call once at launch.
    @MainActor public func start() {
        guard enabled, link == nil else { return }
        queue.sync {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let url = docs.appending(path: "perf.log")
            // One file per launch (the previous one is kept as perf-previous.log).
            let previous = docs.appending(path: "perf-previous.log")
            try? FileManager.default.removeItem(at: previous)
            try? FileManager.default.moveItem(at: url, to: previous)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            file = try? FileHandle(forWritingTo: url)
        }
        let device = UIDevice.current
        let info = ProcessInfo.processInfo
        write("LAUNCH \(device.model) iOS \(device.systemVersion) maxFPS=\(UIScreen.main.maximumFramesPerSecond) "
            + "thermal=\(info.thermalState.rawValue) lowPower=\(info.isLowPowerModeEnabled) "
            + "cpus=\(info.activeProcessorCount)")
        mainMachThread = pthread_mach_thread_np(pthread_self())
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    // MARK: Timeline

    /// A moment in the timeline.
    public func mark(_ name: String, _ detail: @autoclosure () -> String = "") {
        guard enabled else { return }
        let d = detail()
        signposter.emitEvent("mark", "\(name, privacy: .public) \(d, privacy: .public)")
        write("• \(name)\(d.isEmpty ? "" : " — \(d)")\(Thread.isMainThread ? "" : " [bg]")")
    }

    public struct Span: Sendable {
        let name: String
        let detail: String
        let start: CFTimeInterval
        let id: OSSignpostID
        let state: OSSignpostIntervalState?
    }

    /// Starts a timed span; pass the result to `end`.
    public func begin(_ name: String, _ detail: @autoclosure () -> String = "") -> Span? {
        guard enabled else { return nil }
        let d = detail()
        let id = signposter.makeSignpostID()
        let state = signposter.beginInterval("span", id: id, "\(name, privacy: .public) \(d, privacy: .public)")
        write("▶︎ \(name)\(d.isEmpty ? "" : " — \(d)")\(Thread.isMainThread ? " [main]" : " [bg]")")
        return Span(name: name, detail: d, start: CACurrentMediaTime(), id: id, state: state)
    }

    public func end(_ span: Span?, _ result: @autoclosure () -> String = "") {
        guard enabled, let span else { return }
        if let state = span.state { signposter.endInterval("span", state) }
        let ms = (CACurrentMediaTime() - span.start) * 1000
        let r = result()
        write("◀︎ \(span.name) \(String(format: "%.0fms", ms))\(r.isEmpty ? "" : " — \(r)")\(Thread.isMainThread ? " [main]" : " [bg]")")
    }

    /// Times a synchronous block (main-thread cost shows up as a hitch too).
    @discardableResult
    public func measure<T>(_ name: String, _ detail: @autoclosure () -> String = "", _ body: () throws -> T) rethrows -> T {
        let span = begin(name, detail())
        defer { end(span) }
        return try body()
    }

    // MARK: Windows

    /// Summarises the next `seconds` of frames (e.g. a full-screen toggle).
    @MainActor public func window(_ name: String, seconds: Double = 1.2) {
        guard enabled else { return }
        flushWindow()
        windowName = name
        windowEnd = CACurrentMediaTime() + seconds
        windowFrames = 0
        windowHitches = 0
        windowWorst = 0
        windowDropped = 0
        windowCPU = []
        windowThreads = [:]
        write("⧗ window \(name) — cpu now \(String(format: "%.0f%%", Self.processCPU()))")
    }

    @MainActor private func flushWindow() {
        guard let name = windowName else { return }
        windowName = nil
        // One CPU sample, AFTER the window (the kernel's figure is already a
        // recent average) — sampling during it put work on the main thread
        // every few frames of the very animation being measured.
        let sample = Self.threadCPU(main: mainMachThread)
        windowCPU.append(sample.reduce(0) { $0 + $1.1 })
        for (name, pct) in sample { windowThreads[name, default: []].append(pct) }
        let cpu = windowCPU.isEmpty ? 0 : windowCPU.reduce(0, +) / Double(windowCPU.count)
        let peak = windowCPU.max() ?? 0
        // The busiest threads over the window (average %).
        let busiest = windowThreads
            .map { ($0.key, $0.value.reduce(0, +) / Double(max(windowCPU.count, 1))) }
            .sorted { $0.1 > $1.1 }
            .prefix(5)
            .map { "\($0.0) \(String(format: "%.0f%%", $0.1))" }
            .joined(separator: ", ")
        write("   threads: \(busiest)")
        write("⧖ window \(name) done — frames \(windowFrames), hitches \(windowHitches), dropped≈\(windowDropped), "
            + "worst \(String(format: "%.1fms", windowWorst)), cpu avg \(String(format: "%.0f%%", cpu)) "
            + "peak \(String(format: "%.0f%%", peak)), thermal \(ProcessInfo.processInfo.thermalState.rawValue)")
    }

    // MARK: Frame monitor

    @MainActor @objc private func frame(_ link: CADisplayLink) {
        let now = link.timestamp
        defer { lastFrame = now }
        guard lastFrame > 0 else { return }
        let expected = max(link.targetTimestamp - link.timestamp, 1.0 / 120)
        let delta = now - lastFrame
        let ms = delta * 1000
        if windowName != nil {
            windowFrames += 1
            windowWorst = max(windowWorst, ms)
        }
        if delta > expected * 1.6 {
            let dropped = Int((delta / expected).rounded()) - 1
            if windowName != nil {
                windowHitches += 1
                windowDropped += dropped
            }
            write(String(format: "‼︎ HITCH %.1fms (frame %.1fms, ~%d dropped)%@", ms, expected * 1000, dropped,
                         windowName.map { " in \($0)" } ?? ""))
        }
        if windowName != nil, now >= windowEnd { flushWindow() }
    }

    /// CPU per busy thread right now — (name, %), named by pthread name or QoS.
    static func threadCPU(main: mach_port_t) -> [(String, Double)] {
        var threads: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &threads, &count) == KERN_SUCCESS, let threads else { return [] }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: threads),
                          vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
        }
        var out: [(String, Double)] = []
        for i in 0 ..< Int(count) {
            let thread = threads[i]
            var info = thread_basic_info()
            var infoCount = mach_msg_type_number_t(THREAD_INFO_MAX)
            let kr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(infoCount)) {
                    thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &infoCount)
                }
            }
            guard kr == KERN_SUCCESS, info.flags & TH_FLAGS_IDLE == 0 else { continue }
            let pct = Double(info.cpu_usage) / Double(TH_USAGE_SCALE) * 100
            guard pct >= 1 else { continue }
            var name = thread == main ? "main" : ""
            if name.isEmpty, let pthread = pthread_from_mach_thread_np(thread) {
                var buf = [CChar](repeating: 0, count: 64)
                pthread_getname_np(pthread, &buf, buf.count)
                name = String(cString: buf)
            }
            if name.isEmpty {
                // Unnamed (GCD worker): label by its QoS.
                var qos = thread_extended_info()
                var qCount = mach_msg_type_number_t(MemoryLayout<thread_extended_info>.size / MemoryLayout<integer_t>.size)
                let qkr = withUnsafeMutablePointer(to: &qos) {
                    $0.withMemoryRebound(to: integer_t.self, capacity: Int(qCount)) {
                        thread_info(thread, thread_flavor_t(THREAD_EXTENDED_INFO), $0, &qCount)
                    }
                }
                name = qkr == KERN_SUCCESS ? "worker(pri \(qos.pth_curpri))" : "worker"
            }
            out.append((name, pct))
        }
        // Same-named threads (workers) add up.
        var merged: [String: Double] = [:]
        for (n, p) in out { merged[n, default: 0] += p }
        return merged.map { ($0.key, $0.value) }
    }

    /// The whole process's CPU use (100% = one core).
    public static func processCPU() -> Double {
        var threads: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &threads, &count) == KERN_SUCCESS, let threads else { return 0 }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: threads),
                          vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
        }
        var total = 0.0
        for i in 0 ..< Int(count) {
            var info = thread_basic_info()
            var infoCount = mach_msg_type_number_t(THREAD_INFO_MAX)
            let kr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(infoCount)) {
                    thread_info(threads[i], thread_flavor_t(THREAD_BASIC_INFO), $0, &infoCount)
                }
            }
            guard kr == KERN_SUCCESS, info.flags & TH_FLAGS_IDLE == 0 else { continue }
            total += Double(info.cpu_usage) / Double(TH_USAGE_SCALE) * 100
        }
        return total
    }

    // MARK: Layer census (offscreen-pass suspects)

    /// Walks every window's layer tree and logs the layers that cost the
    /// render server an offscreen pass: shadows without a path, masks,
    /// filters, backdrop filters, group opacity, rasterization.
    @MainActor public func census(_ label: String) {
        guard enabled else { return }
        var lines: [String] = []
        var counts: [String: Int] = [:]
        var total = 0
        func walk(_ layer: CALayer, depth: Int, alpha: Float) {
            guard !layer.isHidden else { return }
            let a = alpha * layer.opacity
            guard a > 0.001 else { return }
            total += 1
            var tags: [String] = []
            let shadowAlpha = Float(layer.shadowColor?.alpha ?? 0) * layer.shadowOpacity
            if layer.shadowOpacity > 0 {
                let kind = shadowAlpha > 0 ? "shadow" : "shadow(INVISIBLE)"
                tags.append("\(kind)\(layer.shadowPath == nil ? "-nopath" : "-path") r=\(layer.shadowRadius) a=\(shadowAlpha)")
            }
            if layer.mask != nil { tags.append("mask") }
            if let f = layer.filters, !f.isEmpty { tags.append("filters=\(f.count)") }
            if let f = layer.backgroundFilters, !f.isEmpty { tags.append("backdrop=\(f.count)") }
            if layer.compositingFilter != nil { tags.append("compositing") }
            if layer.shouldRasterize { tags.append("rasterize") }
            let subs = layer.sublayers?.count ?? 0
            if layer.opacity < 1, layer.allowsGroupOpacity, subs > 0 { tags.append("groupOpacity") }
            if layer.masksToBounds, layer.cornerRadius > 0, subs > 0 { tags.append("cornerClip") }
            let cls = String(describing: type(of: layer))
            if cls.contains("Backdrop") || cls.contains("Glass") || cls.contains("Material") { tags.append("class") }
            if !tags.isEmpty {
                for t in tags { counts[String(t.split(separator: " ")[0].split(separator: "=")[0]), default: 0] += 1 }
                let f = layer.convert(layer.bounds, to: nil)
                let owner = (layer.delegate as? UIView).map { String(describing: type(of: $0)) } ?? "-"
                lines.append(String(format: "   d%02d %@ <%@> [%.0f,%.0f %.0fx%.0f] %@", depth, cls, String(owner.prefix(60)),
                                    f.minX, f.minY, f.width, f.height, tags.joined(separator: ", ")))
            }
            for sub in layer.sublayers ?? [] { walk(sub, depth: depth + 1, alpha: a) }
        }
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene else { continue }
            for window in ws.windows where !window.isHidden { walk(window.layer, depth: 0, alpha: 1) }
        }
        let summary = counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        write("CENSUS \(label): visible layers \(total) — \(summary)")
        for l in lines { write(l) }
    }

    // MARK: Output

    private func write(_ message: String) {
        let t = CACurrentMediaTime() - origin
        let line = String(format: "[%8.3f] ", t) + message
        print("PERF " + line)
        queue.async { [weak self] in
            guard let self, let data = (line + "\n").data(using: .utf8) else { return }
            try? self.file?.write(contentsOf: data)
        }
    }
}
