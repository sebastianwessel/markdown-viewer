#if !APP_STORE
    import Foundation

    /// A snapshot belongs to one request. The runner must never consult mutable
    /// settings after the reader has approved sending a prompt.
    struct AssistantModelOptions: Equatable, Sendable {
        var model: String? = nil
        var effort: String? = nil

        static func suggestedModels(for provider: AssistantProvider) -> [String] {
            switch provider {
            case .codex: return ["gpt-6.2-sol", "gpt-6.3-astra", "gpt-6.1-terra", "gpt-6-luna"]
            case .claude: return ["sonnet", "opus", "haiku"]
            // Console assigns each model to one API family. This adapter
            // implements Chat Completions only (opencode.ai/docs/console/models/).
            case .opencode: return ["glm-5.3-flash", "glm-5.3", "kimi-k3", "minimax-m3"]
            }
        }

        static func efforts(for provider: AssistantProvider) -> [String] {
            if provider == .opencode { return [] }
            let levels = ["low", "medium", "high", "xhigh"]
            return provider == .claude ? levels + ["max"] : levels
        }

        /// Accept vendor model IDs, never paths, command options, a fallback
        /// list or a configuration expression. Availability is account-specific.
        func isValid(for provider: AssistantProvider) -> Bool {
            if let effort, !Self.efforts(for: provider).contains(effort) { return false }
            guard let model else { return provider != .opencode }
            guard model.utf8.count <= 96 else { return false }
            let pattern: String
            switch provider {
            case .opencode: return Self.suggestedModels(for: .opencode).contains(model)
            case .codex: pattern = #"\A(?:gpt-[a-z0-9]+|codex-[a-z0-9]+|o[0-9]+)(?:[.-][a-z0-9]+)*\z"#
            case .claude: pattern = #"\A(?:sonnet|opus|haiku|fable|claude-[a-z0-9]+(?:[.-][a-z0-9]+)*)\z"#
            }
            return model.range(of: pattern, options: .regularExpression) != nil
        }

        static func load(for provider: AssistantProvider, defaults: UserDefaults = .standard) -> Self {
            let key = "AssistantModelOptions." + provider.rawValue
            guard let stored = defaults.object(forKey: key) else { return Self() }
            // Never silently send with another model when a preference is malformed.
            guard let values = stored as? [String: String], !values.isEmpty,
                values.keys.allSatisfy({ $0 == "model" || $0 == "effort" })
            else { return Self(model: "") }
            let result = Self(model: values["model"], effort: values["effort"])
            return result.isValid(for: provider) ? result : Self(model: "")
        }

        @discardableResult
        func save(for provider: AssistantProvider, defaults: UserDefaults = .standard) -> Bool {
            guard isValid(for: provider) else { return false }
            let key = "AssistantModelOptions." + provider.rawValue
            var values = [String: String]()
            values["model"] = model
            values["effort"] = effort
            if values.isEmpty {
                defaults.removeObject(forKey: key)
            } else {
                defaults.set(values, forKey: key)
            }
            return true
        }
    }
#endif
