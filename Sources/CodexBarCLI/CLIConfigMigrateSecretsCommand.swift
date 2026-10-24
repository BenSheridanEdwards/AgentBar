import CodexBarCore
import Commander
import Foundation

extension CodexBarCLI {
    static func configMigrateSecretsCommandDescriptor() -> CommandDescriptor {
        CommandDescriptor(
            name: "migrate-secrets",
            abstract: "Plan config secret migration to the Keychain; use --apply to migrate",
            discussion: nil,
            signature: CommandSignature.describe(ConfigMigrateSecretsOptions()).flattened())
    }

    static func runConfigMigrateSecrets(_ values: ParsedValues) {
        let output = CLIOutputPreferences.from(values: values)
        do {
            let result = try self.executeConfigMigrateSecrets(values: values, store: CodexBarConfigStore())
            print(result.output)
            Self.exit(code: result.exitCode, output: output, kind: .config)
        } catch is CLIArgumentError {
            Self.exit(
                code: .usage,
                message: "Invalid arguments. Use agentbar config migrate-secrets [--apply] [--json].",
                output: output,
                kind: .args)
        } catch {
            Self.exit(
                code: .failure,
                message: "Agent Bar could not migrate config secrets.",
                output: output,
                kind: .config)
        }
    }

    static func executeConfigMigrateSecrets(
        values: ParsedValues,
        store: CodexBarConfigStore) throws -> ConfigMigrateSecretsResponse
    {
        guard values.positional.isEmpty else { throw CLIArgumentError("Unexpected argument.") }
        if let format = values.options["format"]?.last, OutputFormat(argument: format) == nil {
            throw CLIArgumentError("Unsupported output format.")
        }
        let output = CLIOutputPreferences.from(values: values)
        if values.flags.contains("apply") {
            let report = try store.migrateSecrets()
            let text = report.failed.isEmpty
                ? "Agent Bar migrated \(report.moved.count) config secret(s) to the Keychain."
                : "Agent Bar kept the config file unchanged; \(report.failed.count) secret migration(s) failed."
            return try ConfigMigrateSecretsResponse(
                output: self.configSecretMigrationOutput(report, preferences: output, text: text),
                exitCode: report.failed.isEmpty ? .success : .failure)
        }
        let plan = try store.migrationPlan()
        let text = (["Agent Bar secret migration plan (dry run; use --apply to migrate):"]
            + plan.map(\.path)).joined(separator: "\n")
        return try ConfigMigrateSecretsResponse(
            output: self.configSecretMigrationOutput(plan, preferences: output, text: text),
            exitCode: .success)
    }

    private static func configSecretMigrationOutput(
        _ value: some Encodable,
        preferences: CLIOutputPreferences,
        text: String) throws -> String
    {
        guard preferences.usesJSONOutput else { return text }
        let encoder = JSONEncoder()
        encoder.outputFormatting = preferences.pretty ? [.sortedKeys, .prettyPrinted] : [.sortedKeys]
        guard let json = try String(bytes: encoder.encode(value), encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return json
    }
}

struct ConfigMigrateSecretsOptions: CommanderParsable {
    @OptionGroup var common: CLICommonOptions
    @Flag(name: .long("apply"), help: "Migrate Agent Bar config secrets after verifying Keychain writes")
    var apply: Bool = false
}

struct ConfigMigrateSecretsResponse {
    let output: String
    let exitCode: ExitCode
}
