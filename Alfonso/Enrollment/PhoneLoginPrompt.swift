/// Runs a provider prompt in the presenting scene. The caller owns the task,
/// and cancelling it must not deliver a proof to a later sign-in attempt.
@MainActor
protocol PhoneLoginPrompt<Input, Output> {
    associatedtype Input
    associatedtype Output

    func run(_ input: Input) async throws -> Output
}

@MainActor
struct ClosurePhoneLoginPrompt<Input, Output>: PhoneLoginPrompt {
    private let operation: @MainActor (Input) async throws -> Output

    init(_ operation: @escaping @MainActor (Input) async throws -> Output) {
        self.operation = operation
    }

    func run(_ input: Input) async throws -> Output {
        try Task.checkCancellation()
        let output = try await operation(input)
        try Task.checkCancellation()
        return output
    }
}
