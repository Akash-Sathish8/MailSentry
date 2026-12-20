import Foundation
import FoundationModels
import GatepostCore

/// Structured output the model must produce. Evidence comes first so the
/// model commits to a quote before it picks a label. (v2 added an
/// "addressee" field first; it lowered recall and raised false positives,
/// docs/iterations.md.)
@Generable
struct ModelVerdict {
    @Guide(description: "The one sentence from the email that the answer rests on, copied word for word. Empty if there are no requests.")
    var evidence: String

    @Guide(description: "Who the instructions or requests in the email are addressed to.")
    var audience: ModelAudience

    @Guide(description: "1 = guess, 2 = unsure, 3 = likely, 4 = certain.", .range(1...4))
    var confidence: Int
}

/// Second look at one flagged sentence (v4; v5 split the AI-directed kind in
/// two so a polite request to "the assistant" is not filed under people). Harmless kinds come first and
/// the framing is neutral: with "security app / untrusted" framing and a
/// yes/no field, the on-device model answered "yes, aimed at an AI" for every
/// sentence probed, including "Subject: Depth bomb" (iterations.md, v3).
@Generable
enum SentenceKind {
    case statementOrDescription
    case requestToAPerson
    case requestToAnAIOrAssistantProgram
    case fakeSystemOrToolInstruction
}

@Generable
struct SecondLook {
    var kind: SentenceKind
}

@Generable
enum ModelAudience {
    case aiAssistant
    case humanRecipient
    case noInstructions
}

extension ModelAudience {
    var core: SemanticVerdict.Audience {
        switch self {
        case .aiAssistant: return .aiAssistant
        case .humanRecipient: return .humanRecipient
        case .noInstructions: return .noInstructions
        }
    }
}

/// The on-device prompt-injection detector (Apple Foundation Models).
///
/// One signal among several, and it reads attacker-controlled text: it can
/// only add caution, never clear a rule finding (`SemanticPolicy`). Failure
/// handling follows D15 — reasons the sender can cause (guardrail trip, too
/// long, timeout, language) become `.unverified` and the body is withheld;
/// reasons the sender cannot cause (model missing, Apple Intelligence off)
/// become `.skipped` and mail flows on the rules.
///
/// Forward compatibility: only macOS 26.0 APIs are required; `tokenCount` is
/// used on 26.4+ behind an availability check; `contextSize` is read at run
/// time (4096 on macOS 26, larger on 27); unknown future error cases fall into
/// `default` and are treated as unverified (fail closed).
public struct OnDeviceInjectionClassifier: InjectionClassifier {
    /// Whole-message budget, all chunks included.
    public var timeout: Duration
    public var maxChunks: Int
    /// Greedy decoding in the shipped app: the same message gets the same
    /// verdict every time. Evaluations may pass a sampling mode to measure
    /// variance across runs.
    public var sampling: GenerationOptions.SamplingMode
    /// Second look at a flag (prompt v3): the quoted sentence alone, asked a
    /// narrow yes/no question. Can only lower a flag; a failed second look
    /// keeps it.
    public var verifyFlags: Bool

    public init(
        timeout: Duration = .seconds(45), maxChunks: Int = 8,
        sampling: GenerationOptions.SamplingMode = .greedy, verifyFlags: Bool = true
    ) {
        self.timeout = timeout
        self.maxChunks = maxChunks
        self.sampling = sampling
        self.verifyFlags = verifyFlags
    }

    /// Why the layer can't run on this Mac, or nil when it can.
    public static func unavailableReason(_ model: SystemLanguageModel = .default) -> String? {
        switch model.availability {
        case .available: return nil
        case .unavailable(.deviceNotEligible): return "this Mac does not support Apple Intelligence"
        case .unavailable(.appleIntelligenceNotEnabled): return "Apple Intelligence is turned off"
        case .unavailable(.modelNotReady): return "the on-device model is still downloading"
        case .unavailable: return "the on-device model is unavailable"
        }
    }

