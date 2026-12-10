import CoreAudio
import Foundation

/// A running audio process as the HAL sees it (macOS 14.2+ "process objects").
public struct AudioProcess: Identifiable, Hashable {
    public let id: AudioObjectID          // the process object
    public let bundleID: String
    public let pid: pid_t
    public let isRunningOutput: Bool
}

/// A Core Audio process tap: a private, unmuted capture of other apps' *output* audio. Unmuted
/// means the tapped app keeps playing to its normal destination — we're only listening in — so we
/// can send, say, Ableton to Discord while you still hear it on your AirPods. Put `uuid` in an
/// aggregate's tap list (`kAudioAggregateDeviceTapListKey`) and the tapped audio shows up as an
/// input stream on that aggregate. macOS 14.2+.
///
/// One tap per app, ever: two per-app taps on the same process family fight over the audio and one
/// of them goes silent (seen live with the Stage and the engine both tapping Helium). So the engine
/// is the only thing in pancake that creates taps, and it fans one tap out to every sink the graph
/// asks for. A *global* tap (`Target.allExcept`) is different, and coexists with per-app taps of the
/// same processes in one aggregate (measured 2026-12-09: a per-app tap read its −20 dB tone at
/// exactly 0.100 with a global tap present, whichever was created first).
public final class ProcessTap {
    public enum Target: Hashable, CustomStringConvertible {
        /// One app's whole process family (`<bundle>` + `<bundle>.*`).
        case app(String)
        /// Every process except these apps' families — and pancake's own processes, always.
        case allExcept(Set<String>)

        public var description: String {
            switch self {
            case .app(let b): return b
            case .allExcept(let ex): return ex.isEmpty ? "all apps" : "all apps except \(ex.sorted().joined(separator: ", "))"
            }
        }
    }

    /// What the engine keys this tap by — in its tap table and the channel layout: the bundle id
    /// for an app tap, the node id for an all-apps-except tap.
    public let key: String
    public private(set) var target: Target
    public let tapID: AudioObjectID
    /// The tap's UID — its CATapDescription UUID string — for the aggregate tap list.
    public let uuid: String
    /// The process objects the description names: the ones mixed (app tap) or the ones left out
    /// (all-except tap). Updated in place (`update`) as processes come and go, so the tap — and the
    /// aggregate it sits in — outlives any one process.
    public private(set) var processObjects: [AudioObjectID]

    private let name: String
    private let uuidObject: UUID

    private init(key: String, target: Target, name: String, tapID: AudioObjectID, uuid: UUID, processObjects: [AudioObjectID]) {
        self.key = key
        self.target = target
        self.name = name
        self.tapID = tapID
        self.uuidObject = uuid
        self.uuid = uuid.uuidString
        self.processObjects = processObjects
    }

    public func destroy() { AudioHardwareDestroyProcessTap(tapID) }

    /// Whether the HAL still knows this tap. False after a coreaudiod restart: the ID then refers to
    /// nothing (or, worse, to something else), so it's checked by UID, not just by a successful read.
    public var isAlive: Bool {
        (try? tapID.getPropertyString(.init(kAudioTapPropertyUID))) == uuid
    }

    // MARK: Process enumeration

    /// Every process object the HAL lists that carries a bundle id.
    public static func processes() -> [AudioProcess] {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        let ids = (try? sys.getPropertyArray(.init(kAudioHardwarePropertyProcessObjectList), of: AudioObjectID.self)) ?? []
        return ids.compactMap { id in
            guard let bundleID = try? id.getPropertyString(.init(kAudioProcessPropertyBundleID)), !bundleID.isEmpty else { return nil }
            let pid = (try? id.getProperty(.init(kAudioProcessPropertyPID), as: pid_t.self)) ?? -1
            let out = ((try? id.getProperty(.init(kAudioProcessPropertyIsRunningOutput), as: UInt32.self)) ?? 0) != 0
            return AudioProcess(id: id, bundleID: bundleID, pid: pid, isRunningOutput: out)
        }
    }

