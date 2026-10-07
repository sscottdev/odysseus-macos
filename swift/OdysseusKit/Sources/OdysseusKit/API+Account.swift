import Foundation

// Self-service sign-up (routes/auth_routes.py:145) and the Bitwarden/Vaultwarden password
// vault the agent reads through the `bw` CLI (routes/vault/vault_routes.py).

/// GET /api/vault/config.
public struct VaultConfig: Decodable, Sendable, Equatable {
    public var serverUrl: String?
    public var email: String?
    public var unlocked: Bool?
    public var unlockedAt: String?
    public var bwInstalled: Bool?

    public init(serverUrl: String? = nil, email: String? = nil, unlocked: Bool? = nil,
                unlockedAt: String? = nil, bwInstalled: Bool? = nil) {
        (self.serverUrl, self.email, self.unlocked, self.unlockedAt, self.bwInstalled) =
            (serverUrl, email, unlocked, unlockedAt, bwInstalled)
    }
}

/// Vault actions answer 200 with `{ok:false, error}` when `bw` fails.
public struct VaultReply: Decodable, Sendable {
    public var ok: Bool?
    public var error: String?
    public var message: String?
    public var already: Bool?
}

extension OdysseusClient {
    /// POST /api/auth/signup (JSON). Creates a non-admin account; does not sign in.
    public func signup(username: String, password: String) async throws {
        let _: Ignored = try await sendJSON("api/auth/signup", body: ["username": username, "password": password])
    }

    public func vaultConfig() async throws -> VaultConfig { try await getJSON("api/vault/config") }

    public func saveVaultConfig(serverURL: String, email: String) async throws -> VaultReply {
        try await sendJSON("api/vault/config", body: ["server_url": serverURL, "email": email])
    }

    public func vaultLogin(email: String, masterPassword: String) async throws -> VaultReply {
        try await sendJSON("api/vault/login", body: ["email": email, "master_password": masterPassword])
    }

    public func vaultUnlock(masterPassword: String) async throws -> VaultReply {
        try await sendJSON("api/vault/unlock", body: ["master_password": masterPassword])
    }

    public func vaultLock() async throws -> VaultReply { try await sendJSON("api/vault/lock", body: [String: String]()) }

    public func vaultLogout() async throws -> VaultReply { try await sendJSON("api/vault/logout", body: [String: String]()) }
}
