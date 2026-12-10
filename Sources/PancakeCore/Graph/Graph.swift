import Foundation

/// The routing graph. This is the *desired* state, as the user wrote it — it may reference
/// devices that are unplugged right now. The engine derives what can actually run from it.
///
/// Persisted as JSON at `~/.config/pancake/graph.json`; see `GraphStore`.

public struct NodeID: Hashable, Codable, ExpressibleByStringLiteral, CustomStringConvertible, Comparable {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(rawValue) }
    public var description: String { rawValue }
    public static func < (a: NodeID, b: NodeID) -> Bool { a.rawValue < b.rawValue }
}

public enum NodeKind: Hashable, Codable {
    /// "Pancake" — the virtual device apps play into. A *source* from the graph's point of view.
    case hub
    /// "Pancake Mic" — the virtual device apps record from. A *sink*.
    case mic
    /// A physical input device (microphone, interface input). Source.
    case input(deviceUID: String)
    /// A physical output device. Sink.
    case output(deviceUID: String)
    /// A per-process tap (macOS 14.2+): an app's output audio, captured by bundle id. Source. The
    /// engine owns every tap — one per app, fanned to as many sinks as the graph wires it to.
    case tap(bundleID: String)
    /// A capture-to-disk sink. Not a device — the engine mixes what's wired in into a ring and a
    /// drain thread writes it to a file. `id` is a stable identifier so multiple recorders persist.
    case recorder(id: String)
    /// "Pancake Program" — the screen-share bus. A *sink*: the engine mixes whatever is wired into
    /// it (app taps, the hub, a mic…) onto this silent virtual device, and the Stage plays it back
    /// as its own process output so a window-share of the Stage carries exactly this mix.
    case program
    /// A summing bus: the one node with a port on *both* sides. Everything wired in is summed into
    /// an intermediate buffer, processed there (compressor, trim — see `BusParams`), and the result
    /// fans out to whatever the bus is wired to. `id` is stable so its parameters persist.
    case bus(id: String)
    /// "All apps except…": every process's output audio *but* these apps' (by bundle id, each with
    /// its helper family), as one stereo source. One global process tap that excludes them, kept
    /// current in place as their processes come and go — so "everything but Discord and Zoom" is one
    /// node instead of a tap per app that has to be added by hand whenever something new plays.
    /// pancake's own processes are always excluded too (it would feed back). `except` is not
    /// topology: editing it re-points the live tap, no rebuild. `id` is stable so there can be several.
    case apps(id: String, except: [String])

    /// Has an output port (something can be wired *from* it).
    public var isSource: Bool {
        switch self {
        case .hub, .input, .tap, .bus, .apps: return true
        case .mic, .output, .recorder, .program: return false
        }
    }
    /// Has an input port (something can be wired *into* it). A bus is both.
    public var isSink: Bool {
        switch self {
        case .mic, .output, .recorder, .program, .bus: return true
        case .hub, .input, .tap, .apps: return false
        }
    }

    /// The device UID this node is backed by, for the kinds that are backed by a device.
    public var deviceUID: String? {
        switch self {
        case .input(let uid), .output(let uid): return uid
        case .hub, .mic, .tap, .recorder, .program, .bus, .apps: return nil
        }
    }

    // Hand-written Codable so the config file reads as {"type":"output","device":"…"} rather
    // than Swift's synthesized {"output":{"deviceUID":"…"}}.
    private enum CodingKeys: String, CodingKey { case type, device, bundle, id, except }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "hub": self = .hub
        case "mic": self = .mic
        case "input": self = .input(deviceUID: try c.decode(String.self, forKey: .device))
        case "output": self = .output(deviceUID: try c.decode(String.self, forKey: .device))
        case "tap": self = .tap(bundleID: try c.decode(String.self, forKey: .bundle))
        case "recorder": self = .recorder(id: try c.decode(String.self, forKey: .id))
        case "program": self = .program
        case "bus": self = .bus(id: try c.decode(String.self, forKey: .id))
        case "apps": self = .apps(id: try c.decode(String.self, forKey: .id),
                                  except: try c.decodeIfPresent([String].self, forKey: .except) ?? [])
        default: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown node type \(type)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .hub: try c.encode("hub", forKey: .type)
        case .mic: try c.encode("mic", forKey: .type)
        case .input(let uid): try c.encode("input", forKey: .type); try c.encode(uid, forKey: .device)
        case .output(let uid): try c.encode("output", forKey: .type); try c.encode(uid, forKey: .device)
        case .tap(let b): try c.encode("tap", forKey: .type); try c.encode(b, forKey: .bundle)
        case .recorder(let id): try c.encode("recorder", forKey: .type); try c.encode(id, forKey: .id)
        case .program: try c.encode("program", forKey: .type)
        case .bus(let id): try c.encode("bus", forKey: .type); try c.encode(id, forKey: .id)
        case .apps(let id, let except):
            try c.encode("apps", forKey: .type); try c.encode(id, forKey: .id); try c.encode(except, forKey: .except)
        }
    }
}

