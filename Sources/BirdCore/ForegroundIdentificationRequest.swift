/// Coalesces launch requests until the app's visible scene is ready.
public struct ForegroundIdentificationRequest {
    public private(set) var isPending = false

    public init() {}

    public mutating func request(isBusy: Bool) {
        guard !isBusy else { return }
        isPending = true
    }

    public mutating func consume(isActive: Bool, isViewReady: Bool, isBusy: Bool) -> Bool {
        guard isPending, isActive, isViewReady else { return false }
        isPending = false
        return !isBusy
    }

    public mutating func cancel() {
        isPending = false
    }
}
