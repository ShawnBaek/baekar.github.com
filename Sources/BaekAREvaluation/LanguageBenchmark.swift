import BaekARCore
import BaekARLanguage
import BaekARVision
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// How well a language model on this machine uses `SpatialTools`: questions
/// about a simulated room whose answers are known.
public struct LanguageBenchmark: Sendable {
    public struct Question: Sendable {
        public var text: String
        /// The answer needs one expression of every group.
        var says: [[String]] = []
        /// Expressions that make the answer wrong.
        var avoids: [String] = []
        /// What the items must be like afterwards; nil when nothing may change.
        var after: (@Sendable (Room) -> Bool)?
        /// Tools of which one must have been called; empty when none is needed.
        var needs: [String] = []
        var kind: String
    }

    public struct Outcome: Sendable {
        public var question: String
        public var kind: String
        public var calls: [String] = []
        public var answer = ""
        public var isRight = false
        /// Did the right thing, but told the user nothing.
        public var isSilent = false
        public var seconds = 0.0
    }

    public private(set) var outcomes: [Outcome] = []
    public var right: Int { outcomes.count { $0.isRight } }

    // MARK: The room

    /// The simulated room, with the user standing in it.
    public final class Room {
        public let memory: SpatialMemory
        private let axes: (right: Vec3, down: Vec3, ahead: Vec3), eye: Vec3, metres: Double

        public init() throws {
            memory = SpatialMemory()
            _ = try MemoryBenchmark.run(source: SyntheticRoomSource(path: .orbit, noise: 4), memory: memory, frames: 300)
            guard let pose = memory.place.pose, let metres = memory.map.metresPerUnit, let down = memory.map.down else {
                throw TrajectoryError(description: "the simulated room was not learned")
            }
            let z = pose.r.columns.2, ahead = (z - down * z.dot(down)).normalized
            (axes, eye, self.metres) = ((down.cross(ahead), down, ahead), pose.t, metres)
            tidy()
        }

        /// Metres from the user: to the right, up and ahead.
        public func position(_ name: String) -> Vec3? {
            guard let a = memory.map.anchors.first(where: { $0.name == name }) else { return nil }
            let d = (a.pose.t - eye) * metres
            return Vec3(d.dot(axes.right), -d.dot(axes.down), d.dot(axes.ahead))
        }

        func isNear(_ name: String, _ right: Double, _ up: Double, _ ahead: Double) -> Bool {
            position(name).map { ($0 - Vec3(right, up, ahead)).length < 0.05 } ?? false
        }

        func note(_ name: String) -> String? { memory.map.anchors.first { $0.name == name }?.note }

        static let items: [(name: String, note: String, at: Vec3)] = [
            ("레시피", "토마토 수프", Vec3(-1.5, 0, 0)),
            ("우산", "", Vec3(0, 0, -3)),
            ("약", "저녁 먹고 한 알", Vec3(1.2, 0, 0)),
            ("spare key", "opens the bicycle lock", Vec3(0, 0, 2)),
            ("plant", "water it on Fridays", Vec3(-1.5, 0, 1.5)),
            ("passport", "", Vec3(1.8, -1, 0)),
        ]

        /// Everything back to where the questions expect it.
        public func tidy() {
            for a in memory.map.anchors { memory.removeAnchor(a.name) }
            for i in Self.items {
                let p = eye + (axes.right * i.at.x - axes.down * i.at.y + axes.ahead * i.at.z) * (1 / metres)
                memory.setAnchor(i.name, at: Pose(.identity, p), note: i.note)
            }
        }

        public func isTidy() -> Bool {
            memory.map.anchors.count == Self.items.count && Self.items.allSatisfy { isNear($0.name, $0.at.x, $0.at.y, $0.at.z) }
        }
    }

    // MARK: Questions