/// What a bus does to its sum. Not topology: changing these hot-swaps the routing matrix like a gain
/// change, never rebuilds the aggregate. Persisted under `Graph.buses` keyed by the bus node's id,
/// and only when non-default, so the file stays clean. All fields have defaults so a hand-edited
/// block can name just the ones it cares about.
public struct BusParams: Hashable, Codable {
    /// The bus's own master gain, linear, always applied (after the compressor).
    public var trim: Float = 1
    public var compressor: Bool = false
    public var threshold: Float = -18      // dBFS
    public var ratio: Float = 4            // :1
    public var attack: Float = 10          // ms
    public var release: Float = 120        // ms
    public var knee: Float = 6             // dB, 0 = hard
    public var makeup: Float = 0           // dB

    public init() {}

    private enum CodingKeys: String, CodingKey { case trim, compressor, threshold, ratio, attack, release, knee, makeup }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trim = try c.decodeIfPresent(Float.self, forKey: .trim) ?? 1
        compressor = try c.decodeIfPresent(Bool.self, forKey: .compressor) ?? false
        threshold = try c.decodeIfPresent(Float.self, forKey: .threshold) ?? -18
        ratio = try c.decodeIfPresent(Float.self, forKey: .ratio) ?? 4
        attack = try c.decodeIfPresent(Float.self, forKey: .attack) ?? 10
        release = try c.decodeIfPresent(Float.self, forKey: .release) ?? 120
        knee = try c.decodeIfPresent(Float.self, forKey: .knee) ?? 6
        makeup = try c.decodeIfPresent(Float.self, forKey: .makeup) ?? 0
    }
}

public struct Node: Hashable, Codable, Identifiable {
    public var id: NodeID
    public var kind: NodeKind
    /// Human label, purely cosmetic (the device name at the time it was added).
    public var label: String?

    public init(id: NodeID, kind: NodeKind, label: String? = nil) {
        self.id = id
        self.kind = kind
        self.label = label
    }

    public static let hub = Node(id: Graph.hubID, kind: .hub, label: "Pancake")
    public static let mic = Node(id: Graph.micID, kind: .mic, label: "Pancake Mic")
    public static let program = Node(id: Graph.programID, kind: .program, label: "Pancake Program")
    public static func output(_ uid: String, label: String? = nil) -> Node { Node(id: NodeID("out:" + uid), kind: .output(deviceUID: uid), label: label) }
    public static func input(_ uid: String, label: String? = nil) -> Node { Node(id: NodeID("in:" + uid), kind: .input(deviceUID: uid), label: label) }
    public static func tap(_ bundleID: String, label: String? = nil) -> Node { Node(id: NodeID("tap:" + bundleID), kind: .tap(bundleID: bundleID), label: label) }
    public static func recorder(id: String = UUID().uuidString, label: String? = nil) -> Node { Node(id: NodeID("rec:" + id), kind: .recorder(id: id), label: label) }
    public static func bus(id: String = UUID().uuidString, label: String? = nil) -> Node { Node(id: NodeID("bus:" + id), kind: .bus(id: id), label: label) }
    public static func apps(id: String = UUID().uuidString, except: [String] = [], label: String? = nil) -> Node {
        Node(id: NodeID("apps:" + id), kind: .apps(id: id, except: except), label: label)
    }

    /// The node as topology sees it: an "all apps except" node's exclusions aren't topology (the
    /// engine re-points the live tap in place), so they're blanked here.
    var topologyShape: Node {
        guard case .apps(let id, _) = kind else { return self }
        return Node(id: self.id, kind: .apps(id: id, except: []), label: label)
    }
}

