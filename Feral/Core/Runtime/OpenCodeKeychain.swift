import FeralSharedCore
import Foundation

/// OpenCode Go 凭据在钥匙串里的存取，沿用原 service/account 保证老安装已存 Key 可读。
enum OpenCodeKeychain {
    static let service = "com.fi2zz.feral.opencode-go"
    static let account = "OPENCODE_API_KEY"

    static func savedKey() -> String? {
        guard let key = try? KeychainStore.read(service: service, account: account),
              !key.isEmpty else { return nil }
        return key
    }

    static func saveKey(_ key: String) throws {
        try KeychainStore.write(
            key.trimmingCharacters(in: .whitespacesAndNewlines),
            service: service,
            account: account
        )
    }

    static func clearKey() throws {
        try KeychainStore.delete(service: service, account: account)
    }
}
