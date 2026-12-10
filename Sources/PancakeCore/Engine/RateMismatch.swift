/// Pancake driver devices whose nominal sample rate isn't the running aggregate's.
///
/// The aggregate's rate is chosen once, at build (the clock master's rate), and the HAL does not
/// pull a sub-device back to it when something else changes that device's rate later. A DAW does
/// exactly that: Ableton Live set to 44.1 kHz and playing through Pancake sets the driver to 44.1 kHz
/// every time it opens its audio, and all four Pancake devices share that one rate. With the AirPods
/// as the clock (they only run at 48 kHz) there is then no common rate, and everything through the
/// mismatched devices goes silent — seen 2026-11-15 and 2026-12-08 as a screen share with video and no
/// sound. (Hardware at another rate is fine — the aggregate resamples it; only the driver's devices
/// fall silent.) The engine reports it rather than fixing it: rewriting the rate would fight the DAW, and
/// changing a device's rate under a running set is exactly the surprise a live performance can't take.
public struct RateMismatch: Equatable, Sendable {
    public struct Device: Equatable, Sendable {
        public let name: String
        public let rate: Double
        public init(name: String, rate: Double) { self.name = name; self.rate = rate }
    }

    /// The aggregate's rate, and the sub-device whose clock it follows.
    public let engineRate: Double
    public let clockName: String
    public let devices: [Device]

    public init(engineRate: Double, clockName: String, devices: [Device]) {
        self.engineRate = engineRate
        self.clockName = clockName
        self.devices = devices
    }

    /// "44.1 kHz", "48 kHz".
    public static func kHz(_ rate: Double) -> String {
        let k = rate / 1000
        return k == k.rounded() ? "\(Int(k)) kHz" : "\(k) kHz"
    }

    /// One line for the log.
    public var logLine: String {
        "sample rate mismatch: engine runs at \(Self.kHz(engineRate)) (clock: \(clockName)) but "
            + devices.map { "\($0.name) is at \(Self.kHz($0.rate))" }.joined(separator: ", ")
            + "; audio through \(devices.count == 1 ? "it" : "them") will be silent or wrong until the rates match"
    }

    /// What the menu's warning says on hover.
    public var explanation: String {
        let names = devices.map(\.name)
        let list = names.count <= 2 ? names.joined(separator: " and ")
            : names.dropLast().joined(separator: ", ") + " and " + names.last!
        let rates = Set(devices.map(\.rate))
        let theirs = rates.count == 1 ? Self.kHz(rates.first!) : "a different rate"
        return "Sample rates don't match. pancake is running at \(Self.kHz(engineRate)) "
            + "(the clock is \(clockName)), but \(list) \(names.count == 1 ? "is" : "are") at \(theirs). "
            + "Audio through \(names.count == 1 ? "it" : "them") — including the screen share — will be silent or wrong.\n\n"
            + "Usually an audio app set this: a DAW changes Pancake's rate to its own when it opens the device. "
            + "Set that app to \(Self.kHz(engineRate)) (Ableton Live: Settings → Audio → Sample Rate), "
            + "or match the device in Audio MIDI Setup."
    }
}
