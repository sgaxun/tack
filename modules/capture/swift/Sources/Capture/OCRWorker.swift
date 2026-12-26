import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct OCRWorkerResponse: Codable, Equatable, Sendable {
    let lines: [OCRLine]
    let error: String?
}

enum OCRWorkerReadResult: Equatable {
    case frame(Data)
    case eof
    case timeout
    case error
}

enum OCRWorkerFraming {
    static let maxPayloadBytes = 128 * 1024 * 1024

    static func writeFrame(_ payload: Data, to fd: Int32) -> Bool {
        var lenBE = UInt32(payload.count).bigEndian
        let headerOK = withUnsafeBytes(of: &lenBE) { ptr in
            writeExact(ptr.baseAddress!, count: 4, to: fd)
        }
        guard headerOK else { return false }
        if payload.isEmpty { return true }
        return payload.withUnsafeBytes { ptr in
            guard let base = ptr.baseAddress else { return false }
            return writeExact(base, count: payload.count, to: fd)
        }
    }

    static func readFrame(from fd: Int32, timeoutMs: Int32) -> OCRWorkerReadResult {
        switch waitReadable(fd: fd, timeoutMs: timeoutMs) {
        case .ready:
            break
        case .timeout:
            return .timeout
        case .eof:
            return .eof
        case .error:
            return .error
        }

        var lenBE: UInt32 = 0
        let headerStatus = withUnsafeMutableBytes(of: &lenBE) { ptr in
            readExact(ptr.baseAddress!, count: 4, from: fd, timeoutMs: 10_000)
        }
        switch headerStatus {
        case .ok:
            break
        case .eof:
            return .eof
        case .timeout:
            return .timeout
        case .error:
            return .error
        }

        let length = Int(UInt32(bigEndian: lenBE))
        guard length >= 0, length <= maxPayloadBytes else {
            return .error
        }
        if length == 0 {
            return .frame(Data())
        }

        var data = Data(count: length)
        let bodyStatus = data.withUnsafeMutableBytes { ptr -> ReadExactStatus in
            guard let base = ptr.baseAddress else { return .error }
            return readExact(base, count: length, from: fd, timeoutMs: 30_000)
        }
        switch bodyStatus {
        case .ok:
            return .frame(data)
        case .eof:
            return .eof
        case .timeout:
            return .timeout
        case .error:
            return .error
        }
    }

    private enum PollStatus {
        case ready, timeout, eof, error
    }

    private enum ReadExactStatus {
        case ok, eof, timeout, error
    }

    private static func waitReadable(fd: Int32, timeoutMs: Int32) -> PollStatus {
        while true {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let rc = poll(&pfd, 1, timeoutMs)
            if rc < 0 {
                if errno == EINTR { continue }
                return .error
            }
            if rc == 0 {
                return .timeout
            }
            if (pfd.revents & Int16(POLLIN)) != 0 {
                return .ready
            }
            if (pfd.revents & Int16(POLLHUP | POLLERR | POLLNVAL)) != 0 {
                return .eof
            }
            return .error
        }
    }

    private static func readExact(_ buffer: UnsafeMutableRawPointer, count: Int, from fd: Int32, timeoutMs: Int32) -> ReadExactStatus {
        var offset = 0
        while offset < count {
            switch waitReadable(fd: fd, timeoutMs: timeoutMs) {
            case .ready:
                break
            case .timeout:
                return .timeout
            case .eof:
                return offset == 0 ? .eof : .error
            case .error:
                return .error
            }
            let n = Darwin.read(fd, buffer.advanced(by: offset), count - offset)
            if n < 0 {
                if errno == EINTR { continue }
                return .error
            }
            if n == 0 {
                return offset == 0 ? .eof : .error
            }
            offset += n
        }
        return .ok
    }

    private static func writeExact(_ buffer: UnsafeRawPointer, count: Int, to fd: Int32) -> Bool {
        var offset = 0
        while offset < count {
            let n = Darwin.write(fd, buffer.advanced(by: offset), count - offset)
            if n < 0 {
                if errno == EINTR { continue }
                return false
            }
            if n == 0 {
                return false
            }
            offset += n
        }
        return true
    }
}

