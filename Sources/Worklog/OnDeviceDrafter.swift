import Foundation
import WorklogCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Drafts customer notes with Apple's on-device model (Apple Intelligence). Runs entirely on this
/// Mac: no network, no key. Needs macOS 26 on Apple silicon with Apple Intelligence turned on;
/// elsewhere `status` says why and Suggest falls back to the rough local draft.
/// The framework is weakly linked (Package.swift), so Worklog still opens on macOS 14 and 15.
enum OnDeviceDrafter {
    enum Status: Equatable {
        case ready
        /// Plain-English reason it can't be used right now.
        case unavailable(String)
    }

    static var status: Status {
        #if canImport(FoundationModels)
        guard #available(macOS 26, *) else { return .unavailable("Needs macOS 26 or later.") }
        switch SystemLanguageModel.default.availability {
        case .available:
            return .ready
        case .unavailable(.deviceNotEligible):
            return .unavailable("This Mac can't run Apple Intelligence.")
        case .unavailable(.appleIntelligenceNotEnabled):
            return .unavailable("Turn on Apple Intelligence in System Settings to use it.")
        case .unavailable(.modelNotReady):
            return .unavailable("Apple Intelligence is still getting ready. Try again later.")
        case .unavailable:
            return .unavailable("Apple Intelligence isn't available right now.")
        }
        #else
        return .unavailable("This build of Worklog doesn't include Apple Intelligence.")
        #endif
    }

    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// The model's reply, not yet cleaned (see `NoteSuggester.cleanDraft`).
    static func draft(_ prompt: String) async throws -> String {
        #if canImport(FoundationModels)
        guard #available(macOS 26, *) else { throw Failure(message: "Needs macOS 26 or later.") }
        let session = LanguageModelSession(instructions: NoteSuggester.onDeviceInstructions)
        do {
            // Low temperature: a note should restate the evidence, not be creative.
            let reply = try await session.respond(to: prompt, options: GenerationOptions(temperature: 0.2))
            return reply.content
        } catch let error as LanguageModelSession.GenerationError {
            switch error {
            case .guardrailViolation, .refusal:
                throw Failure(message: "Apple Intelligence declined to draft this note.")
            case .exceededContextWindowSize:
                throw Failure(message: "There was too much detail for Apple Intelligence.")
            default:
                throw Failure(message: "Apple Intelligence couldn't draft this note.")
            }
        }
        #else
        throw Failure(message: "This build of Worklog doesn't include Apple Intelligence.")
        #endif
    }
}
