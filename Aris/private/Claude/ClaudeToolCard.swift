//
//  ClaudeToolCard.swift
//  Aris
//
//  A Claude Code permission card for a tool: the tool, what it would do and the buttons, always in the notch
//  (ClaudeCardFit: a body taller than the room scrolls inside the card). What it would do is all of it
//  (ClaudeCardShown): the command or address whole, every line of an edit, every edit of a MultiEdit. A card that
//  can't show all of its request offers no Allow (no Y, no Always allow), only Deny and Terminal, and says why.
//  A card that shows all of it is drawn as it always was.
//

import SwiftUI

struct ClaudeToolCard: View {
    let approval: ClaudeApproval
    let pending: Int
    let onDecide: (ClaudeDecision) -> Void

    var body: some View {
        let shown = approval.cardShown
        ClaudeCardFit(spacing: 8) {
            HStack {
                Text(approval.toolName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Text((approval.cwd as NSString).lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.gray)
                Spacer()
                if pending > 1 {
                    Text("+\(pending - 1)").font(.caption).foregroundStyle(Color(ClaudeAccent.approval))
                }
            }
        } content: {
            detail(shown)
        } footer: {
            buttons(shown)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func detail(_ shown: ClaudeCardShown) -> some View {
        if let hidden = shown.hidden {
            VStack(alignment: .leading, spacing: 6) {
                request(shown.body)
                Text(Self.note(hidden))
                    .font(.caption)
                    .foregroundStyle(.gray)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            request(shown.body)
        }
    }

    /// The request as the card always drew it, now whole.
    @ViewBuilder
    private func request(_ body: ClaudeCardShown.Body) -> some View {
        switch body {
        case .diff(let file, let rows):
            VStack(alignment: .leading, spacing: 0) {
                Text(file)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.gray)
                    .padding(.bottom, 3)
                // Every row, a long one wrapping; a MultiEdit's next edit starts a little apart.
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    ClaudeDiffRow(sign: row.sign, text: row.text, wraps: true)
                        .padding(.top, index > 0 && rows[index - 1].edit != row.edit ? 4 : 0)
                }
            }
        case .text(let text):
            // All of what it would run; a long one scrolls with the card.
            Text(text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05)))
        case .none:
            EmptyView()
        }
    }

    private func buttons(_ shown: ClaudeCardShown) -> some View {
        HStack(spacing: 8) {
            Button { onDecide(.deny) } label: { KeyHintLabel(ArisUIWords.text("거부", "Deny"), key: "N") }
                .buttonStyle(.notch(.secondary))
            if shown.complete {
                if approval.canAlwaysAllow, let rules = approval.alwaysRules {
                    Button(ArisUIWords.text("항상 허용", "Always allow")) { onDecide(.allowAlways(rules: rules)) }
                        .buttonStyle(.notch(.secondary))
                }
                Button { onDecide(.allow) } label: { KeyHintLabel(ArisUIWords.text("허용", "Allow"), key: "Y") }
                    .buttonStyle(.notch(.primary))
            }
            Spacer(minLength: 0)
            Button(ArisUIWords.text("터미널", "Terminal")) { onDecide(.passthrough) }
                .buttonStyle(.notch(.quiet))
        }
    }

    /// Why there is no Allow: said on the card, under what it shows.
    static func note(_ hidden: ClaudeCardShown.Hidden) -> String {
        switch hidden {
        case .tooLong:
            return ArisUIWords.text("너무 길어서 앞부분만 보여요. 전부 보고 허용하려면 터미널에서 해 주세요.",
                                    "Too long to show here, so this is only the start. To see all of it and allow it, use the terminal.")
        case .illegible:
            return ArisUIWords.text("그대로 보여 드릴 수 없는 문자가 있어요. 허용하려면 터미널에서 해 주세요.",
                                    "It has characters that can't be shown as they are. To allow it, use the terminal.")
        case .unshownField(let field):
            return ArisUIWords.text("여기에 보이지 않는 항목(\(field))이 있어요. 전부 보고 허용하려면 터미널에서 해 주세요.",
                                    "Part of it (\(field)) isn't shown here. To see all of it and allow it, use the terminal.")
        case .placeNotShown:
            return ArisUIWords.text("파일 이름만으로는 위치가 다 보이지 않아요. 허용하려면 터미널에서 해 주세요.",
                                    "The file's name doesn't show where it is. To allow it, use the terminal.")
        }
    }
}

/// One line of a diff. A card's rows wrap, so nothing in a long line is cut; the activity panel's stay one line each.
struct ClaudeDiffRow: View {
    let sign: String
    let text: String
    var wraps = false

    private var tint: Color { sign == "+" ? .green : .red }

    var body: some View {
        HStack(spacing: 6) {
            Text(sign).foregroundStyle(tint)
            line
            Spacer(minLength: 0)
        }
        .font(.system(size: 10.5, design: .monospaced))
        .padding(.horizontal, 6)
        .padding(.vertical, 1.5)
        .background(tint.opacity(0.14))
    }

    @ViewBuilder
    private var line: some View {
        let shown = Text(text.isEmpty ? " " : text)
            .foregroundStyle(sign == "+" ? .white : .white.opacity(0.55))
            .strikethrough(sign == "-", color: .red.opacity(0.5))
        if wraps {
            shown.fixedSize(horizontal: false, vertical: true)
        } else {
            shown.lineLimit(1)
        }
    }
}
