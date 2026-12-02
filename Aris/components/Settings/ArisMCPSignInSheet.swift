//
//  ArisMCPSignInSheet.swift
//  Aris
//
//  The sign-in sheet of a remote MCP server (mockup aris-mcp-recipient.html, Mockup 1, option B, the owner's pick): the
//  server's icon with a status badge, a 22-pt title, what Aris will be able to do (reads at once, the rest asked each
//  time, as the gate does today), the Keychain note, and its buttons, for six stages: 로그인 전, 기다리는 중, 로그인됨,
//  만료됨, 클라이언트 ID, 오류. In the settings sheet frame (460, r20). The waiting line shimmers; nothing blinks.
//

import AppKit
import SwiftUI

/// Where a server's sign-in is, as the sheet and its row draw it.
enum ArisMCPSignInStage: String, CaseIterable {
    case out, waiting, signedIn, expired, client, error

    /// The row's chip: its words and tone.
    var chip: (text: String, tone: ArisChipTone) {
        switch self {
        case .signedIn: ("로그인됨", .ok)
        case .out: ("로그인 필요", .plain)
        case .waiting: ("로그인 중", .plain)
        case .expired: ("만료됨", .warn)
        case .client: ("클라이언트 ID 필요", .warn)
        case .error: ("로그인 안 됨", .plain)
        }
    }
}

/// One line of "Aris가 할 수 있게 되는 일".
struct ArisMCPAbility: Equatable {
    let text: String
    let asks: Bool
    /// The tool's own id, for the line's tooltip (nil for the general lines).
    var id: String?

    /// The server's tools as the last connection listed them, (id, the server's title, kind) (at most six, then how
    /// many more), each called by its title or else its id made readable; before any listing, what the gate does
    /// with any server's tools.
    static func list(name: String, tools: [(name: String, title: String?, kind: String)]?) -> [ArisMCPAbility] {
        guard let tools, !tools.isEmpty else {
            return [ArisMCPAbility(text: "\(name)의 정보 읽기", asks: false), ArisMCPAbility(text: "바꾸거나 보내는 일", asks: true)]
        }
        let shown = tools.prefix(6).map { tool in
            let title = tool.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            return ArisMCPAbility(text: title.flatMap { $0.isEmpty ? nil : $0 } ?? readable(tool.name), asks: tool.kind != "read", id: tool.name)
        }
        return tools.count > 6 ? shown + [ArisMCPAbility(text: "그 밖에 도구 \(tools.count - 6)개", asks: false)] : shown
    }

    /// A tool id as words: snake, kebab, dotted and camel case split, sentence case ("get_meeting_notes" and
    /// "getMeetingNotes" → "Get meeting notes"; an all-caps word such as "URL" or "PR" stays as it is).
    static func readable(_ id: String) -> String {
        var words: [String] = [], current = ""
        let scalars = Array(id)
        for (index, character) in scalars.enumerated() {
            if "_-./ ".contains(character) {
                if !current.isEmpty { words.append(current); current = "" }
                continue
            }
            let previous = index > 0 ? scalars[index - 1] : nil
            let next = index + 1 < scalars.count ? scalars[index + 1] : nil
            // A new word at lower→Upper ("getMeeting") and at the last capital of a run ("URLParser" → "URL Parser").
            let startsWord = character.isUppercase && !current.isEmpty
                && ((previous?.isLowercase ?? false) || (previous?.isNumber ?? false) || ((previous?.isUppercase ?? false) && (next?.isLowercase ?? false)))
            if startsWord { words.append(current); current = "" }
            current.append(character)
        }
        if !current.isEmpty { words.append(current) }
        guard !words.isEmpty else { return id }
        // An id in capitals throughout (GMAIL_SEND_EMAIL) is plain words; in a mixed one a capital run is an acronym.
        let shouting = !id.contains(where: \.isLowercase)
        let shaped = words.enumerated().map { index, word -> String in
            let acronym = !shouting && word.count > 1 && word.allSatisfy { $0.isUppercase || $0.isNumber }
            if acronym { return word }
            let lower = word.lowercased()
            return index == 0 ? lower.prefix(1).uppercased() + lower.dropFirst() : lower
        }
        return shaped.joined(separator: " ")
    }
}

