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

enum OCRWorkerMode: UInt8, Equatable {
    case pngFallback = 0
    case shmBGRA = 1
}

struct OCRWorkerRequestHeader: Equatable {
    static let magic: UInt32 = 0x544F_4352 // "TOCR"
    static let version: UInt8 = 1
    static let fixedHeaderBytes = 24

    let mode: OCRWorkerMode
    let width: UInt32
    let height: UInt32
    let bytesPerRow: UInt32
    let shmName: String
    let dataLen: UInt32

    func encode(pngPayload: Data? = nil) -> Data? {
        let nameBytes = Array(shmName.utf8)
        guard nameBytes.count <= Int(UInt8.max) else { return nil }

        var out = Data(capacity: Self.fixedHeaderBytes + nameBytes.count + (pngPayload?.count ?? 0))
        appendBE(Self.magic, to: &out)
        out.append(Self.version)
        out.append(mode.rawValue)
        out.append(UInt8(nameBytes.count))
        out.append(0) // reserved
        appendBE(width, to: &out)
        appendBE(height, to: &out)
        appendBE(bytesPerRow, to: &out)
        appendBE(dataLen, to: &out)
        out.append(contentsOf: nameBytes)
        if let pngPayload, !pngPayload.isEmpty {
            out.append(pngPayload)
        }
        return out
    }

    static func decode(from data: Data) -> (header: OCRWorkerRequestHeader, payloadOffset: Int)? {
        guard data.count >= fixedHeaderBytes else { return nil }
        let magic = readUInt32BE(data, at: 0)
        guard magic == Self.magic else { return nil }
        let version = data[data.startIndex + 4]
        guard version == Self.version else { return nil }
        guard let mode = OCRWorkerMode(rawValue: data[data.startIndex + 5]) else { return nil }

        let nameLen = Int(data[data.startIndex + 6])
        let width = readUInt32BE(data, at: 8)
        let height = readUInt32BE(data, at: 12)
        let bytesPerRow = readUInt32BE(data, at: 16)
        let dataLen = readUInt32BE(data, at: 20)

        let nameStart = fixedHeaderBytes
        let nameEnd = nameStart + nameLen
        guard data.count >= nameEnd else { return nil }
        let shmName = String(decoding: data[nameStart..<nameEnd], as: UTF8.self)

        let header = OCRWorkerRequestHeader(
            mode: mode,
            width: width,
            height: height,
            bytesPerRow: bytesPerRow,
            shmName: shmName,
            dataLen: dataLen
        )
        return (header, nameEnd)
    }

    private func appendBE(_ value: UInt32, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let b0 = UInt32(data[data.startIndex + offset]) << 24
        let b1 = UInt32(data[data.startIndex + offset + 1]) << 16
        let b2 = UInt32(data[data.startIndex + offset + 2]) << 8
        let b3 = UInt32(data[data.startIndex + offset + 3])
        return b0 | b1 | b2 | b3
    }
}

private enum POSIXSHM {
    // On Apple arm64, variadic arguments (`...`) are passed on the stack rather than in x2..x7.
    // Filling x2..x7 with 6 dummy register arguments places `mode` at the exact first stack slot
    // where `shm_open`'s `va_arg(ap, int)` reads it.
    typealias ShmOpenVariadicBridge = @convention(c) (
        UnsafePointer<CChar>, Int32,
        Int, Int, Int, Int, Int, Int,
        Int32
    ) -> Int32

    private static let shmOpenPtr: ShmOpenVariadicBridge? = {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let sym = dlsym(rtldDefault, "shm_open") else { return nil }
        return unsafeBitCast(sym, to: ShmOpenVariadicBridge.self)
    }()

    static func open(_ name: String, oflag: Int32, mode: mode_t) -> Int32 {
        guard let fn = shmOpenPtr else {
            errno = ENOSYS
            return -1
        }
        return name.withCString { cName in
            fn(cName, oflag, 0, 0, 0, 0, 0, 0, Int32(mode))
        }
    }
}

