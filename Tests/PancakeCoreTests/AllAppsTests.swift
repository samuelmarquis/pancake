@testable import PancakeCore
import Testing

/// The "all apps except…" source: a single global tap with an exclusion list. The exclusions are not
/// topology — editing them must re-point the live tap, never rebuild the aggregate.
@Suite struct AllAppsTests {
    private func graph(except: [String]) -> Graph {
        var g = Graph.stereoOutput("dev-a")
        g.upsert(.program)
        g.upsert(.apps(id: "A", except: except, label: "All apps"))
        g.connect(Port("apps:A", 0), Port(Graph.programID, 0))
        g.connect(Port("apps:A", 1), Port(Graph.programID, 1))
        return g
    }

    @Test func roundTripsAndIsASource() throws {
        let g = graph(except: ["com.hnc.Discord", "us.zoom.xos"])
        let text = try g.jsonString()
        let compact = text.filter { $0 != " " && $0 != "\n" }
        #expect(compact.contains(#""type":"apps""#), Comment(rawValue: text))
        #expect(compact.contains(#""except":["com.hnc.Discord","us.zoom.xos"]"#), Comment(rawValue: text))
        #expect(try Graph(jsonString: text) == g)
        let kind = NodeKind.apps(id: "A", except: [])
        #expect(kind.isSource && !kind.isSink && kind.deviceUID == nil)
    }

    @Test func exclusionsAreNotTopology() {
        let a = graph(except: ["com.hnc.Discord"])
        var b = a
        b.setExclusions("apps:A", ["com.hnc.Discord", "us.zoom.xos"])
        #expect(a.hasSameTopology(as: b))
        #expect(a.exclusionsByNode != b.exclusionsByNode)
        #expect(b.exclusionsByNode["apps:A"] == ["com.hnc.Discord", "us.zoom.xos"])
        var c = b
        c.remove("apps:A")
        #expect(!b.hasSameTopology(as: c))
    }

    @Test func setExclusionsDropsDuplicatesAndIgnoresOtherKinds() {
        var g = graph(except: [])
        g.setExclusions("apps:A", ["x", "y", "x"])
        #expect(g.exclusionsByNode["apps:A"] == ["x", "y"])
        let before = g
        g.setExclusions(Graph.programID, ["x"])
        #expect(g == before)
    }

    @Test func compilerRoutesItByNodeID() {
        let g = graph(except: ["com.hnc.Discord"])
        var layout = ChannelLayout()
        layout.inputs = ["Pancake_UID": [.init(buffer: 0, channel: 0), .init(buffer: 0, channel: 1)],
                         "apps:A": [.init(buffer: 4, channel: 0), .init(buffer: 4, channel: 1)]]
        layout.outputs = ["dev-a": [.init(buffer: 1, channel: 0), .init(buffer: 1, channel: 1)],
                          "prog": [.init(buffer: 3, channel: 0), .init(buffer: 3, channel: 1)]]
        let r = MatrixCompiler.compile(graph: g, layout: layout, hubUID: "Pancake_UID", micUID: "pmic", programUID: "prog")
        #expect(r.routes.map { "\($0)" }.contains("b4c0 -> b3c0 ×1.0"), Comment(rawValue: "\(r.routes)"))
        #expect(r.routes.map { "\($0)" }.contains("b4c1 -> b3c1 ×1.0"), Comment(rawValue: "\(r.routes)"))
    }
}
