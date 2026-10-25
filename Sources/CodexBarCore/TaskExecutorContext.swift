import Foundation

/// Unstructured tasks do not inherit executor preferences. Keep an explicit context for bridges
/// whose child tasks must remain off the cooperative pool, without changing unrelated callers.
@available(macOS 15.0, *)
enum TaskExecutorPreference {
    @TaskLocal static var current: (any TaskExecutor)?
}

/// QuickJS host-path code must use these helpers when spawning unstructured child work.
/// Structured `async let` and task-group children inherit the preference; plain `Task {}` does not.
enum TaskExecutorContext {
    static func task<Value: Sendable>(
        _ operation: @escaping @Sendable () async -> Value) -> Task<Value, Never>
    {
        if #available(macOS 15.0, *) {
            return Task(executorPreference: TaskExecutorPreference.current, operation: operation)
        }
        return Task(operation: operation)
    }

    static func throwingTask<Value: Sendable>(
        _ operation: @escaping @Sendable () async throws -> Value) -> Task<Value, Error>
    {
        if #available(macOS 15.0, *) {
            return Task(executorPreference: TaskExecutorPreference.current, operation: operation)
        }
        return Task(operation: operation)
    }
}