public struct Port: Hashable, Codable, CustomStringConvertible {
    public var node: NodeID
    public var channel: Int
    public init(_ node: NodeID, _ channel: Int) {
        self.node = node
        self.channel = channel
    }
    public var description: String { "\(node):\(channel)" }
}

public struct Link: Hashable, Codable, CustomStringConvertible {
    public var from: Port
    public var to: Port
    /// Linear gain. Defaults to unity and is never written by the program — see DESIGN.md.
    public var gain: Float

    public init(from: Port, to: Port, gain: Float = 1) {
        self.from = from
        self.to = to
        self.gain = gain
    }

    private enum CodingKeys: String, CodingKey { case from, to, gain }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        from = try c.decode(Port.self, forKey: .from)
        to = try c.decode(Port.self, forKey: .to)
        gain = try c.decodeIfPresent(Float.self, forKey: .gain) ?? 1
    }

    public var description: String { "\(from) -> \(to)" + (gain == 1 ? "" : " ×\(gain)") }
}

/// How hard the engine holds a section's selection. Not topology — a change here never rebuilds
/// the aggregate (see `hasSameTopology`), it only changes the engine's follow/pin behaviour.
public struct Policy: Hashable, Codable {
    /// Locked output: don't follow the system default output (no auto-switch to AirPods on connect,
    /// no Control-Center following); pin the chosen device; if it vanishes, stay muted rather than
    /// falling to speakers, and keep asking Bluetooth for it back. Unlocked (default) = follow.
    public var lockOutput: Bool = false
    /// Locked input: pin the *system default input* to the device feeding Pancake Mic, re-asserting
    /// it whenever something (AirPods connecting) tries to steal it — which is what drags Bluetooth
    /// output into low-quality HFP. Unlocked (default) = leave the system default input alone.
    public var lockInput: Bool = false

    public init(lockOutput: Bool = false, lockInput: Bool = false) {
        self.lockOutput = lockOutput
        self.lockInput = lockInput
    }

    // Tolerant of hand-edits: a policy block missing either key just defaults it to false, so
    // `"policy": {"lockInput": true}` in the graph file loads fine.
    private enum CodingKeys: String, CodingKey { case lockOutput, lockInput }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lockOutput = try c.decodeIfPresent(Bool.self, forKey: .lockOutput) ?? false
        lockInput = try c.decodeIfPresent(Bool.self, forKey: .lockInput) ?? false
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(lockOutput, forKey: .lockOutput)
        try c.encode(lockInput, forKey: .lockInput)
    }
}

public struct Graph: Hashable, Codable {
    public static let hubID: NodeID = "hub"
    public static let micID: NodeID = "mic"
    public static let programID: NodeID = "program"

    public var nodes: [Node]
    public var links: [Link]
    /// Holding behaviour for the output/input sections. Persisted only when non-default so the
    /// graph file stays clean, and old files without it still load.
    public var policy: Policy
    /// Per-bus processing, keyed by the bus node's id (`bus:…`). Absent = defaults. Like gains,
    /// not topology (see `hasSameTopology`).
    public var buses: [NodeID: BusParams]

    public init(nodes: [Node] = [.hub], links: [Link] = [], policy: Policy = Policy(), buses: [NodeID: BusParams] = [:]) {
        self.nodes = nodes
        self.links = links
        self.policy = policy
        self.buses = buses
    }

