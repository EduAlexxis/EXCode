/// Git wants a name and an address in each commit. A GitHub account gives both, and a name typed in Settings goes first.
enum GitIdentity {
    static let nameKey = "gitName"

    /// Empty when there is nothing to go by, and the name has to be asked for.
    @MainActor static func name(typed: String, account: GitHub.User? = GitHub.shared.user) -> String {
        let typed = typed.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty { return typed }
        return account.map { $0.name.flatMap { $0.isEmpty ? nil : $0 } ?? $0.login } ?? ""
    }

    /// GitHub finds whose commit it is by the address. Its own private one for the account signed in shows the profile
    /// without giving away a real address. Without an account, one that only stands in.
    @MainActor static func address(for name: String, account: GitHub.User? = GitHub.shared.user) -> String {
        if let account, let id = account.id { return "\(id)+\(account.login)@users.noreply.github.com" }
        let user = name.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return "\(user.isEmpty ? "excode" : user)@localhost"
    }
}