/// What the sheet says about one server (no token, ever).
struct ArisMCPSignInFacts: Equatable {
    let id: String
    let name: String
    let abilities: [ArisMCPAbility]
    /// The agent's words for an error.
    let message: String?
    /// What to register with the service for the user's own client.
    let redirectURI: String?
    /// The sign-in page is known (링크 복사, 브라우저 다시 열기).
    let hasPage: Bool
}

/// What the sheet's buttons do.
struct ArisMCPSignInActions {
    /// `true`: with the client id the user typed.
    var signIn: (Bool) -> Void = { _ in }
    var cancel: () -> Void = {}
    var signOut: () -> Void = {}
    var copyLink: () -> Void = {}
    var reopen: () -> Void = {}
    var showClient: () -> Void = {}
    var hideClient: () -> Void = {}
    var copy: (String) -> Void = { _ in }
    var close: () -> Void = {}
}

struct ArisMCPSignInSheet: View {
    @Environment(\.arisPalette) private var palette
    @Environment(\.arisWords) private var w
    let facts: ArisMCPSignInFacts
    let stage: ArisMCPSignInStage
    var icon: NSImage?
    var busy = false
    @Binding var clientID: String
    @Binding var clientSecret: String
    var clientError: String?
    let actions: ArisMCPSignInActions

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                ArisMCPSheetIcon(stage: stage, icon: icon)
                    .padding(.top, 4)
                content
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 28).padding(.top, 32).padding(.bottom, 4)
            buttons
                .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 18)
        }
        .overlay(alignment: .topTrailing) { ArisSheetCloseX(action: actions.close).padding(12) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(w("\(facts.name) 로그인"))
    }

    // MARK: - Body per stage

    @ViewBuilder
    private var content: some View {
        let name = facts.name
        switch stage {
        case .out:
            title("\(name)에 로그인")
            text("브라우저에서 \(name) 계정으로 로그인하면 Aris가 \(name)의 도구를 쓸 수 있어요.")
            ArisMCPAbleBox(head: "Aris가 할 수 있게 되는 일", rows: facts.abilities)
            foot(ArisMCPSignInSheet.keychainNote)
        case .waiting:
            title("브라우저에서 기다리는 중")
            ArisShimmerText(text: w("열린 브라우저 탭에서 허용을 누르면 여기로 돌아와요…"), size: 13.5)
                .multilineTextAlignment(.center).frame(maxWidth: 320).padding(.top, 8)
            foot("탭이 안 보이면 다시 열거나, 링크를 복사해서 원하는 브라우저에 붙여 넣어요.")
        case .signedIn:
            title("\(name)에 로그인됐어요")
            text("로그인됐어요. 이제 말로 부탁하면 돼요.")
            ArisMCPAbleBox(head: "Aris가 할 수 있는 일", rows: facts.abilities)
            foot(ArisMCPSignInSheet.keychainNote)
        case .expired:
            title("다시 로그인해 주세요")
            text("\(name) 로그인이 만료됐어요. 그동안 \(name) 도구는 쉬고 있어요.")
            ArisMCPAbleBox(head: "다시 로그인하면 돌아오는 일", rows: facts.abilities)
        case .client:
            title("클라이언트 ID가 필요해요")
            text("이 서버는 Aris를 스스로 등록하지 않아요. 서버에서 OAuth 앱을 만들고 아래 값을 넣어 주세요.")
            ArisMCPClientForm(clientID: $clientID, clientSecret: $clientSecret, error: clientError, redirect: facts.redirectURI ?? ArisMCPSignInSheet.userRedirect,
                              copy: actions.copy)
        case .error:
            title("로그인하지 못했어요")
            text(facts.message ?? "로그인하지 못했어요. 다시 해 주세요.")
            foot("계속 안 되면 서버 관리자에게 받은 클라이언트 ID로 해 볼 수 있어요.")
        }
    }

    static let keychainNote = "Aris는 비밀번호를 보지 않아요. 로그인 정보는 이 Mac의 키체인에만 저장돼요."
    /// Where the browser comes back when the user brings their own client (ArisMCPOAuthCore.userClientPort in the agent).
    static let userRedirect = "http://127.0.0.1:33418/callback"

    private func title(_ words: String) -> some View {
        Text(w(words)).font(.system(size: 22, weight: .bold)).tracking(-0.33).foregroundStyle(palette.title)
            .multilineTextAlignment(.center).lineSpacing(2).padding(.top, 20).fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private func text(_ words: String) -> some View {
        Text(w(words)).font(.system(size: 13.5)).foregroundStyle(palette.desc).lineSpacing(13.5 * 0.6 - 3)
            .multilineTextAlignment(.center).frame(maxWidth: 320).padding(.top, 8).fixedSize(horizontal: false, vertical: true)
    }

    private func foot(_ words: String) -> some View {
        Text(w(words)).font(.system(size: 12)).foregroundStyle(palette.ink3).lineSpacing(12 * 0.6 - 3)
            .multilineTextAlignment(.center).frame(maxWidth: 340).padding(.top, 12).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Buttons per stage

    @ViewBuilder
    private var buttons: some View {
        HStack(spacing: 8) {
            switch stage {
            case .out:
                ArisLinkButton(title: "내 클라이언트 ID 쓰기", action: actions.showClient)
                Spacer(minLength: 0)
                ArisSettingsButton(title: "나중에", action: actions.close)
                ArisPillButton(title: "브라우저에서 로그인", enabled: !busy) { actions.signIn(false) }
            case .waiting:
                Spacer(minLength: 0)
                ArisSettingsButton(title: "링크 복사", enabled: facts.hasPage, action: actions.copyLink)
                ArisSettingsButton(title: "브라우저 다시 열기", enabled: facts.hasPage, action: actions.reopen)
                ArisSettingsButton(title: "취소", action: actions.cancel)
            case .signedIn:
                ArisSettingsButton(title: "로그아웃", kind: .danger, enabled: !busy, action: actions.signOut)
                Spacer(minLength: 0)
                ArisPillButton(title: "완료", action: actions.close)
            case .expired:
                ArisSettingsButton(title: "로그아웃", kind: .danger, enabled: !busy, action: actions.signOut)
                Spacer(minLength: 0)
                ArisSettingsButton(title: "나중에", action: actions.close)
                ArisPillButton(title: "다시 로그인", enabled: !busy) { actions.signIn(false) }
            case .client:
                Spacer(minLength: 0)
                ArisSettingsButton(title: "취소", action: actions.hideClient)
                ArisPillButton(title: "저장하고 로그인", enabled: !busy && !clientID.trimmingCharacters(in: .whitespaces).isEmpty) { actions.signIn(true) }
            case .error:
                ArisLinkButton(title: "내 클라이언트 ID 쓰기", action: actions.showClient)
                Spacer(minLength: 0)
                ArisSettingsButton(title: "닫기", action: actions.close)
                ArisPillButton(title: "다시 시도", enabled: !busy) { actions.signIn(false) }
            }
        }
    }
}

/// The 56-pt tile (the server's own icon when its site has one, else the network glyph) and the status badge on its
/// corner: a 28-pt disc in the sheet's fill with a hairline ring.
struct ArisMCPSheetIcon: View {
    @Environment(\.arisPalette) private var palette
    @Environment(\.arisSettingsStill) private var still
    let stage: ArisMCPSignInStage
    let icon: NSImage?

    var body: some View {
        tile.overlay(alignment: .bottomTrailing) { badge.offset(x: 6, y: 6) }
    }

    @ViewBuilder
    private var tile: some View {
        if let icon {
            ArisIconTile(size: 56, fill: .image) { Image(nsImage: icon).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: 40, height: 40) }
        } else {
            ArisIconTile("network", size: 56)
        }
    }

    @ViewBuilder
    private var badge: some View {
        let symbol: (name: String, size: CGFloat, stroke: CGFloat, color: Color)? = {
            switch stage {
            case .out: nil
            case .waiting: nil
            case .signedIn: ("check", 15, 3, palette.ok)
            case .expired: ("clock", 15, 2.25, palette.warn)
            case .client: ("key-round", 14, 2.25, palette.icon)
            case .error: ("circle-alert", 15, 2.25, palette.red)
            }
        }()
        if stage == .waiting || symbol != nil {
            ZStack {
                Circle().fill(palette.modal)
                Circle().strokeBorder(palette.appTileRing, lineWidth: 1)
                if stage == .waiting {
                    ArisMCPWaitArc(color: palette.desc, still: still)
                } else if let symbol {
                    ArisLineIcon(symbol.name, size: symbol.size, stroke: symbol.stroke).foregroundStyle(symbol.color)
                }
            }
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
        }
    }
}

