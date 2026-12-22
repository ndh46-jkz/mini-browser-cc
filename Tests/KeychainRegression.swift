import Security

@main
struct KeychainRegression {
    static func main() {
        precondition(KeychainStore.updateOrAdd(update: { errSecSuccess }, add: { fatalError("Unexpected insert") }) == errSecSuccess)
        precondition(KeychainStore.updateOrAdd(update: { errSecInteractionNotAllowed }, add: { fatalError("Unexpected insert") }) == errSecInteractionNotAllowed)
        precondition(KeychainStore.updateOrAdd(update: { errSecItemNotFound }, add: { errSecSuccess }) == errSecSuccess)
        precondition(KeychainStore.updateOrAdd(update: { errSecItemNotFound }, add: { errSecNotAvailable }) == errSecNotAvailable)
        var updates = 0
        let raced = KeychainStore.updateOrAdd {
            updates += 1
            return updates == 1 ? errSecItemNotFound : errSecSuccess
        } add: {
            errSecDuplicateItem
        }
        precondition(raced == errSecSuccess && updates == 2)
        precondition(KeychainStore.shared.saveKey(" \n", for: .openrouter) == errSecParam)
    }
}
