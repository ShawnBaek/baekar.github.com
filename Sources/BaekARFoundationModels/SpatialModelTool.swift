// BaekARLanguage's tools for the language model that is part of iOS and macOS 26.

#if canImport(FoundationModels)
import BaekARLanguage
import FoundationModels

/// One tool of `SpatialTools`, for a `LanguageModelSession`.
///
///     let tools = try SpatialModelTool.all { name, arguments in
///         await tracking.run { SpatialTools.call(name, arguments: arguments, on: $0) }  // your actor
///     }
///     let instructions = await tracking.run { SpatialTools.instructions(for: $0) }
///     let session = LanguageModelSession(tools: tools, instructions: instructions)
///     let answer = try await session.respond(to: "Where did I leave the recipe?")
@available(iOS 26.0, macOS 26.0, *)
public struct SpatialModelTool: Tool {
    public typealias Arguments = GeneratedContent
    public typealias Output = String

    public let name: String
    public let description: String
    public let parameters: GenerationSchema
    private let perform: @Sendable (String, String) async -> String

    /// - Parameter perform: gets the name of the tool and its arguments as JSON.
    ///   It must run `SpatialTools.call` where the memory is updated.
    public static func all(_ perform: @escaping @Sendable (_ name: String, _ arguments: String) async -> String) throws -> [SpatialModelTool] {
        try SpatialTools.all.map { tool in
            let properties = tool.parameters.map { p in
                let schema: DynamicGenerationSchema = switch p.kind {
                case .text: DynamicGenerationSchema(type: String.self)
                case .number: DynamicGenerationSchema(type: Double.self)
                case .choice(let values): DynamicGenerationSchema(name: tool.name + "_" + p.name, anyOf: values)
                }
                return DynamicGenerationSchema.Property(name: p.name, description: p.description, schema: schema, isOptional: !p.isRequired)
            }
            let root = DynamicGenerationSchema(name: tool.name, properties: properties)
            return SpatialModelTool(name: tool.name, description: tool.description,
                                    parameters: try GenerationSchema(root: root, dependencies: []), perform: perform)
        }
    }

    public func call(arguments: GeneratedContent) async throws -> String { await perform(name, arguments.jsonString) }
}
#endif
