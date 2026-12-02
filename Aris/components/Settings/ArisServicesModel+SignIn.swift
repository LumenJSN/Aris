//
//  ArisServicesModel+SignIn.swift
//  Aris
//
//  What the sign-in sheet and its row do (ArisMCPSignInSheet): ask the agent to sign in (it opens the user's browser and
//  waits for the loopback answer), cancel, sign out, copy or reopen the sign-in page, and the user's own client id. The
//  agent keeps every token in the Keychain; nothing here ever holds one. Nothing polls: the sign-in request itself
//  answers when it ends.
//

import AppKit
import SwiftUI

extension ArisMCPSignInStage {
    init(_ auth: ArisMCPAuth?) {
        switch auth?.state {
        case .signingIn?: self = .waiting
        case .signedIn?: self = .signedIn
        case .expired?: self = .expired
        case .needsClientID?: self = .client
        case .error?: self = .error
        case .signedOut?, nil: self = .out
        }
    }
}

extension ArisServicesModel {
    /// The row whose sign-in sheet is open.
    var signInRow: ArisMCPServiceRow? { signInFor.flatMap { id in rows.first { $0.id == id } } }

    /// What the sheet shows: waiting while this app waits on the agent, the client form when the user asked for it, else
    /// what the agent said.
    func sheetStage(_ row: ArisMCPServiceRow) -> ArisMCPSignInStage {
        if waiting.contains(row.id) { return .waiting }
        if clientFormFor == row.id { return .client }
        return ArisMCPSignInStage(row.auth)
    }

    /// The row's stage (the client form is the sheet's own).
    func rowStage(_ row: ArisMCPServiceRow) -> ArisMCPSignInStage {
        waiting.contains(row.id) ? .waiting : ArisMCPSignInStage(row.auth)
    }

    func facts(_ row: ArisMCPServiceRow) -> ArisMCPSignInFacts {
        ArisMCPSignInFacts(id: row.id, name: row.name, abilities: ArisMCPAbility.list(name: row.name, tools: row.tools?.map { ($0.name, $0.title, $0.kind) }),
                           message: row.auth?.message, redirectURI: row.auth?.redirectURI, hasPage: row.auth?.page != nil)
    }

    func actions(_ row: ArisMCPServiceRow) -> ArisMCPSignInActions {
        ArisMCPSignInActions(signIn: { [weak self] own in self?.signIn(row, ownClient: own) }, cancel: { [weak self] in self?.cancelSignIn(row) },
                             signOut: { [weak self] in self?.signOut(row) }, copyLink: { [weak self] in self?.copySignInLink(row) },
                             reopen: { [weak self] in self?.reopenSignIn(row) }, showClient: { [weak self] in self?.showClientForm(row) },
                             hideClient: { [weak self] in self?.hideClientForm(row) },
                             copy: { [weak self] text in self?.copy(text, said: "리디렉션 URL을 복사했어요") }, close: { [weak self] in self?.closeSignIn() })
    }

    func openSignIn(_ row: ArisMCPServiceRow) {
        clientFormFor = nil
        clientError = nil
        signInFor = row.id
        ArisSettingsOverlay.shared.sheet = .mcpSignIn
    }

    func closeSignIn() {
        ArisSettingsOverlay.shared.sheet = nil
        clientFormFor = nil
        clientID = ""
        clientSecret = ""
        clientError = nil
    }

    func showClientForm(_ row: ArisMCPServiceRow) {
        clientError = nil
        clientFormFor = row.id
    }

    func hideClientForm(_ row: ArisMCPServiceRow) {
        clientFormFor = nil
        clientError = nil
    }

    /// Signs in (with the user's own client when they typed one); the sheet waits, then shows how it ended.
    func signIn(_ row: ArisMCPServiceRow, ownClient: Bool = false) {
        let id = ownClient ? clientID.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let secret = ownClient ? clientSecret.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        clientError = nil
        waiting.insert(row.id)
        Task {
            // The page appears in the agent's status once the browser has it (링크 복사, 브라우저 다시 열기).
            async let ended = ArisAgentClient.signInMCPService(row.id, clientID: id, clientSecret: secret)
            try? await Task.sleep(for: .seconds(1.5))
            if waiting.contains(row.id) { await reload() }
            let result = await ended
            waiting.remove(row.id)
            switch result {
            case .failure(let problem):
                fail(problem.text)
            case .success(let auth):
                if auth.state == .signedIn {
                    clientFormFor = nil
                    clientID = ""
                    clientSecret = ""
                    toast("\(row.name)에 로그인했어요")
                } else if auth.state == .error, ownClient {
                    clientError = auth.message
                }
            }
            await reload()
            if case .success(let auth) = result, auth.state == .signedIn { await test(row.id) }
        }
    }

    func cancelSignIn(_ row: ArisMCPServiceRow) {
        Task {
            await ArisAgentClient.cancelMCPSignIn(row.id)
            await reload()
        }
    }

    func signOut(_ row: ArisMCPServiceRow) {
        busy.insert(row.id)
        Task {
            defer { busy.remove(row.id) }
            switch await ArisAgentClient.signOutMCPService(row.id) {
            case .failure(let problem): fail(problem.text)
            case .success: toast("\(row.name)에서 로그아웃했어요")
            }
            await reload()
        }
    }

    func copySignInLink(_ row: ArisMCPServiceRow) {
        guard let page = row.auth?.page else { return }
        copy(page.absoluteString, said: "로그인 링크를 복사했어요")
    }

    func reopenSignIn(_ row: ArisMCPServiceRow) {
        guard let page = row.auth?.page, page.scheme?.lowercased() == "https" else { return }
        NSWorkspace.shared.open(page)
    }

    func copy(_ text: String, said: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        toast(said)
    }

    /// The server's icon, asked of the agent once per row in this run (it keeps it on disk).
    func loadIcon(_ row: ArisMCPServiceRow) async {
        guard row.transport == "http", !iconsAsked.contains(row.id) else { return }
        iconsAsked.insert(row.id)
        if let data = await ArisAgentClient.mcpServiceIcon(row.id), let image = NSImage(data: data) { icons[row.id] = image }
    }
}
