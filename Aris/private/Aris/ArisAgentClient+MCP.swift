//
//  ArisAgentClient+MCP.swift
//  Aris
//
//  설정 › 연결된 서비스 through aris-agent (POST /mcp, ArisMCPRoutes): the Composio key and the user's own MCP servers. The
//  agent keeps the list and puts every key and token in the Keychain itself; a secret goes over once, here, and never
//  comes back (only whether one is saved). Sent with this app's pid and start time: the agent answers only the Aris app
//  itself (ArisPeer).
//

import Foundation

/// A remote server's sign-in as the agent says it (ArisMCPAuthStatus): never a token.
struct ArisMCPAuth: Equatable {
    enum State: String { case signedOut, signingIn, signedIn, expired, needsClientID, error }
    let state: State
    let message: String?
    /// What to register with the service for the user's own client.
    let redirectURI: String?
    /// The sign-in page while Aris waits for the browser (https only), for 링크 복사 and 브라우저 다시 열기.
    let page: URL?

    init(state: State, message: String? = nil, redirectURI: String? = nil, page: URL? = nil) {
        self.state = state
        self.message = message
        self.redirectURI = redirectURI
        self.page = page
    }

    init?(_ object: Any?) {
        guard let object = object as? [String: Any], let raw = object["state"] as? String, let state = State(rawValue: raw) else { return nil }
        self.state = state
        message = object["message"] as? String
        redirectURI = object["redirectURI"] as? String
        page = (object["page"] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }
    }
}

/// One service row as the agent describes it (never a secret).
struct ArisMCPServiceRow: Identifiable, Equatable {
    struct Tool: Equatable {
        let name: String
        /// The server's own title for it (MCP `title` or `annotations.title`), when it gave one.
        var title: String?
        /// "read", "write" or "unknown" (ArisMCPKind).
        let kind: String
    }

    let id: String
    let name: String
    let transport: String
    /// The URL's host or the command line, to show.
    let target: String
    /// What 바꾸기 starts from: the URL or the command line in full.
    let edit: String
    let secretName: String?
    let enabled: Bool
    let hasSecret: Bool
    let composio: Bool
    /// What the last connection listed; nil before any.
    let tools: [Tool]?
    let error: String?
    /// A remote server that signs in with OAuth: where its sign-in is (nil: a server that doesn't).
    var auth: ArisMCPAuth?

    init?(_ object: [String: Any]) {
        guard let id = object["id"] as? String, let name = object["name"] as? String else { return nil }
        self.id = id
        self.name = name
        transport = object["transport"] as? String ?? "http"
        target = object["target"] as? String ?? ""
        edit = object["edit"] as? String ?? ""
        secretName = object["secretName"] as? String
        enabled = object["enabled"] as? Bool ?? false
        hasSecret = object["hasSecret"] as? Bool ?? false
        composio = object["composio"] as? Bool ?? false
        tools = (object["tools"] as? [[String: Any]]).map { list in
            list.compactMap { tool in (tool["name"] as? String).map { Tool(name: $0, title: tool["title"] as? String, kind: tool["kind"] as? String ?? "unknown") } }
        }
        error = object["error"] as? String
        auth = ArisMCPAuth(object["auth"])
    }
}

extension ArisAgentClient {
    private static let mcpURL = URL(string: "http://127.0.0.1:23351/mcp")!

    /// Every service, and what's wrong with the list (changed outside Aris); nil when the agent can't be reached or refused.
    static func mcpServices() async -> (rows: [ArisMCPServiceRow], problem: String?)? {
        guard case .success(let object) = await sendMCP(["op": "list"]) else { return nil }
        return ((object["servers"] as? [[String: Any]] ?? []).compactMap(ArisMCPServiceRow.init), object["problem"] as? String)
    }

    /// What the router may send somewhere other than the browser agent (ArisServiceReach): the services that are on
    /// and Aris's own tools that are set up (`ownTools`, e.g. canvas). Nil when the agent didn't answer within `timeout`.
    static func reachableServices(timeout: TimeInterval) async -> ArisServiceReach? {
        guard case .success(let object) = await sendMCP(["op": "list"], timeout: timeout) else { return nil }
        let rows = (object["servers"] as? [[String: Any]] ?? []).compactMap(ArisMCPServiceRow.init).map {
            ArisServiceReach.ConnectedRow(name: $0.name, enabled: $0.enabled, composio: $0.composio, tools: $0.tools?.map(\.name))
        }
        let own = object["ownTools"] as? [String] ?? []
        return ArisServiceReach.make(canvasSetUp: own.contains("canvas"), connected: rows)
    }