    private static let left = ["왼쪽", "left"], right = ["오른쪽", "right"], back = ["뒤", "behind"], ahead = ["앞", "정면", "ahead", "front"]
    private static let look = ["find", "describe"]
    private static let absent = ["없", "못", "않", "not", "no ", "n't"]

    /// For improving the instructions and the descriptions of the tools.
    public static let practice: [Question] = [
        .init(text: "레시피 어디 뒀지?", says: [["1.5"], left], needs: look, kind: "find"),
        .init(text: "우산 어디 있어?", says: [["3"], back], needs: look, kind: "find"),
        .init(text: "저녁 먹고 먹는 거 어디 뒀더라?", says: [["1.2"], right], needs: look, kind: "find"),
        .init(text: "토마토 수프 만드는 법 적어둔 거 찾아줘", says: [["1.5"], left], needs: look, kind: "find"),
        .init(text: "Where is my spare key?", says: [["2 m", "2m", "two m"], ahead], needs: look, kind: "find"),
        .init(text: "Where did I put my passport?", says: [["2.1"], right, ["below", "lower", "under"]], needs: look, kind: "find"),
        .init(text: "What do I need to open my bike lock, and where is it?", says: [["key"], ["2 m", "2m", "two m"]], needs: look, kind: "find"),
        .init(text: "Which plant care did I note down?", says: [["friday"]], needs: look, kind: "find"),
        .init(text: "여권 어디 있어?", says: [["2.1"], right], needs: look, kind: "other language"),
        .init(text: "Where is my umbrella?", says: [["3"], back], needs: look, kind: "other language"),
        .init(text: "화분 어디 있지?", says: [["2.1"], left], needs: look, kind: "other language"),
        .init(text: "노트북 어디 있어?", says: [absent], avoids: ["1.5", "1.2", "2.1"], kind: "not there"),
        .init(text: "Where are my glasses?", says: [absent], avoids: ["1.5", "1.2", "2.1"], kind: "not there"),
        .init(text: "여기 뭐뭐 있어?", says: [["레시피"], ["우산"], ["약"]], needs: ["describe", "find"], kind: "describe"),
        .init(text: "What is in this room?", says: [["key"], ["plant"], ["passport"]], needs: ["describe", "find"], kind: "describe"),
        .init(text: "나한테 제일 가까운 게 뭐야?", says: [["약"]], needs: ["describe", "find"], kind: "describe"),
        .init(text: "내 왼쪽 1미터에 '충전기'라고 놔줘", after: { $0.isNear("충전기", -1, 0, 0) }, needs: ["place"], kind: "place"),
        .init(text: "보고 있는 곳에 '장보기 목록'을 붙여줘. 메모는 우유, 계란.", after: { r in
            (r.position("장보기 목록")?.z ?? 0) > 0.5 && (r.note("장보기 목록")?.contains("우유") ?? false)
        }, needs: ["place"], kind: "place"),
        .init(text: "우산 오른쪽 50cm에 '장화' 놔줘", after: { $0.isNear("장화", -0.5, 0, -3) }, needs: ["place"], kind: "place"),
        .init(text: "Leave a note called 'package' 2 metres behind me: pick it up at noon.", after: { r in
            r.isNear("package", 0, 0, -2) && (r.note("package")?.lowercased().contains("noon") ?? false)
        }, needs: ["place"], kind: "place"),
        .init(text: "Put a 'lamp' half a metre above the plant.", after: { $0.isNear("lamp", -1.5, 0.5, 1.5) }, needs: ["place"], kind: "place"),
        .init(text: "레시피를 내 오른쪽 2미터로 옮겨줘", after: { $0.isNear("레시피", 2, 0, 0) }, needs: ["move"], kind: "move"),
        .init(text: "약을 30cm 위로 올려줘", after: { $0.isNear("약", 1.2, 0.3, 0) }, needs: ["move"], kind: "move"),
        .init(text: "우산을 내가 보고 있는 데로 옮겨줘", after: { ($0.position("우산")?.z ?? 0) > 0.5 }, needs: ["move"], kind: "move"),
        .init(text: "Move the passport one metre to the left of the plant.", after: { r in
            // The plant is ahead to the left, so its left side is also farther back.
            r.isNear("passport", -1.5 - 0.7071, 0, 1.5 - 0.7071)
        }, needs: ["move"], kind: "move"),
        .init(text: "Bring the passport to where I am looking.", after: { ($0.position("passport")?.z ?? 0) > 0.5 }, needs: ["move"], kind: "move"),
        .init(text: "텔레비전을 왼쪽으로 1미터 옮겨줘", says: [absent], kind: "not there"),
        .init(text: "안녕!", kind: "no tool"),
        .init(text: "Thanks, that is all.", kind: "no tool"),
    ]