/// The waiting badge's arc: a quarter-open ring turning once a second, only while the sheet waits (still under Reduce
/// Motion and offscreen, and while the window is closed, minimised or covered: ArisSettingsClocks). A turn, never a
/// blink.
struct ArisMCPWaitArc: View {
    @Environment(\.arisSettingsShown) private var shown
    let color: Color
    let still: Bool
    @State private var turned = false

    private var moving: Bool { ArisSettingsClocks.run(shown: shown, still: still, reduced: ArisSettingsMotion.reduced) }

    var body: some View {
        Circle().trim(from: 0, to: 0.75).stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .frame(width: 12.5, height: 12.5)
            .rotationEffect(.degrees(turned ? 360 : 0))
            .onAppear { startTurning() }
            .onChange(of: shown) { _, _ in startTurning() }
    }

    /// From the top, as when the arc first appears; nothing while it is still.
    private func startTurning() {
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) { turned = false }
        guard moving else { return }
        withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { turned = true }
    }
}

/// "Aris가 할 수 있게 되는 일": a well (r16) with a small head and one checked line per ability, the ones the gate asks
/// about marked 할 때마다 물어봐요 with a lock.
struct ArisMCPAbleBox: View {
    @Environment(\.arisPalette) private var palette
    @Environment(\.arisWords) private var w
    let head: String
    let rows: [ArisMCPAbility]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(w(head)).font(.system(size: 11, weight: .semibold)).tracking(0.66).foregroundStyle(palette.ink3).padding(.bottom, 8)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, ability in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    ArisLineIcon("check", size: 14, stroke: 2.5).foregroundStyle(palette.ok).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                    Text(w(ability.text)).font(.system(size: 13.5)).foregroundStyle(palette.title).lineLimit(2)
                        .help(ability.id ?? "")
                    Spacer(minLength: 8)
                    if ability.asks {
                        HStack(spacing: 3) {
                            ArisLineIcon("lock", size: 10, stroke: 2.25)
                            Text(w("할 때마다 물어봐요")).font(.system(size: 11))
                        }
                        .foregroundStyle(palette.desc).fixedSize()
                    }
                }
                .padding(.vertical, 3)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(palette.well))
        .padding(.top, 24)
    }
}