    /// Nil when saved, else what to tell the user.
    static func saveMCPService(id: String?, name: String, target: String, secretName: String?, secret: String?) async -> String? {
        // The router's list of reachable services is asked again at the next turn (a service saved seconds before it counts).
        defer { ArisReachableServices.shared.forget() }
        var body: [String: Any] = ["op": "save", "name": name, "target": target]
        if let id { body["id"] = id }
        if let secretName, !secretName.isEmpty { body["secretName"] = secretName }
        if let secret { body["secret"] = secret }
        return await sendMCP(body).problem
    }

    /// The Composio key (nil removes Composio). Nil when done, else what to tell the user.
    static func setComposioKey(_ key: String?) async -> String? {
        defer { ArisReachableServices.shared.forget() }
        return await sendMCP(key.map { ["op": "composio", "key": $0] } ?? ["op": "composio"]).problem
    }

    static func removeMCPService(_ id: String) async -> String? {
        defer { ArisReachableServices.shared.forget() }
        return await sendMCP(["op": "remove", "id": id]).problem
    }

    static func enableMCPService(_ id: String, _ on: Bool) async -> String? {
        defer { ArisReachableServices.shared.forget() }
        return await sendMCP(["op": "enable", "id": id, "on": on]).problem
    }

    /// 연결 테스트: (worked, the line to show).
    static func testMCPService(_ id: String) async -> (ok: Bool, message: String) {
        // A test lists the service's tools afresh: the router's names for it may change.
        defer { ArisReachableServices.shared.forget() }
        switch await sendMCP(["op": "test", "id": id], timeout: 45) {
        case .success(let object): return (object["ok"] as? Bool ?? false, object["message"] as? String ?? "")
        case .failure(let problem): return (false, problem.text)
        }
    }

    /// Signs in to a remote server in the user's browser; answers when the sign-in ends (the agent waits up to 5 minutes).
    static func signInMCPService(_ id: String, clientID: String?, clientSecret: String?) async -> Result<ArisMCPAuth, MCPProblem> {
        defer { ArisReachableServices.shared.forget() }
        var body: [String: Any] = ["op": "signIn", "id": id]
        if let clientID, !clientID.isEmpty { body["clientId"] = clientID }
        if let clientSecret, !clientSecret.isEmpty { body["clientSecret"] = clientSecret }
        return await sendMCP(body, timeout: 330).map { ArisMCPAuth($0["auth"]) ?? ArisMCPAuth(state: .error) }
    }

    static func signOutMCPService(_ id: String) async -> Result<ArisMCPAuth, MCPProblem> {
        defer { ArisReachableServices.shared.forget() }
        return await sendMCP(["op": "signOut", "id": id], timeout: 30).map { ArisMCPAuth($0["auth"]) ?? ArisMCPAuth(state: .signedOut) }
    }

    static func cancelMCPSignIn(_ id: String) async {
        _ = await sendMCP(["op": "cancelSignIn", "id": id])
    }

    static func mcpSignInStatus(_ id: String) async -> ArisMCPAuth? {
        guard case .success(let object) = await sendMCP(["op": "authStatus", "id": id]) else { return nil }
        return ArisMCPAuth(object["auth"])
    }

    /// The server's icon from its own site (the agent fetches it once and keeps it), nil when it has none.
    static func mcpServiceIcon(_ id: String) async -> Data? {
        guard case .success(let object) = await sendMCP(["op": "icon", "id": id], timeout: 30), let text = object["icon"] as? String else { return nil }
        return Data(base64Encoded: text).flatMap { $0.count <= 200 * 1_024 ? $0 : nil }
    }

    struct MCPProblem: Error { let text: String }

    private static func sendMCP(_ body: [String: Any], timeout: TimeInterval = 20) async -> Result<[String: Any], MCPProblem> {
        guard let token = ClaudeHookToken.load() else { return .failure(MCPProblem(text: "Aris 에이전트가 설치되지 않았어요.")) }
        var request = URLRequest(url: mcpURL, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: ClaudeHookToken.header)
        request.httpBody = try? JSONSerialization.data(withJSONObject: identified(body))
        // ArisNoStore.session: its sockets live in this process, which is what ArisPeer's socket check reads.
        guard let (data, response) = try? await ArisNoStore.session.data(for: request), let status = (response as? HTTPURLResponse)?.statusCode else {
            return .failure(MCPProblem(text: "Aris 에이전트가 답하지 않아요."))
        }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard status == 200 else { return .failure(MCPProblem(text: object["error"] as? String ?? "에이전트가 거절했어요 (\(status)).")) }
        return .success(object)
    }
}

private extension Result where Success == [String: Any], Failure == ArisAgentClient.MCPProblem {
    var problem: String? {
        if case .failure(let problem) = self { return problem.text }
        return nil
    }
}
