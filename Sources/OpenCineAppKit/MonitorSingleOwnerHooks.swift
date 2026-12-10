/// The synchronous `on…` hooks a monitor model offers its composing app have one owner each: the
/// app assigns a hook once, when it builds the model. A second assignment traps instead of
/// silently replacing the first subscriber; a second observer goes through the owner's closure.
/// Kotlin mirror: `MonitorSingleOwnerHooks` in `:appkit`.
struct MonitorSingleOwnerHooks {
    private var claimed: Set<String> = []

    mutating func claim(_ hook: String) {
        precondition(
            claimed.insert(hook).inserted,
            "\(hook) already has its owner. Assign it once; call further observers from that closure.")
    }
}
