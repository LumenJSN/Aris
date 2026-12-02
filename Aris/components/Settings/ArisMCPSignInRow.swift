//
//  ArisMCPSignInRow.swift
//  Aris
//
//  A remote MCP server that signs in with OAuth, as its row in 연결된 서비스 (mockup aris-mcp-recipient.html 1-B): the
//  sheet does the rest (ArisMCPSignInSheet).
//

import SwiftUI

/// A signing-in server's row (mockup 1 B): its icon, name and status chip, one line (who it is, the wait, or its
/// address), and one control: 관리 (with the switch) when signed in, 취소 while waiting, else 로그인 / 다시 로그인.
/// 연결 테스트, 바꾸기 and 지우기 stay on the row's context menu.
struct ArisMCPSignInRow: View {
    @Environment(\.arisPalette) private var palette
    @Environment(\.arisWords) private var w
    let row: ArisMCPServiceRow
    @ObservedObject var model: ArisServicesModel

    var body: some View {
        let stage = model.rowStage(row)
        HStack(alignment: .center, spacing: 12) {
            if let icon = model.icons[row.id] {
                ArisIconTile(size: 36, fill: .image) { Image(nsImage: icon).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: 26, height: 26) }
            } else {
                ArisIconTile("network", size: 36)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.name).font(.system(size: 14, weight: .medium)).foregroundStyle(palette.title)
                    ArisChip(text: stage.chip.text, tone: stage.chip.tone)
                }
                line(stage)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                switch stage {
                case .signedIn:
                    ArisSwitch(isOn: row.enabled, style: .store, label: row.name) { Task { await model.toggle(row) } }
                    ArisSettingsButton(title: "관리", small: true) { model.openSignIn(row) }
                case .waiting:
                    ArisSettingsButton(title: "취소", small: true) { model.cancelSignIn(row) }
                default:
                    ArisSettingsButton(title: stage == .expired ? "다시 로그인" : "로그인", kind: .primary, small: true) { model.openSignIn(row) }
                }
            }
        }
        .padding(ArisSettingsMetrics.rowInset)
        .contentShape(Rectangle())
        .contextMenu {
            Button(w("연결 테스트")) { Task { await model.test(row.id) } }
            Button(w("바꾸기")) { model.startEditing(row) }
            Button(w("지우기"), role: .destructive) { Task { await model.remove(row) } }
        }
        .task(id: row.id) { await model.loadIcon(row) }
    }

    @ViewBuilder
    private func line(_ stage: ArisMCPSignInStage) -> some View {
        switch stage {
        case .signedIn:
            Text(w(row.tools.map { "로그인됨 · 도구 \($0.count)개" } ?? "로그인됨")).font(.system(size: 12)).foregroundStyle(palette.desc).lineLimit(1)
        case .expired:
            Text(w("로그인이 만료됐어요")).font(.system(size: 12)).foregroundStyle(palette.desc).lineLimit(1)
        case .waiting:
            ArisShimmerText(text: w("브라우저에서 기다리는 중…"), size: 12)
        default:
            Text(row.edit.isEmpty ? row.target : row.edit).font(.system(size: 12, design: .monospaced)).foregroundStyle(palette.desc)
                .lineLimit(1).truncationMode(.middle)
        }
    }
}