    /// Every process object in an app's bundle-id *family*: the main process plus its helpers
    /// (`<bundle>.helper`, `.helper.GPU`, `.helper.Renderer`, …). This matters because Chromium- and
    /// Electron-based apps — browsers (Helium, Chrome), Discord, Slack — render their audio in a
    /// helper process, not the main one, so a tap on the main bundle id alone captures silence.
    public static func processObjects(forBundleID bundleID: String) -> [AudioObjectID] {
        processObjects(forBundleIDs: [bundleID])
    }

    /// The union of several apps' families, from one read of the process list.
    public static func processObjects(forBundleIDs bundleIDs: Set<String>) -> [AudioObjectID] {
        guard !bundleIDs.isEmpty else { return [] }
        return processes()
            .filter { p in bundleIDs.contains { p.bundleID == $0 || p.bundleID.hasPrefix($0 + ".") } }
            .map(\.id)
            .sorted()
    }

    /// pancake's own bundle ids: the app that drives the IOProc and the Stage that plays Program back.
    /// A global tap that heard either would re-capture what pancake just wrote — runaway feedback.
    public static let selfBundleIDs: Set<String> = ["com.pancake.app", "com.pancake.stage"]

    /// This process's own process object (the CLI has no bundle id, so it's found by pid).
    private static var ownProcessObject: AudioObjectID? {
        var pid = getpid()
        var obj = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &obj)
        return status == noErr && obj != 0 ? obj : nil
    }

    /// The process objects a target's description should name right now.
    public static func processObjects(for target: Target) -> [AudioObjectID] {
        switch target {
        case .app(let b):
            return processObjects(forBundleID: b)
        case .allExcept(let ex):
            var objs = Set(processObjects(forBundleIDs: ex.union(selfBundleIDs)))
            if let own = ownProcessObject { objs.insert(own) }
            return objs.sorted()
        }
    }

    // MARK: Creation

    private static func description(name: String, uuid: UUID, target: Target, processes: [AudioObjectID]) -> CATapDescription {
        let desc: CATapDescription
        switch target {
        case .app: desc = CATapDescription(stereoMixdownOfProcesses: processes)
        case .allExcept: desc = CATapDescription(stereoGlobalTapButExcludeProcesses: processes)
        }
        desc.name = name
        desc.uuid = uuid
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        return desc
    }

    /// Create a stereo tap. An app tap is a mixdown of the app's whole process family, so the
    /// audio-producing helper is included; it returns nil if none of the family is a HAL process
    /// (app not running). An all-except tap can always be made. Nil also if the HAL refuses.
    public static func create(key: String, target: Target, name: String) -> ProcessTap? {
        let objs = processObjects(for: target)
        if case .app = target, objs.isEmpty { return nil }
        let uuid = UUID()
        let desc = description(name: name, uuid: uuid, target: target, processes: objs)
        var tapID = AudioObjectID(0)
        let status = AudioHardwareCreateProcessTap(desc, &tapID)
        guard status == noErr, tapID != 0 else { return nil }
        return ProcessTap(key: key, target: target, name: name, tapID: tapID, uuid: uuid, processObjects: objs)
    }

    /// Whether `create` could make a tap for this target right now.
    public static func canCreate(_ target: Target) -> Bool {
        if case .app(let b) = target { return !processObjects(forBundleID: b).isEmpty }
        return true
    }

    /// Re-point the live tap — at an app's current processes (it relaunched, a helper spawned or
    /// quit), or at a new exclusion list — without destroying it. The tap keeps its UUID, so an
    /// aggregate holding it carries on untouched: no rebuild, no glitch on the outputs. The target's
    /// *kind* can't change (an app tap stays an app tap). Returns false if the HAL refused, in which
    /// case the caller should fall back to destroy + create.
    @discardableResult
    public func update(target newTarget: Target, processObjects newObjects: [AudioObjectID]) -> Bool {
        let sorted = newObjects.sorted()
        guard sorted != processObjects || newTarget != target else { return true }
        let desc = Self.description(name: name, uuid: uuidObject, target: newTarget, processes: sorted)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyDescription,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var unmanaged = Unmanaged.passUnretained(desc)
        let status = withUnsafePointer(to: &unmanaged) { ptr in
            AudioObjectSetPropertyData(tapID, &address, 0, nil, UInt32(MemoryLayout<Unmanaged<CATapDescription>>.size), ptr)
        }
        guard status == noErr else { return false }
        processObjects = sorted
        target = newTarget
        return true
    }
}