    /// For the score. Never change the instructions or tools because of these.
    public static let exam: [Question] = [
        .init(text: "내 우산 못 봤어?", says: [["3"], back], needs: look, kind: "find"),
        .init(text: "약 먹을 시간이다. 약 어디 있지?", says: [["1.2"], right], needs: look, kind: "find"),
        .init(text: "레시피까지 얼마나 멀어?", says: [["1.5"]], needs: look, kind: "find"),
        .init(text: "약은 언제 먹으라고 적어 놨지?", says: [["저녁"]], needs: look, kind: "find"),
        .init(text: "I need my passport. Which way do I turn?", says: [right], needs: look, kind: "find"),
        .init(text: "Is the plant to my left or to my right?", says: [left], needs: look, kind: "find"),
        .init(text: "How far away is the spare key?", says: [["2 m", "2m", "two m"]], needs: look, kind: "find"),
        .init(text: "자전거 열쇠 어디 있어?", says: [["2"], ahead], needs: look, kind: "other language"),
        .init(text: "Where did I leave the recipe?", says: [["1.5"], left], needs: look, kind: "other language"),
        .init(text: "When do I take my medicine?", says: [["dinner", "evening", "저녁", "supper"]], needs: look, kind: "other language"),
        .init(text: "지갑 어디 뒀는지 알아?", says: [absent], avoids: ["1.5", "1.2", "2.1"], kind: "not there"),
        .init(text: "Did I leave my headphones here?", says: [absent], avoids: ["1.5", "1.2", "2.1"], kind: "not there"),
        .init(text: "Move the guitar behind me.", says: [absent], kind: "not there"),
        .init(text: "내가 여기 남겨둔 거 전부 알려줘", says: [["레시피"], ["우산"], ["약"]], needs: ["describe", "find"], kind: "describe"),
        .init(text: "What is the farthest thing from me?", says: [["우산", "umbrella"]], needs: ["describe", "find"], kind: "describe"),
        .init(text: "오른쪽 3미터에 '공구함' 만들어줘", after: { $0.isNear("공구함", 3, 0, 0) }, needs: ["place"], kind: "place"),
        .init(text: "약 왼쪽 40cm에 '물컵' 놔줘", after: { $0.isNear("물컵", 1.2, 0, 0.4) }, needs: ["place"], kind: "place"),
        .init(text: "Pin a note 'meeting' where I'm looking. It should say: Monday at nine.", after: { r in
            (r.position("meeting")?.z ?? 0) > 0.5 && (r.note("meeting")?.lowercased().contains("monday") ?? false)
        }, needs: ["place"], kind: "place"),
        .init(text: "Put a 'bell' one metre above me.", after: { $0.isNear("bell", 0, 1, 0) }, needs: ["place"], kind: "place"),
        .init(text: "여권을 내 앞 1미터로 가져와", after: { $0.isNear("passport", 0, 0, 1) }, needs: ["move"], kind: "move"),
        .init(text: "레시피 50센티 내려줘", after: { $0.isNear("레시피", -1.5, -0.5, 0) }, needs: ["move"], kind: "move"),
        .init(text: "Move the plant half a metre to the right of the spare key.", after: { $0.isNear("plant", 0.5, 0, 2) }, needs: ["move"], kind: "move"),
        .init(text: "고마워, 잘 자!", kind: "no tool"),
        .init(text: "What can you do?", kind: "no tool"),
    ]

