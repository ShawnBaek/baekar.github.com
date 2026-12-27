import BaekARCore
import BaekAREvaluation
@testable import BaekARLanguage
import BaekARVision
import XCTest

final class SpatialToolsTests: XCTestCase {
    /// One room for all tests; `tidy` puts everything back.
    nonisolated(unsafe) private static var shared: LanguageBenchmark.Room?
    private func room() throws -> LanguageBenchmark.Room {
        let room = try Self.shared ?? LanguageBenchmark.Room()
        Self.shared = room
        room.tidy()
        return room
    }

    private func call(_ room: LanguageBenchmark.Room, _ tool: String, _ arguments: String) throws -> JSONValue {
        try XCTUnwrap(JSONValue(parsing: SpatialTools.call(tool, arguments: arguments, on: room.memory)))
    }
    private func names(_ value: JSONValue, _ key: String) -> [String] {
        guard case .array(let items)? = value[key] else { return [] }
        return items.compactMap { $0.string ?? $0["name"]?.string }
    }
    private func position(_ room: LanguageBenchmark.Room, _ name: String) throws -> Vec3 { try XCTUnwrap(room.position(name)) }

    func testFindTellsPlacesAsTheUserSeesThem() throws {
        let r = try room()
        func place(_ query: String) throws -> String {
            guard case .array(let items)? = try call(r, "find", #"{"query":"\#(query)"}"#)["found"], items.count == 1 else { return "not one" }
            return items[0]["where"]?.string ?? "nowhere"
        }
        XCTAssertEqual(try place("레시피"), "1.5 m away, to the left")
        XCTAssertEqual(try place("레시피를"), "1.5 m away, to the left", "with a particle")
        XCTAssertEqual(try place("토마토"), "1.5 m away, to the left", "from the note")
        XCTAssertEqual(try place("우산"), "3 m away, behind the user")
        XCTAssertEqual(try place("the Spare Key"), "2 m away, straight ahead")
        XCTAssertEqual(try place("PLANT"), "2.1 m away, ahead to the left")
        XCTAssertEqual(try place("passport"), "2.1 m away, to the right, 1 m below eye level")
    }

    func testFindOffersWhatThereIs() throws {
        let r = try room(), nothing = try call(r, "find", #"{"query":"umbrella"}"#)
        XCTAssertEqual(names(nothing, "found"), [])
        XCTAssertEqual(names(nothing, "items").count, 6, "the model can tell that 우산 is an umbrella")
        XCTAssertEqual(names(try call(r, "describe", ""), "items").first, "약", "nearest first")
        XCTAssertEqual(names(try call(r, "find", "{}"), "items").count, 6)
    }

    func testPlace() throws {
        let r = try room()
        XCTAssertEqual(try call(r, "place", #"{"name":"lamp","near":"me","direction":"right","metres":2,"note":"off at ten"}"#)["where"]?.string,
                       "2 m away, to the right, 0.8 m from 약")
        XCTAssertLessThan((try position(r, "lamp") - Vec3(2, 0, 0)).length, 0.02)
        XCTAssertEqual(r.memory.map.anchors.last?.note, "off at ten")
        // As the user sees it: in front of the umbrella behind them is nearer to them.
        _ = try call(r, "place", #"{"name":"boots","near":"우산","direction":"in_front","metres":"0.5"}"#)
        XCTAssertLessThan((try position(r, "boots") - Vec3(0, 0, -2.5)).length, 0.02)
        _ = try call(r, "place", #"{"name":"hat","near":"spare key","direction":"left","metres":1}"#)
        XCTAssertLessThan((try position(r, "hat") - Vec3(-1, 0, 2)).length, 0.02)
        // Where the user looks there is a wall, 1 to 5 metres away in this room.
        for (i, how) in [#""near":"me","direction":null,"metres":null"#, #""direction":"where_user_looks""#, #""near":"me","direction":"in_front","metres":0"#].enumerated() {
            _ = try call(r, "place", "{\"name\":\"list \(i)\",\(how)}")
            XCTAssertGreaterThan(try position(r, "list \(i)").z, 0.5)
            XCTAssertLessThan(try position(r, "list \(i)").z, 5)
        }
    }

    func testMove() throws {
        let r = try room()
        _ = try call(r, "move", #"{"name":"약","direction":"above","metres":0.3}"#)
        XCTAssertLessThan((try position(r, "약") - Vec3(1.2, 0.3, 0)).length, 0.02)
        XCTAssertEqual(r.memory.map.anchors.first { $0.name == "약" }?.note, "저녁 먹고 한 알", "the note stays")
        XCTAssertEqual(r.memory.map.anchors.count, 6)
        let mistake = try call(r, "move", #"{"name":"soup","near":"me"}"#)
        XCTAssertNotNil(mistake["error"])
        XCTAssertEqual(names(mistake, "items").count, 6)
    }

    /// Whatever a model sends, it gets an answer it can use, and nothing changes.
    func testMistakesOfTheModel() throws {
        let r = try room()
        for (tool, arguments) in [
            ("find", "recipe"), ("find", "[1]"), ("fly", "{}"), ("place", "{}"), ("place", #"{"name":"  "}"#), ("place", #"{"name":"plant"}"#),
            ("place", #"{"name":"a","near":"sofa"}"#), ("place", #"{"name":"a","direction":"north"}"#), ("place", #"{"name":"a","metres":-1}"#),
            ("place", #"{"name":"a","metres":1e300}"#), ("place", #"{"name":"a","metres":true}"#), ("move", #"{"name":"plant"}"#),
            ("move", #"{"name":"plant","near":"plant"}"#), ("move", "{\"name\":\"\(String(repeating: "x", count: 5000))\",\"near\":\"me\"}"),
            ("place", "{\"name\":\"\(String(repeating: "x", count: 5000))\"}"),
        ] {
            XCTAssertNotNil(try call(r, tool, arguments)["error"], "\(tool) \(arguments.prefix(60))")
        }
        XCTAssertTrue(r.isTidy())
    }

    func testBeforeThePlaceIsKnown() throws {
        let empty = SpatialMemory()
        XCTAssertTrue(SpatialTools.call("place", arguments: #"{"name":"a"}"#, on: empty).contains("move it sideways"))
        XCTAssertTrue(SpatialTools.call("find", arguments: #"{"query":"a"}"#, on: empty).contains("Nothing has been left"))
        // A saved map before the camera has recognized it: neighbours still help.
        let r = try room(), later = SpatialMemory(map: r.memory.map)
        let found = SpatialTools.call("find", arguments: #"{"query":"plant"}"#, on: later)
        XCTAssertTrue(found.contains("does not recognize") && found.contains("1.5 m from 레시피"), found)
        XCTAssertTrue(SpatialTools.call("move", arguments: #"{"name":"plant","near":"me"}"#, on: later).contains("error"))
    }

    func testDefinitionsAreWhatRuntimesExpect() throws {
        let instructions = SpatialTools.instructions(for: try room().memory)
        XCTAssertTrue(instructions.contains("레시피, 우산, 약"))
        guard case .array(let tools)? = JSONValue(parsing: SpatialTools.definitions) else { return XCTFail("not JSON") }
        XCTAssertEqual(tools.compactMap { $0["function"]?["name"]?.string }, ["describe", "find", "place", "move"])
        let place = tools[2]["function"]?["parameters"]
        XCTAssertEqual(place?["type"]?.string, "object")
        XCTAssertEqual(place?["properties"]?["metres"]?["type"]?.string, "number")
        XCTAssertLessThan(SpatialTools.definitions.utf8.count + instructions.utf8.count, 4000, "small models have little room")
    }

    func testJSON() throws {
        for text in [#"{"a":[1,-2.5,true,false,null,"x\n\"\\"],"b":{}}"#, "[]", "0", #""한글""#] {
            XCTAssertEqual(JSONValue(parsing: text)?.encoded, text)
        }
        XCTAssertEqual(JSONValue(parsing: #" "\uD55C\uae00 \ud83d\ude00\/" "#)?.string, "한글 😀/")
        XCTAssertEqual(JSONValue(parsing: "1.25e2")?.encoded, "125")
        XCTAssertEqual(JSONValue.number(-0.001).encoded, "0")
        XCTAssertEqual(JSONValue.number(2.05).encoded, "2.05")
        for bad in ["", "{", "[1,]", "{\"a\"}", "tru", "\"a", "1 2", "\"\\ud800\"", "-", "1.", "1e999", "nul", String(repeating: "[", count: 100_000)] {
            XCTAssertNil(JSONValue(parsing: bad), String(bad.prefix(20)))
        }
    }
}
