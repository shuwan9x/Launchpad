import AppKit

enum TrackpadPinchEvent: Equatable {
    case update(opening: Bool, progress: CGFloat)
    case finish(opening: Bool, commit: Bool, progress: CGFloat, velocity: CGFloat)
}

struct TrackpadPinch {
    private var startRadius: Double?
    private var contactIDs: [Int32] = []
    private var opening: Bool?
    private var progress: CGFloat = 0
    private var blocked = false
    private var lastSampleTime: TimeInterval?
    private var velocity: CGFloat = 0

    mutating func update(_ contacts: [Int32: CGPoint], fingerCount: Int,
                         panelVisible: Bool, at timestamp: TimeInterval) -> TrackpadPinchEvent? {
        let ids = contacts.keys.sorted()
        let changedContacts = startRadius != nil && ids != contactIDs
        if contacts.count != fingerCount || changedContacts {
            let event = opening.map {
                let age = timestamp - (lastSampleTime ?? timestamp)
                let releaseVelocity = contacts.count < fingerCount && age >= 0
                    ? velocity * CGFloat(max(0, 1 - age / 0.10)) : 0
                let momentum = min(max(releaseVelocity * 0.055, -0.18), 0.18)
                return TrackpadPinchEvent.finish(opening: $0,
                    commit: contacts.count < fingerCount && progress + momentum >= ($0 ? 0.28 : 0.40),
                    progress: progress, velocity: releaseVelocity)
            }
            let ignoreUntilLift = !contacts.isEmpty && (blocked || opening != nil || contacts.count > fingerCount)
            self = TrackpadPinch()
            blocked = ignoreUntilLift
            return event
        }
        guard !blocked else { return nil }

        let radius = Self.radius(of: contacts)
        guard let startRadius else {
            self.startRadius = radius
            contactIDs = ids
            lastSampleTime = timestamp
            return nil
        }

        let wantsOpening = opening ?? !panelVisible
        let direction = wantsOpening ? startRadius - radius : radius - startRadius
        let threshold = wantsOpening ? max(0.0035, startRadius * 0.025) : max(0.007, startRadius * 0.06)
        let elapsed = timestamp - (lastSampleTime ?? timestamp)
        lastSampleTime = timestamp
        guard opening != nil || (startRadius >= 0.045 && direction > threshold) else { return nil }
        opening = wantsOpening
        let next = CGFloat((direction - threshold) / (startRadius * (wantsOpening ? 0.29 : 0.33)))
        if elapsed > 0, elapsed <= 0.10 {
            let instantaneous = (next - progress) / CGFloat(elapsed)
            velocity = velocity * 0.55 + min(max(instantaneous, -12), 12) * 0.45
        } else {
            velocity = 0
        }
        progress = next
        return .update(opening: wantsOpening, progress: progress)
    }

    static func radius(of contacts: [Int32: CGPoint]) -> Double {
        let count = Double(contacts.count)
        let points = contacts.values
        let center = points.reduce(CGPoint.zero) {
            CGPoint(x: $0.x + $1.x / count, y: $0.y + $1.y / count)
        }
        return sqrt(points.reduce(0.0) {
            let dx = Double($1.x - center.x)
            let dy = Double($1.y - center.y)
            return $0 + dx * dx + dy * dy
        } / count)
    }
}

/// Claims inward pinches before the window animation's more conservative threshold.
/// Outward pinches and ordinary swipes continue to reach the system.
struct SystemPinchGate {
    private enum Direction { case pending, inward, outward }
    private var direction = Direction.pending
    private var contacts: Set<Int32> = []
    private var startRadius: Double?

    mutating func consumes(_ frame: [Int32: CGPoint], fingerCount: Int) -> Bool {
        if frame.isEmpty {
            let consumed = direction == .inward
            self = SystemPinchGate()
            return consumed
        }
        if direction == .inward { return true }
        if direction == .outward { return false }
        if frame.count > fingerCount {
            direction = .outward
            return false
        }
        guard frame.count == fingerCount else {
            startRadius = nil
            return false
        }

        let ids = Set(frame.keys)
        let radius = TrackpadPinch.radius(of: frame)
        guard let startRadius, contacts == ids else {
            self.startRadius = radius
            contacts = ids
            return false
        }
        guard startRadius >= 0.045 else { return false }
        let delta = radius - startRadius
        if delta <= -max(0.0018, startRadius * 0.014) {
            direction = .inward
            return true
        }
        // A slight expansion while placing the thumb is not a Show Desktop gesture.
        if delta >= max(0.012, startRadius * 0.08) { direction = .outward }
        return false
    }
}

final class TrackpadPinchMonitor {
    static let shared = TrackpadPinchMonitor()