    private enum CodingKeys: String, CodingKey { case nodes, links, policy, buses }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nodes = try c.decode([Node].self, forKey: .nodes)
        links = try c.decode([Link].self, forKey: .links)
        policy = try c.decodeIfPresent(Policy.self, forKey: .policy) ?? Policy()
        let raw = try c.decodeIfPresent([String: BusParams].self, forKey: .buses) ?? [:]
        buses = Dictionary(uniqueKeysWithValues: raw.map { (NodeID($0.key), $0.value) })
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(nodes, forKey: .nodes)
        try c.encode(links, forKey: .links)
        if policy != Policy() { try c.encode(policy, forKey: .policy) }
        let nonDefault = buses.filter { $0.value != BusParams() }
        if !nonDefault.isEmpty {
            try c.encode(Dictionary(uniqueKeysWithValues: nonDefault.map { ($0.key.rawValue, $0.value) }), forKey: .buses)
        }
    }

    /// A bus's parameters (defaults if never set).
    public func busParams(_ id: NodeID) -> BusParams { buses[id] ?? BusParams() }
    public mutating func setBusParams(_ id: NodeID, _ p: BusParams) { buses[id] = p == BusParams() ? nil : p }

    /// The simplest useful graph: everything apps play goes to one output device, L→L, R→R.
    public static func stereoOutput(_ uid: String, label: String? = nil) -> Graph {
        var g = Graph()
        g.setOutput(uid: uid, label: label)
        return g
    }

    // MARK: Queries

    public func node(_ id: NodeID) -> Node? { nodes.first { $0.id == id } }

    public func links(from id: NodeID) -> [Link] { links.filter { $0.from.node == id } }
    public func links(to id: NodeID) -> [Link] { links.filter { $0.to.node == id } }

    /// Output devices fed (directly) by the hub, in link order.
    public var hubOutputDeviceUIDs: [String] {
        var seen: [String] = []
        for l in links(from: Graph.hubID) {
            if case .output(let uid)? = node(l.to.node)?.kind, !seen.contains(uid) { seen.append(uid) }
        }
        return seen
    }

    /// Input devices feeding Pancake Mic (directly), in link order.
    public var micInputDeviceUIDs: [String] {
        var seen: [String] = []
        for l in links(to: Graph.micID) {
            if case .input(let uid)? = node(l.from.node)?.kind, !seen.contains(uid) { seen.append(uid) }
        }
        return seen
    }

    /// Nodes feeding the Pancake Program bus (directly), in link order — what the screen share carries.
    public var programSourceNodeIDs: [NodeID] {
        var seen: [NodeID] = []
        for l in links(to: Graph.programID) where !seen.contains(l.from.node) { seen.append(l.from.node) }
        return seen
    }

    /// Every device UID any node references.
    public var referencedDeviceUIDs: Set<String> {
        Set(nodes.compactMap { $0.kind.deviceUID })
    }

    // MARK: Mutation

    public mutating func upsert(_ node: Node) {
        if let i = nodes.firstIndex(where: { $0.id == node.id }) { nodes[i] = node } else { nodes.append(node) }
    }

    /// Set the apps an "all apps except" node leaves out (bundle ids; order kept, duplicates dropped).
    /// Not topology — the engine re-points the live tap in place.
    public mutating func setExclusions(_ id: NodeID, _ bundleIDs: [String]) {
        guard let i = nodes.firstIndex(where: { $0.id == id }), case .apps(let aid, _) = nodes[i].kind else { return }
        var seen = Set<String>()
        nodes[i].kind = .apps(id: aid, except: bundleIDs.filter { seen.insert($0).inserted })
    }

    /// Exclusion lists of every "all apps except" node, keyed by node id.
    public var exclusionsByNode: [NodeID: [String]] {
        var out: [NodeID: [String]] = [:]
        for n in nodes { if case .apps(_, let except) = n.kind { out[n.id] = except } }
        return out
    }

    public mutating func remove(_ id: NodeID) {
        nodes.removeAll { $0.id == id }
        links.removeAll { $0.from.node == id || $0.to.node == id }
        buses[id] = nil
    }

    /// Drops nodes nothing links to or from (except the hub, which is always present).
    public mutating func pruneOrphans() {
        let used = Set(links.flatMap { [$0.from.node, $0.to.node] })
        nodes.removeAll { $0.id != Graph.hubID && !used.contains($0.id) }
        buses = buses.filter { b in nodes.contains { $0.id == b.key } }
    }

    public mutating func connect(_ from: Port, _ to: Port, gain: Float = 1) {
        links.removeAll { $0.from == from && $0.to == to }
        links.append(Link(from: from, to: to, gain: gain))
    }

    /// "Select output device": the hub feeds exactly this output, channel for channel.
    /// This is the fast path's one and only graph mutation.
    public mutating func setOutput(uid: String, channels: Int = 2, label: String? = nil) {
        // Drop the hub's existing links to output devices; leave everything else alone.
        let outputNodeIDs = Set(nodes.filter { if case .output = $0.kind { return true } else { return false } }.map(\.id))
        links.removeAll { $0.from.node == Graph.hubID && outputNodeIDs.contains($0.to.node) }
        upsert(.hub)
        let out = Node.output(uid, label: label)
        upsert(out)
        for ch in 0..<channels {
            links.append(Link(from: Port(Graph.hubID, ch), to: Port(out.id, ch)))
        }
        pruneOrphans()
    }

    /// "Select input device": exactly this physical input feeds Pancake Mic (what apps like
    /// Discord record), channel for channel. A mono source is fanned to both mic channels so it
    /// arrives centred. Mirror of `setOutput`.
    public mutating func setInput(uid: String, channels: Int = 2, label: String? = nil) {
        let inputNodeIDs = Set(nodes.filter { if case .input = $0.kind { return true } else { return false } }.map(\.id))
        links.removeAll { $0.to.node == Graph.micID && inputNodeIDs.contains($0.from.node) }
        upsert(.mic)
        let inp = Node.input(uid, label: label)
        upsert(inp)
        if channels <= 1 {
            links.append(Link(from: Port(inp.id, 0), to: Port(Graph.micID, 0)))
            links.append(Link(from: Port(inp.id, 0), to: Port(Graph.micID, 1)))
        } else {
            for ch in 0..<min(channels, 2) {
                links.append(Link(from: Port(inp.id, ch), to: Port(Graph.micID, ch)))
            }
        }
        pruneOrphans()
    }

    /// Stop feeding Pancake Mic from any physical input (drops the mic node if nothing else needs it).
    public mutating func clearInput() {
        let inputNodeIDs = Set(nodes.filter { if case .input = $0.kind { return true } else { return false } }.map(\.id))
        links.removeAll { $0.to.node == Graph.micID && inputNodeIDs.contains($0.from.node) }
        pruneOrphans()
    }

    // MARK: Process taps (per-app capture → Pancake Mic)

    /// Capture an app's audio (by bundle id, via a process tap) into Pancake Mic. `send` is the
    /// initial mix gain: 0 (default) means tapped but *not* sent to Discord — the "Send DAW"
    /// toggle flips it — and 1 means sent. Stereo tap → mic L/R; it *sums* with the voice already
    /// feeding the mic, so Discord hears both.
    public mutating func setTap(bundleID: String, label: String? = nil, send: Float = 0) {
        upsert(.mic)
        let tap = Node.tap(bundleID, label: label)
        upsert(tap)
        links.removeAll { $0.from.node == tap.id && $0.to.node == Graph.micID }
        links.append(Link(from: Port(tap.id, 0), to: Port(Graph.micID, 0), gain: send))
        links.append(Link(from: Port(tap.id, 1), to: Port(Graph.micID, 1), gain: send))
        pruneOrphans()
    }

    public mutating func clearTap(bundleID: String) {
        remove(Node.tap(bundleID).id)
        pruneOrphans()
    }

    /// Turn a tap's send-to-Discord on/off by setting its mic-link gains (0 or 1). Gain-only, so
    /// the engine hot-swaps the matrix under the running IOProc — no rebuild, no glitch.
    public mutating func setTapSend(bundleID: String, on: Bool) {
        let tapID = Node.tap(bundleID).id
        for i in links.indices where links[i].from.node == tapID && links[i].to.node == Graph.micID {
            links[i].gain = on ? 1 : 0
        }
    }

    /// Bundle ids of the taps feeding Pancake Mic, in link order.
    public var micTapBundleIDs: [String] {
        var seen: [String] = []
        for l in links(to: Graph.micID) {
            if case .tap(let b)? = node(l.from.node)?.kind, !seen.contains(b) { seen.append(b) }
        }
        return seen
    }

    /// Whether a tap is currently sending to Discord (any of its mic links has nonzero gain).
    public func tapSendOn(bundleID: String) -> Bool {
        let tapID = Node.tap(bundleID).id
        return links.contains { $0.from.node == tapID && $0.to.node == Graph.micID && $0.gain > 0 }
    }

    /// True when the two graphs differ in anything other than gains — i.e. the aggregate must be rebuilt.
    public func hasSameTopology(as other: Graph) -> Bool {
        Set(nodes.map(\.topologyShape)) == Set(other.nodes.map(\.topologyShape))
            && Set(links.map { LinkShape($0) }) == Set(other.links.map { LinkShape($0) })
    }

    private struct LinkShape: Hashable {
        let from: Port, to: Port
        init(_ l: Link) { from = l.from; to = l.to }
    }
}