final class OCRSharedMemoryWriter {
    static let initialCapacity = 8 * 1024 * 1024
    static let maxCapacity = 64 * 1024 * 1024

    private(set) var name: String = ""
    private(set) var pointer: UnsafeMutableRawPointer?
    private(set) var capacity: Int = 0
    private var seq: UInt64 = 0

    deinit {
        close()
    }

    func ensureCapacity(_ requiredBytes: Int) -> (name: String, pointer: UnsafeMutableRawPointer, capacity: Int)? {
        guard requiredBytes > 0, requiredBytes <= Self.maxCapacity else { return nil }

        if let ptr = pointer, capacity >= requiredBytes, !name.isEmpty {
            return (name, ptr, capacity)
        }

        var targetCapacity = Self.initialCapacity
        while targetCapacity < requiredBytes && targetCapacity < Self.maxCapacity {
            targetCapacity = min(Self.maxCapacity, targetCapacity * 2)
        }
        guard targetCapacity >= requiredBytes else { return nil }

        close()

        seq &+= 1
        let candidateName = "/tocr_\(getpid())_\(seq)"
        shm_unlink(candidateName)

        let fd = POSIXSHM.open(candidateName, oflag: O_CREAT | O_RDWR, mode: 0o600)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        guard ftruncate(fd, off_t(targetCapacity)) == 0 else {
            shm_unlink(candidateName)
            return nil
        }

        guard let mapped = mmap(nil, targetCapacity, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0),
              mapped != MAP_FAILED else {
            shm_unlink(candidateName)
            return nil
        }

        self.name = candidateName
        self.pointer = mapped
        self.capacity = targetCapacity
        return (candidateName, mapped, targetCapacity)
    }

    func close() {
        if let ptr = pointer, capacity > 0 {
            munmap(ptr, capacity)
        }
        if !name.isEmpty {
            shm_unlink(name)
        }
        pointer = nil
        capacity = 0
        name = ""
    }
}

final class OCRSharedMemoryReader {
    private var name: String = ""
    private var pointer: UnsafeMutableRawPointer?
    private var mappedSize: Int = 0

    deinit {
        unmap()
    }

    func map(name: String, minSize: Int) -> UnsafeMutableRawPointer? {
        guard !name.isEmpty, minSize > 0 else { return nil }
        if name == self.name, let ptr = pointer, mappedSize >= minSize {
            return ptr
        }

        unmap()

        let fd = POSIXSHM.open(name, oflag: O_RDONLY, mode: 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else { return nil }
        let size = Int(st.st_size)
        guard size >= minSize else { return nil }

        guard let mapped = mmap(nil, size, PROT_READ, MAP_SHARED, fd, 0),
              mapped != MAP_FAILED else {
            return nil
        }

        self.name = name
        self.pointer = mapped
        self.mappedSize = size
        return mapped
    }

    func unmap() {
        if let ptr = pointer, mappedSize > 0 {
            munmap(ptr, mappedSize)
        }
        pointer = nil
        mappedSize = 0
        name = ""
    }
}

enum OCRWorkerProtocol {
    static func encodePNG(_ image: CGImage) -> Data? {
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

    static func drawBGRA(_ image: CGImage, into writer: OCRSharedMemoryWriter) -> (name: String, width: Int, height: Int, bytesPerRow: Int, dataLen: Int)? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }

        // 64-byte aligned row stride for CoreGraphics BGRA buffer.
        let bytesPerRow = ((width * 4) + 63) & ~63
        let (dataLen, overflow) = bytesPerRow.multipliedReportingOverflow(by: height)
        guard !overflow, dataLen > 0, dataLen <= OCRSharedMemoryWriter.maxCapacity else {
            return nil
        }

        guard let segment = writer.ensureCapacity(dataLen) else {
            return nil
        }

        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: segment.pointer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: space,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.setBlendMode(.copy)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (segment.name, width, height, bytesPerRow, dataLen)
    }