    private typealias Callback = @convention(c) (UnsafeRawPointer?, UnsafeRawPointer?, Int32, Double, Int32) -> Int32
    private typealias Register = @convention(c) (UnsafeRawPointer, Callback) -> Void
    private typealias Start = @convention(c) (UnsafeRawPointer, Int32) -> Int32
    private typealias Stop = @convention(c) (UnsafeRawPointer) -> Int32
    private typealias DeviceList = @convention(c) () -> Unmanaged<CFArray>?

    private let framework = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)
    private var retainedDevices: CFArray?
    private var devices: [UnsafeRawPointer] = []
    private var gestures: [UInt: TrackpadPinch] = [:]
    private var fingerCount = 0
    private var isPanelVisible: (() -> Bool)?
    private var perform: ((TrackpadPinchEvent) -> Void)?
    private let gateLock = NSLock()
    private var systemGates: [UInt: SystemPinchGate] = [:]
    private var gateFingerCount = 0

    private static let callback: Callback = { device, buffer, count, timestamp, _ in
        guard let device, count >= 0, count <= 16 else { return 0 }
        var contacts: [Int32: CGPoint] = [:]
        if let buffer {
            for index in 0..<Int(count) {
                // MTContact is 96 bytes on arm64. Read only identity, state and normalized position.
                let contact = buffer.advanced(by: index * 96)
                let state = contact.load(fromByteOffset: 20, as: Int32.self)
                guard state == 3 || state == 4 else { continue }
                let x = contact.load(fromByteOffset: 32, as: Float.self)
                let y = contact.load(fromByteOffset: 36, as: Float.self)
                guard (0...1).contains(x), (0...1).contains(y) else { return 0 }
                contacts[contact.load(fromByteOffset: 16, as: Int32.self)] = CGPoint(x: Double(x), y: Double(y))
            }
        }
        let key = UInt(bitPattern: device)
        let frame = contacts
        let monitor = TrackpadPinchMonitor.shared
        let consumes = monitor.consumesSystemFrame(frame, from: key)
        DispatchQueue.main.async { monitor.receive(frame, from: key, at: timestamp) }
        return consumes ? 1 : 0
    }

    private init() {}

    func start(fingerCount: Int, panelVisible: @escaping () -> Bool,
               perform: @escaping (TrackpadPinchEvent) -> Void) -> Bool {
        stop()
        guard let list = symbol("MTDeviceCreateList", as: DeviceList.self)?()?.takeRetainedValue(),
              let register = symbol("MTRegisterContactFrameCallback", as: Register.self),
              let unregister = symbol("MTUnregisterContactFrameCallback", as: Register.self),
              let start = symbol("MTDeviceStart", as: Start.self),
              symbol("MTDeviceStop", as: Stop.self) != nil else { return false }

        for index in 0..<CFArrayGetCount(list) {
            guard let device = CFArrayGetValueAtIndex(list, index) else { continue }
            register(device, Self.callback)
            if start(device, 0) == 0 {
                devices.append(device)
                gestures[UInt(bitPattern: device)] = TrackpadPinch()
            } else {
                unregister(device, Self.callback)
            }
        }
        guard !devices.isEmpty else { return false }
        retainedDevices = list
        gateLock.withLock {
            gateFingerCount = fingerCount
            systemGates = Dictionary(uniqueKeysWithValues: devices.map { (UInt(bitPattern: $0), SystemPinchGate()) })
        }
        self.fingerCount = fingerCount
        isPanelVisible = panelVisible
        self.perform = perform
        return true
    }

    func stop() {
        gateLock.withLock {
            systemGates.removeAll()
            gateFingerCount = 0
        }
        let unregister = symbol("MTUnregisterContactFrameCallback", as: Register.self)
        let stop = symbol("MTDeviceStop", as: Stop.self)
        for device in devices {
            unregister?(device, Self.callback)
            _ = stop?(device)
        }
        gestures.removeAll()
        devices.removeAll()
        retainedDevices = nil
        isPanelVisible = nil
        perform = nil
    }

    private func consumesSystemFrame(_ frame: [Int32: CGPoint], from device: UInt) -> Bool {
        guard #available(macOS 27.0, *) else { return false }
        return gateLock.withLock {
            systemGates[device]?.consumes(frame, fingerCount: gateFingerCount) ?? false
        }
    }

    private func receive(_ contacts: [Int32: CGPoint], from device: UInt, at timestamp: TimeInterval) {
        if let visible = isPanelVisible?(),
           let event = gestures[device]?.update(contacts, fingerCount: fingerCount, panelVisible: visible, at: timestamp) {
            perform?(event)
        }
    }

    private func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let framework, let address = dlsym(framework, name) else { return nil }
        return unsafeBitCast(address, to: type)
    }
}
