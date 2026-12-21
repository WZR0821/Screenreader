import Foundation
import Vision
import CoreML
import CoreImage

/// Bounds synchronous Vision calls even when the OS does not immediately
/// return from perform(). Never release a slot until its worker actually exits.
enum VisionWork {
    // A request without VNImageOption.ciContext allocates its own context.
    // Reuse the same context for tiles, probes, vertical strips and crops.
    // The simulator's Intel Metal bridge can block creating command queues
    // during long runs. Do its Core Image conversions on the CPU.
    static let context: CIContext = {
        var options: [CIContextOption: Any] = [.cacheIntermediates: false]
        #if targetEnvironment(simulator)
        options[.useSoftwareRenderer] = true
        #endif
        return CIContext(options: options)
    }()

    private static func queue(_ name: String, limit: Int) -> OperationQueue {
        let queue = OperationQueue()
        queue.name = name
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = limit
        return queue
    }
    private static let primary = queue("OCR.firstPass", limit: 2)
    private static let review = queue("OCR.review", limit: 1)
    @TaskLocal private static var current: ActiveRequest?

    private final class ActiveRequest: @unchecked Sendable {
        private let lock = NSLock()
        private var request: VNRequest?
        private var cancelled = false

        func check() throws {
            lock.lock()
            defer { lock.unlock() }
            if cancelled { throw CancellationError() }
        }

        func set(_ value: VNRequest?) throws {
            lock.lock()
            defer { lock.unlock() }
            if value != nil && cancelled { throw CancellationError() }
            request = value
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let running = request != nil
            lock.unlock()
            // The cancellation callback must never block a UI or watchdog thread.
            if running { DispatchQueue.global(qos: .userInitiated).async { self.cancelRunningRequest() } }
        }

        private func cancelRunningRequest() {
            lock.lock()
            let pending = request
            lock.unlock()
            // set() refuses subsequent requests after cancel(), so this can
            // never cancel another crop or a later translation.
            pending?.cancel()
        }
    }

    static func perform(_ request: VNRecognizeTextRequest, image: CGImage) throws {
        try Task.checkCancellation()
        #if targetEnvironment(simulator)
        // The simulator's shared GPU service can stall after many consecutive
        // crops. Use Vision's CPU implementation if this revision supports it.
        if let devices = try? request.supportedComputeStageDevices[.main],
           let cpu = devices.first(where: { if case .cpu = $0 { return true }; return false }) {
            request.setComputeDevice(cpu, for: .main)
        }
        #endif
        try current?.set(request)
        defer { try? current?.set(nil) }
        try autoreleasepool {
            let handler = VNImageRequestHandler(cgImage: image, options: [.ciContext: context])
            try handler.perform([request])
        }
        try Task.checkCancellation()
    }

    static func run<T: Sendable>(optional: Bool, timeout: Duration,
                                 work: @escaping @Sendable () throws -> T) async throws -> T? {
        try Task.checkCancellation()
        let queue = optional ? review : primary
        let active = ActiveRequest()
        let worker = Task.detached(priority: .userInitiated) {
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                    queue.addOperation {
                        continuation.resume(with: Result {
                            try active.check()
                            return try $current.withValue(active) { try autoreleasepool(invoking: work) }
                        })
                    }
                }
            } onCancel: { active.cancel() }
        }
        return try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await PromptCancellation.value(of: worker) }
            group.addTask { try await Task.sleep(for: timeout); return nil }
            defer { group.cancelAll(); worker.cancel() }
            let result = try await group.next() ?? nil
            try Task.checkCancellation()
            return result
        }
    }
}