    static func decodeImage(from frameData: Data, shmReader: OCRSharedMemoryReader) -> CGImage? {
        guard let (header, payloadOffset) = OCRWorkerRequestHeader.decode(from: frameData) else {
            return nil
        }

        switch header.mode {
        case .pngFallback:
            let dataLen = Int(header.dataLen)
            guard payloadOffset + dataLen <= frameData.count else { return nil }
            let pngSlice = frameData[payloadOffset..<(payloadOffset + dataLen)]
            guard let src = CGImageSourceCreateWithData(Data(pngSlice) as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                return nil
            }
            return image

        case .shmBGRA:
            let width = Int(header.width)
            let height = Int(header.height)
            let bytesPerRow = Int(header.bytesPerRow)
            let dataLen = Int(header.dataLen)
            guard width > 0, height > 0, bytesPerRow >= width * 4 else { return nil }
            let (minRequired, overflow) = bytesPerRow.multipliedReportingOverflow(by: height)
            guard !overflow, dataLen >= minRequired else { return nil }

            guard let ptr = shmReader.map(name: header.shmName, minSize: dataLen) else {
                return nil
            }
            guard let provider = CGDataProvider(
                dataInfo: nil,
                data: ptr,
                size: dataLen,
                releaseData: { _, _, _ in }
            ) else {
                return nil
            }
            let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            return CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: space,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        }
    }
}

final class OCRLRUCache {
    struct Key: Hashable {
        let width: Int
        let height: Int
        let contentHash: UInt64
    }

    private final class Node {
        let key: Key
        var value: OCRRecognitionResult
        var prev: Node?
        var next: Node?

        init(key: Key, value: OCRRecognitionResult) {
            self.key = key
            self.value = value
        }
    }

    private let capacity: Int
    private let lock = NSLock()
    private var map: [Key: Node] = [:]
    private var head: Node?
    private var tail: Node?
    private(set) var hitCount: Int = 0

    init(capacity: Int = 32) {
        self.capacity = max(1, capacity)
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return map.count
    }

    func get(_ key: Key) -> OCRRecognitionResult? {
        lock.lock()
        defer { lock.unlock() }
        guard let node = map[key] else { return nil }
        hitCount += 1
        moveToFront(node)
        return node.value
    }

    func put(_ key: Key, value: OCRRecognitionResult) {
        lock.lock()
        defer { lock.unlock() }
        if let existing = map[key] {
            existing.value = value
            moveToFront(existing)
            return
        }
        let node = Node(key: key, value: value)
        map[key] = node
        insertAtFront(node)
        if map.count > capacity, let lru = tail {
            remove(lru)
            map.removeValue(forKey: lru.key)
        }
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        map.removeAll()
        head = nil
        tail = nil
        hitCount = 0
    }

    static func cacheKey(for image: CGImage) -> Key? {
        guard let cfData = image.dataProvider?.data else { return nil }
        let length = CFDataGetLength(cfData)
        guard let ptr = CFDataGetBytePtr(cfData) else { return nil }

        // FNV-1a 64-bit over pixel bytes.
        var hash: UInt64 = 14_695_981_039_346_656_037
        let prime: UInt64 = 1_099_511_628_211
        let buffer = UnsafeBufferPointer(start: ptr, count: length)
        for byte in buffer {
            hash ^= UInt64(byte)
            hash &*= prime
        }
        return Key(width: image.width, height: image.height, contentHash: hash)
    }

    private func insertAtFront(_ node: Node) {
        node.prev = nil
        node.next = head
        head?.prev = node
        head = node
        if tail == nil {
            tail = node
        }
    }

    private func remove(_ node: Node) {
        let p = node.prev
        let n = node.next
        p?.next = n
        n?.prev = p
        if head === node { head = n }
        if tail === node { tail = p }
        node.prev = nil
        node.next = nil
    }

    private func moveToFront(_ node: Node) {
        guard head !== node else { return }
        remove(node)
        insertAtFront(node)
    }
}