/// 내 클라이언트 ID: the id, the secret (optional), and the redirect to register with the service, with 복사.
struct ArisMCPClientForm: View {
    @Environment(\.arisPalette) private var palette
    @Environment(\.arisWords) private var w
    @Binding var clientID: String
    @Binding var clientSecret: String
    let error: String?
    let redirect: String
    let copy: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArisTextField(placeholder: "클라이언트 ID", text: $clientID)
            ArisTextField(placeholder: "클라이언트 시크릿 (선택)", text: $clientSecret, secure: true)
            Text(w("리디렉션 URL (앱 설정에 붙여 넣어요)")).font(.system(size: 11.5, weight: .medium)).foregroundStyle(palette.desc).padding(.top, 4)
            HStack(spacing: 8) {
                Text(redirect).font(.system(size: 12, design: .monospaced)).foregroundStyle(palette.title).textSelection(.enabled)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.well))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.fieldBorder, lineWidth: 1))
                ArisSettingsButton(title: "복사", small: true) { copy(redirect) }
            }
            if let error {
                Text(w(error)).font(.system(size: 12)).foregroundStyle(palette.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 20)
    }
}

/// A text button in the sheet's link blue (the only place it is used: 내 클라이언트 ID 쓰기), 12 / 500.
struct ArisLinkButton: View {
    @Environment(\.arisPalette) private var palette
    @Environment(\.arisWords) private var w
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(w(title)).font(.system(size: 12, weight: .medium)).foregroundStyle(hovering ? palette.linkHover : palette.link)
                .animation(.easeInOut(duration: 0.15), value: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .fixedSize()
    }
}

/// The sheet's ×: 28 square, r8, the third ink, the row hover fill under the pointer.
struct ArisSheetCloseX: View {
    @Environment(\.arisPalette) private var palette
    @Environment(\.arisWords) private var w
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ArisLineIcon("x", size: 14, stroke: 2.25).foregroundStyle(palette.ink3)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? palette.rowHover : .clear))
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(w("닫기")).accessibilityLabel(w("닫기"))
    }
}
