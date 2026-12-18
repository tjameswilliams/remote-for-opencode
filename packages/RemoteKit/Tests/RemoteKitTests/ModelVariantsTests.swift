import Foundation
import Testing

@testable import RemoteKit

/// A model's variants (OpenCode's name for reasoning effort levels) as
/// they cross the wire and reach a menu.
@Suite("Model variants")
struct ModelVariantsTests {
    @Test("Known effort levels sort lowest first, whatever order they arrive in")
    func ordering() {
        // OpenCode 1.x lists variants as the keys of an object, so the
        // order they reach the adapter in means nothing.
        let shuffled = ["max", "low", "xhigh", "none", "high", "minimal", "medium"]
        #expect(AgentModel.ordered(variants: shuffled)
            == ["none", "minimal", "low", "medium", "high", "xhigh", "max"])
    }

    @Test("Variants the user defined come after the known levels, by name")
    func customVariants() {
        #expect(AgentModel.ordered(variants: ["thinking", "high", "fast", "low"])
            == ["low", "high", "fast", "thinking"])
    }

    @Test("The default is not a level: the menu offers it separately")
    func defaultIsNotListed() {
        #expect(AgentModel.ordered(variants: ["default", "high"]) == ["high"])
    }

    @Test("Variant ids read as words")
    func names() {
        #expect(AgentModel.variantName("high") == "High")
        #expect(AgentModel.variantName("xhigh") == "Extra High")
        #expect(AgentModel.variantName("deep-think") == "Deep Think")
        #expect(AgentModel.variantName("very_fast") == "Very Fast")
    }

    @Test("A catalogue from a Mac that predates variants still decodes")
    func decodesWithoutVariants() throws {
        let old = #"{"providerID":"anthropic","modelID":"claude-opus-5","name":"Claude Opus 5","provider":"Anthropic","reasoning":true}"#
        let model = try JSONDecoder().decode(AgentModel.self, from: Data(old.utf8))
        #expect(model.variants == nil)
    }

    @Test("Variants and the chosen one survive the wire")
    func roundTrip() throws {
        let model = AgentModel(
            providerID: "anthropic", modelID: "claude-opus-5", name: "Claude Opus 5",
            provider: "Anthropic", variants: ["low", "high"]
        )
        let decoded = try JSONDecoder().decode(
            AgentModel.self, from: JSONEncoder().encode(model)
        )
        #expect(decoded.variants == ["low", "high"])

        var request = Wire.Request(kind: "prompt")
        request.variant = "high"
        let sent = try JSONDecoder().decode(
            Wire.Request.self, from: JSONEncoder().encode(request)
        )
        #expect(sent.variant == "high")

        let usage = TurnUsage(input: 10, model: "anthropic/claude-opus-5", variant: "high")
        let reported = try JSONDecoder().decode(
            TurnUsage.self, from: JSONEncoder().encode(usage)
        )
        #expect(reported.variant == "high")
    }
}