@_cdecl("tack_capture_run_ocr_worker")
public func tackCaptureRunOCRWorker() -> Int32 {
    signal(SIGPIPE, SIG_IGN)
    let idleTimeoutMs: Int32 = 300_000
    let encoder = JSONEncoder()
    let shmReader = OCRSharedMemoryReader()
    defer { shmReader.unmap() }

    while true {
        let shouldExit: Bool = autoreleasepool {
            switch OCRWorkerFraming.readFrame(from: STDIN_FILENO, timeoutMs: idleTimeoutMs) {
            case .timeout, .eof, .error:
                return true
            case .frame(let frameData):
                let response: OCRWorkerResponse
                do {
                    guard let image = OCRWorkerProtocol.decodeImage(from: frameData, shmReader: shmReader) else {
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
    private let shmWriter = OCRSharedMemoryWriter()
    let cache = OCRLRUCache(capacity: 32)
    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?

    private init() {}

    deinit {
        shmWriter.close()
    }

    nonisolated func warmup() {
        queue.async { [weak self] in
            guard let self, let blank = Self.makeBlankWarmupImage() else { return }
            if let exe = Self.resolveWorkerExecutable() {
                _ = self.requestLinesFromWorker(exe: exe, image: blank)
            } else {
                _ = try? OCR.recognizeInProcess(blank)
            }
        }
    }

    func recognize(_ image: CGImage, bypassCache: Bool = false) throws -> OCRRecognitionResult {
        let key = OCRLRUCache.cacheKey(for: image)
        if !bypassCache, let key, let cached = cache.get(key) {
            return cached
        }

        let result: OCRRecognitionResult
        if let exe = Self.resolveWorkerExecutable(),
           let lines = queue.sync(execute: { requestLinesFromWorker(exe: exe, image: image) }) {
            result = OCR.buildResult(from: lines)
        } else {
            // Fallback transparently if worker launch or IPC fails.
            result = try OCR.recognizeInProcess(image)
        }

        if let key {
            cache.put(key, value: result)
        }
        return result
    }

    private func requestLinesFromWorker(exe: String, image: CGImage) -> [OCRLine]? {
        for attempt in 0..<2 {
            if attempt > 0 {
                stopWorker()
            }
            guard ensureWorkerRunning(exe: exe),
                  let inFD = stdinPipe?.fileHandleForWriting.fileDescriptor,
                  let outFD = stdoutPipe?.fileHandleForReading.fileDescriptor else {
                continue
            }
            guard let framePayload = buildRequestFrame(for: image) else {
                return nil
            }
            guard OCRWorkerFraming.writeFrame(framePayload, to: inFD) else {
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

    private func buildRequestFrame(for image: CGImage) -> Data? {
        if let shm = OCRWorkerProtocol.drawBGRA(image, into: shmWriter) {
            let header = OCRWorkerRequestHeader(
                mode: .shmBGRA,
                width: UInt32(shm.width),
                height: UInt32(shm.height),
                bytesPerRow: UInt32(shm.bytesPerRow),
                shmName: shm.name,
                dataLen: UInt32(shm.dataLen)
            )
            if let encoded = header.encode() {
                return encoded
            }
        }

        // Full PNG fallback if SHM allocation or BGRA draw fails.
        guard let pngData = OCRWorkerProtocol.encodePNG(image) else {
            return nil
        }
        let header = OCRWorkerRequestHeader(
            mode: .pngFallback,
            width: UInt32(image.width),
            height: UInt32(image.height),
            bytesPerRow: 0,
            shmName: "",
            dataLen: UInt32(pngData.count)
        )
        return header.encode(pngPayload: pngData)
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
        shmWriter.close()
    }

    private static func makeBlankWarmupImage() -> CGImage? {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: 16,
            height: 16,
            bitsPerComponent: 8,
            bytesPerRow: 64,
            space: space,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        return ctx.makeImage()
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
}