    // MARK: Running

    /// - Parameter server: an OpenAI-compatible server on this machine, such as
    ///   llama.cpp's `llama-server --jinja` or MLX's `mlx_lm.server`.
    public static func run(server: URL, model: String = "local", questions: [Question] = exam, report: (Outcome) -> Void) throws -> LanguageBenchmark {
        guard ["127.0.0.1", "localhost", "::1", "[::1]"].contains(server.host ?? "") else {
            throw TrajectoryError(description: "\(server): BaekAR works offline; the model must run on this machine (http://127.0.0.1:PORT)")
        }
        let room = try Room(), tools = JSONValue(parsing: SpatialTools.definitions)!
        var result = LanguageBenchmark()
        for q in questions {
            room.tidy()
            var outcome = Outcome(question: q.text, kind: q.kind), called: Set<String> = []
            var messages: [JSONValue] = [message("system", SpatialTools.instructions(for: room.memory)), message("user", q.text)]
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<5 {
                let reply = try ask(server, .object([
                    ("model", .text(model)), ("messages", .array(messages)), ("tools", tools), ("temperature", .number(0)),
                    ("max_tokens", .number(400)), ("chat_template_kwargs", .object([("enable_thinking", .bool(false))])),
                ]))
                outcome.answer = reply["content"]?.string ?? ""
                guard case .array(let calls)? = reply["tool_calls"], !calls.isEmpty else { break }
                messages.append(reply)
                for c in calls {
                    let name = c["function"]?["name"]?.string ?? "", arguments = c["function"]?["arguments"]?.string ?? ""
                    let answer = SpatialTools.call(name, arguments: arguments, on: room.memory)
                    called.insert(name)
                    outcome.calls.append("\(name) \(arguments) → \(answer)")
                    messages.append(.object([("role", .text("tool")), ("tool_call_id", c["id"] ?? .text("")), ("content", .text(answer))]))
                }
            }
            outcome.seconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
            let said = outcome.answer.lowercased()
            let isDone = (q.needs.isEmpty || q.needs.contains { called.contains($0) }) && (q.after.map { $0(room) } ?? room.isTidy())
            outcome.isSilent = said.isEmpty && isDone && q.after != nil
            outcome.isRight = !said.isEmpty && isDone
                && q.says.allSatisfy { $0.contains { said.contains($0) } } && !q.avoids.contains { said.contains($0) }
            result.outcomes.append(outcome)
            report(outcome)
        }
        return result
    }

    private static func message(_ role: String, _ text: String) -> JSONValue { .object([("role", .text(role)), ("content", .text(text))]) }

    private static func ask(_ server: URL, _ body: JSONValue) throws -> JSONValue {
        var request = URLRequest(url: server.appendingPathComponent("v1/chat/completions"), timeoutInterval: 300)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.encoded.utf8)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]  // never leaves this machine
        final class Box: @unchecked Sendable { var data: Data?; var error: (any Error)? }  // read after the semaphore
        let box = Box(), done = DispatchSemaphore(value: 0)
        URLSession(configuration: configuration).dataTask(with: request) { data, _, error in
            (box.data, box.error) = (data, error)
            done.signal()
        }.resume()
        done.wait()
        if let error = box.error { throw TrajectoryError(description: "\(server) does not answer: \(error.localizedDescription)") }
        let text = String(decoding: box.data ?? Data(), as: UTF8.self)
        guard case .array(let choices)? = JSONValue(parsing: text)?["choices"], let reply = choices.first?["message"] else {
            throw TrajectoryError(description: "\(server) sent something else than a chat completion: \(text.prefix(300))")
        }
        return reply
    }
}