@_cdecl("tack_capture_run_ocr_worker")
public func tackCaptureRunOCRWorker() -> Int32 {
    signal(SIGPIPE, SIG_IGN)
    let idleTimeoutMs: Int32 = 300_000
    let encoder = JSONEncoder()

    while true {
        let shouldExit: Bool = autoreleasepool {
            switch OCRWorkerFraming.readFrame(from: STDIN_FILENO, timeoutMs: idleTimeoutMs) {
            case .timeout, .eof, .error:
                return true
            case .frame(let pngData):
                let response: OCRWorkerResponse
                do {
                    guard let src = CGImageSourceCreateWithData(pngData as CFData, nil),
                          let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                        response = OCRWorkerResponse(lines: [], error: "invalid image data")
                        if let payload = try? encoder.encode(response) {
                            return !OCRWorkerFraming.writeFrame(payload, to: STDOUT_FILENO)
                        }
                        return true
                    }
                    let res = try OCR.recognizeInProcess(image)
                    response = OCRWorkerResponse(lines: res.lines, error: nil)
                } catch {
                    response = OCRWorkerResponse(lines: [], error: error.localizedDescription)
                }

                guard let payload = try? encoder.encode(response) else {
                    return true
                }
                return !OCRWorkerFraming.writeFrame(payload, to: STDOUT_FILENO)
            }
        }
        if shouldExit {
            break
        }
    }
    return 0
}

final class OCRWorkerClient: @unchecked Sendable {
    static let shared = OCRWorkerClient()

    private let queue = DispatchQueue(label: "tack.capture.ocr.worker")
    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?

    private init() {}

    func recognize(_ image: CGImage) throws -> OCRRecognitionResult {
        guard let exe = Self.resolveWorkerExecutable(),
              let pngData = Self.encodePNG(image) else {
            return try OCR.recognizeInProcess(image)
        }

        if let lines = queue.sync(execute: { requestLinesFromWorker(exe: exe, pngData: pngData) }) {
            return OCR.buildResult(from: lines)
        }

        // Fallback transparently if worker launch or IPC fails.
        return try OCR.recognizeInProcess(image)
    }

    private func requestLinesFromWorker(exe: String, pngData: Data) -> [OCRLine]? {
        for attempt in 0..<2 {
            if attempt > 0 {
                stopWorker()
            }
            guard ensureWorkerRunning(exe: exe),
                  let inFD = stdinPipe?.fileHandleForWriting.fileDescriptor,
                  let outFD = stdoutPipe?.fileHandleForReading.fileDescriptor else {
                continue
            }
            guard OCRWorkerFraming.writeFrame(pngData, to: inFD) else {
                continue
            }
            guard case .frame(let responseData) = OCRWorkerFraming.readFrame(from: outFD, timeoutMs: 30_000),
                  let decoded = try? JSONDecoder().decode(OCRWorkerResponse.self, from: responseData),
                  decoded.error == nil else {
                continue
            }
            return decoded.lines
        }
        stopWorker()
        return nil
    }

    private func ensureWorkerRunning(exe: String) -> Bool {
        if let proc = process, proc.isRunning, stdinPipe != nil, stdoutPipe != nil {
            return true
        }
        stopWorker()

        let inPipe = Pipe()
        let outPipe = Pipe()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: exe)
        proc.arguments = ["--ocr-worker"]
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
            process = proc
            stdinPipe = inPipe
            stdoutPipe = outPipe
            return true
        } catch {
            return false
        }
    }

    private func stopWorker() {
        if let inPipe = stdinPipe {
            try? inPipe.fileHandleForWriting.close()
        }
        if let outPipe = stdoutPipe {
            try? outPipe.fileHandleForReading.close()
        }
        if let proc = process, proc.isRunning {
            proc.terminate()
        }
        process = nil
        stdinPipe = nil
        stdoutPipe = nil
    }

    private static func resolveWorkerExecutable() -> String? {
        guard let exe = Bundle.main.executablePath, !exe.isEmpty else { return nil }
        let url = URL(fileURLWithPath: exe)
        guard url.lastPathComponent == "Tack" else { return nil }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return nil
        }
        guard FileManager.default.isExecutableFile(atPath: exe) else { return nil }
        return exe
    }

    private static func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return data as Data
    }
}
