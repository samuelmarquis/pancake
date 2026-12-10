@testable import PancakeCore
import Testing

/// The menu's hover text for a sample-rate mismatch, in the shape it took on 2026-12-08: Ableton at
/// 44.1 kHz on the Pancake driver (all four devices share its rate), the AirPods clocking the engine
/// at 48 kHz.
@Suite struct RateMismatchTests {
    @Test func kHzFormatting() {
        #expect(RateMismatch.kHz(48000) == "48 kHz")
        #expect(RateMismatch.kHz(44100) == "44.1 kHz")
        #expect(RateMismatch.kHz(88200) == "88.2 kHz")
    }

    @Test func explainsTheDriverAtTheDAWsRate() {
        let m = RateMismatch(engineRate: 48000, clockName: "AirPods",
                             devices: [.init(name: "Pancake", rate: 44100),
                                       .init(name: "Pancake Mic", rate: 44100),
                                       .init(name: "Pancake Program", rate: 44100)])
        #expect(m.explanation.hasPrefix("Sample rates don't match. pancake is running at 48 kHz (the clock is AirPods), but Pancake, Pancake Mic and Pancake Program are at 44.1 kHz."))
        #expect(m.explanation.contains("Set that app to 48 kHz"))
        #expect(m.logLine.contains("Pancake Program is at 44.1 kHz"))
    }

    @Test func oneDeviceReadsSingular() {
        let m = RateMismatch(engineRate: 48000, clockName: "MacBook Pro Speakers",
                             devices: [.init(name: "Pancake Stage", rate: 44100)])
        #expect(m.explanation.contains("but Pancake Stage is at 44.1 kHz. Audio through it"))
    }
}