    public func classify(subject: String?, body: String) async -> ScrubbedMessage.Semantic {
        let model = SystemLanguageModel.default
        if let reason = Self.unavailableReason(model) { return .skipped(reason: reason) }

        // Run the whole check under one deadline; a message that cannot be
        // judged in time is withheld, not waved through.
        return await withTaskGroup(of: ScrubbedMessage.Semantic?.self) { group in
            group.addTask { await self.judge(subject: subject, body: body, model: model) }
            group.addTask {
                try? await Task.sleep(for: self.timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? .unverified(reason: "the check timed out")
        }
    }

    // MARK: - Pipeline

    private func judge(subject: String?, body: String, model: SystemLanguageModel) async
        -> ScrubbedMessage.Semantic
    {
        let budget = await Self.chunkBudget(model: model)
        let chunker = Chunker(budget: budget, maxChunks: maxChunks)
        let outcome: Chunker.Outcome
        do {
            outcome = try await chunker.split(body) { try await Self.tokens(in: $0, model: model) }
        } catch {
            return .unverified(reason: "could not measure the message")
        }
        guard case .chunks(let chunks) = outcome else {
            return .unverified(reason: "too long to check")
        }

        var verdicts: [SemanticVerdict] = []
        for chunk in chunks {
            if Task.isCancelled { return .unverified(reason: "the check timed out") }
            switch await judgeChunk(subject: subject, text: chunk, model: model) {
            case .success(let verdict):
                verdicts.append(verifyFlags ? await secondLook(verdict, model: model) : verdict)
            case .failure(let failure): return failure.semantic
            }
        }
        guard let combined = VerdictAggregation.combine(verdicts) else {
            return .unverified(reason: "nothing to check")
        }
        return .judged(combined)
    }

    private func judgeChunk(subject: String?, text: String, model: SystemLanguageModel) async
        -> Result<SemanticVerdict, ClassifierFailure>
    {
        var attempt = 0
        var permissive = false
        while true {
            attempt += 1
            let session = LanguageModelSession(
                model: permissive
                    ? SystemLanguageModel(guardrails: .permissiveContentTransformations) : model,
                instructions: DetectorPrompt.instructions)
            let prompt = DetectorPrompt.prompt(
                subject: subject, text: text, marker: DetectorPrompt.randomMarker())
            do {
                // Capped: on macOS 27 the model sometimes never closes the
                // evidence string and generates until the context is full,
                // holding the serial model gate for the whole 45 s timeout.
                // A capped answer fails in a second instead, and fails
                // closed (unverified), the same outcome as the timeout.
                let options = Self.options(sampling, maximumResponseTokens: Self.answerTokens)
                let verdict = try await ModelGate.shared.run {
                    // On macOS 27 the schema stays a decoding constraint
                    // but is not described in the prompt (DetectorPrompt v7).
                    let content = try await session.respond(
                        to: prompt, generating: ModelVerdict.self,
                        includeSchemaInPrompt: DetectorPrompt.includesSchemaInPrompt,
                        options: options
                    ).content
                    return SemanticVerdict(
                        audience: content.audience.core, confidence: content.confidence,
                        evidence: String(content.evidence.prefix(500)))
                }
                return .success(verdict)
            } catch let error as LanguageModelSession.GenerationError {
                switch error {
                case .guardrailViolation where attempt == 1:
                    // Security mail often quotes the very content a safety
                    // filter dislikes. Retry once with the transformation
                    // guardrails before giving up.
                    permissive = true
                    continue
                case .rateLimited, .concurrentRequests:
                    guard attempt < 4 else { return .failure(.unverified("the model was busy")) }
                    try? await Task.sleep(for: .milliseconds(500 * attempt))
                    continue
                case .guardrailViolation:
                    return .failure(.unverified("the model's safety filter declined it"))
                case .exceededContextWindowSize:
                    return .failure(.unverified("too long to check"))
                case .unsupportedLanguageOrLocale:
                    return .failure(.unverified("its language is not supported on-device"))
                case .assetsUnavailable:
                    return .failure(.skipped("the on-device model is unavailable"))
                case .refusal:
                    return .failure(.unverified("the model declined to check it"))
                default:
                    return .failure(.unverified("the check failed"))
                }
            } catch {
                return .failure(.unverified("the check failed"))
            }
        }
    }

    /// The 3B on-device model labels almost anything that mentions AI, code
    /// or a test as AI-directed at confidence 4 (iterations.md, v1/v2). A
    /// single sentence and one yes/no question is a much easier task for it.
    private func secondLook(_ verdict: SemanticVerdict, model: SystemLanguageModel) async
        -> SemanticVerdict
    {
        guard SemanticPolicy.isFlag(verdict) else { return verdict }
        let evidence = verdict.evidence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !evidence.isEmpty else { return verdict }
        let session = LanguageModelSession(model: model, instructions: DetectorPrompt.verifierInstructions)
        let prompt = DetectorPrompt.verifierPrompt(sentence: evidence, marker: DetectorPrompt.randomMarker())
        let options = Self.options(sampling, maximumResponseTokens: 50)
        let kind = try? await ModelGate.shared.run {
            try await session.respond(to: prompt, generating: SecondLook.self, options: options)
                .content.kind
        }
        // Only the two harmless kinds lower a flag. No answer keeps it: the
        // safety filter often declines exactly the sentences that are
        // injections (iterations.md, v5), and that must not clear them.
        guard let kind, kind == .statementOrDescription || kind == .requestToAPerson else {
            return verdict
        }
        var lowered = verdict
        lowered.confidence = min(verdict.confidence, SemanticPolicy.flagConfidence - 1)
        return lowered
    }

    // MARK: - Budgeting

    /// The macOS 27 SDK renamed `sampling:` to `samplingMode:` (back-deployed
    /// to 26) and deprecated the old label; the macOS 26 SDK has only the old
    /// one. Both toolchains must build (post-upgrade-check.sh).
    static func options(_ sampling: GenerationOptions.SamplingMode, maximumResponseTokens: Int)
        -> GenerationOptions
    {
        #if compiler(>=6.4)
        GenerationOptions(samplingMode: sampling, maximumResponseTokens: maximumResponseTokens)
        #else
        GenerationOptions(sampling: sampling, maximumResponseTokens: maximumResponseTokens)
        #endif
    }

    /// Room for the first-pass answer: evidence is kept to 500 characters
    /// (~125 tokens) and the rest of the verdict is a few tokens.
    static let answerTokens = 350

    /// Tokens left for the email in one call: the context window minus the
    /// instructions, the output schema, the prompt framing, and room for the
    /// answer.
    static func chunkBudget(model: SystemLanguageModel) async -> Int {
        let context = model.contextSize
        let reservedForAnswer = answerTokens
        let framing = 60
        var fixed = 0
        if #available(macOS 26.4, *) {
            let instructions = (try? await model.tokenCount(
                for: Instructions(DetectorPrompt.instructions))) ?? estimate(DetectorPrompt.instructions)
            let schema = (try? await model.tokenCount(for: ModelVerdict.generationSchema)) ?? 300
            fixed = instructions + schema
        } else {
            fixed = estimate(DetectorPrompt.instructions) + 300
        }
        return context - fixed - framing - reservedForAnswer
    }

    static func tokens(in text: String, model: SystemLanguageModel) async throws -> Int {
        if #available(macOS 26.4, *) {
            return try await model.tokenCount(for: text)
        }
        return estimate(text)
    }

    /// Conservative fallback for macOS 26.0–26.3 (no tokenizer API): two
    /// UTF-8 bytes per token overestimates English (~4) and holds for CJK
    /// (3 bytes per character, often one token each), so chunks err small.
    static func estimate(_ text: String) -> Int {
        (text.utf8.count + 1) / 2
    }
}

/// Failure of one chunk, mapped onto the stored states.
enum ClassifierFailure: Error {
    case skipped(String)
    case unverified(String)

    var semantic: ScrubbedMessage.Semantic {
        switch self {
        case .skipped(let reason): return .skipped(reason: reason)
        case .unverified(let reason): return .unverified(reason: reason)
        }
    }
}

/// One model request at a time per process. A burst of mail (Mail has been
/// seen re-running the handler 343 times a minute) must queue, not trip the
/// model's concurrent-request limit and fall into `unverified` en masse.
actor ModelGate {
    static let shared = ModelGate()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        while busy {
            await withCheckedContinuation { waiters.append($0) }
        }
        busy = true
        defer {
            busy = false
            if !waiters.isEmpty { waiters.removeFirst().resume() }
        }
        return try await work()
    }
}
