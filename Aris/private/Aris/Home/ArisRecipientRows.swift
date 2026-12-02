//
//  ArisRecipientRows.swift
//  Aris
//
//  The send card's recipient, checked against Contacts (jv-recipient; the owner's mockup 2, option C "타일로 비교하기",
//  with the candidates stacked one per row at the card's full width instead of side by side). Drawn in place of the
//  받는 사람 row of ArisEditableRows, with its values:
//  - one clear match, or settled: the row's 72-wide label, then the mini chip (avatar 20, name, handle 11 at 50%, the
//    source app's icon and name; picked: a 12% inner ring) and the check line under it (11, white 43%, a green check;
//    "다른 민지 2명" / "바꾸기" to choose again);
//  - several: the label line ("받는 사람" · "“민지” 세 명 중에서 골라 주세요"), then one row per candidate (r14, white 5%,
//    10% on hover): keycap number, avatar 28, name 13 semibold, handle and context line at 10.5, source at the end;
//  - not in Contacts, or Contacts not readable: the label line, then one amber-ringed row with "맞아요".
//  The candidates come in with one light sweep, once; nothing blinks or pulses.
//

import SwiftUI

struct ArisRecipientRows: View {
    let card: String
    let label: String
    let choice: ArisRecipientChoice
    var english = false
    /// When the candidates came (their one sweep).
    var arrived: Date?

    static let labelWidth: CGFloat = ArisEditableRows.labelWidth
    static let ok = Color(red: 80 / 255, green: 200 / 255, blue: 120 / 255).opacity(0.95)
    static let amber = Color(red: 240 / 255, green: 185 / 255, blue: 90 / 255)
    static let tileRadius: CGFloat = 14

    var body: some View {
        Group {
            if choice.settled || choice.kind == .one { settledRow } else { asking }
        }
        .animation(.easeOut(duration: 0.2), value: choice)
    }

    // MARK: Settled: the mini chip and its check line

    private var settledRow: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white.opacity(0.38))
                .frame(width: Self.labelWidth, alignment: .leading).padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                if let chosen = choice.chosen { mini(chosen, picked: choice.kind != .one) }
                HStack(spacing: 4) {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Self.ok)
                    Text(ArisRecipientWords.sure(choice, english: english)).font(.system(size: 11)).foregroundStyle(.white.opacity(0.43))
                    if choice.kind != .one {
                        Button { ArisRecipientDesk.shared.reopen(card: card) } label: {
                            Text(ArisRecipientWords.change(choice, english: english)).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.38))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, 6)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 9)
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.05)).frame(height: 1) }
        .accessibilityElement(children: .combine)
    }

    private func mini(_ person: ArisRecipientCandidate, picked: Bool) -> some View {
        HStack(spacing: 7) {
            avatar(person.initial, size: 20, font: 9.5)
            Text(person.name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.92)).lineLimit(1)
            if person.shownHandle != person.name {
                Text(person.shownHandle).font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).lineLimit(1).truncationMode(.middle)
            }
            source(size: 11)
        }
        .padding(EdgeInsets(top: 4, leading: 5, bottom: 4, trailing: 9))
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(picked ? 0.12 : 0), lineWidth: 1))
    }

    // MARK: Asking: the label line, then the rows

    private var asking: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white.opacity(0.38))
                    .frame(width: Self.labelWidth, alignment: .leading)
                Text(ArisRecipientWords.ask(choice, english: english)).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 9).padding(.bottom, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.05)).frame(height: 1) }
            if choice.kind != .looking {
                VStack(spacing: 4) {
                    if choice.needsPick {
                        ForEach(Array(choice.candidates.enumerated()), id: \.offset) { index, person in pickRow(person, index: index) }
                    } else if let person = choice.candidates.first {
                        unsureRow(person)
                    }
                }
                .overlay { ArisRecipientSweep(arrived: arrived).clipShape(RoundedRectangle(cornerRadius: Self.tileRadius, style: .continuous)).allowsHitTesting(false) }
                .padding(.bottom, 8)
                .transition(.opacity.animation(.easeOut(duration: 0.2)))
            }
        }
    }

    private func pickRow(_ person: ArisRecipientCandidate, index: Int) -> some View {
        Button { ArisRecipientDesk.shared.pick(index, card: card) } label: {
            HStack(spacing: 10) {
                ArisKeycap(label: "\(index + 1)")
                avatar(person.initial, size: 28, font: 11.5)
                details(person, context: ArisRecipientWords.context(person.context, english: english))
                Spacer(minLength: 0)
                source(size: 10.5)
            }
            .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(ArisRecipientTileHover())
            .contentShape(RoundedRectangle(cornerRadius: Self.tileRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(index + 1). \(person.name), \(person.shownHandle)")
    }

    private func unsureRow(_ person: ArisRecipientCandidate) -> some View {
        HStack(spacing: 10) {
            avatar(person.initial, size: 28, font: 11.5)
            details(person, context: ArisRecipientWords.notInContacts(english: english))
            Spacer(minLength: 0)
            Button { ArisRecipientDesk.shared.confirm(card: card) } label: {
                Text(ArisRecipientWords.confirmButton(english: english)).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 9).frame(height: 22)
                    .background(Capsule().fill(.white.opacity(0.1)))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 1))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.leading, 8)
        }
        .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Self.tileRadius, style: .continuous).fill(Self.amber.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: Self.tileRadius, style: .continuous).strokeBorder(Self.amber.opacity(0.4), lineWidth: 1))
    }

    private func details(_ person: ArisRecipientCandidate, context: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(person.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.95)).lineLimit(1)
            if person.shownHandle != person.name {
                Text(person.shownHandle).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.62)).lineLimit(1).truncationMode(.middle)
            }
            if let context { Text(context).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.43)).lineLimit(1) }
        }
    }

    private func avatar(_ initial: String, size: CGFloat, font: CGFloat) -> some View {
        Text(initial).font(.system(size: font, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
            .frame(width: size, height: size)
            .background(Circle().fill(.white.opacity(0.1)))
    }

    private func source(size: CGFloat) -> some View {
        HStack(spacing: 3) {
            Image(systemName: Self.icon(choice.target.channel)).font(.system(size: size - 1, weight: .medium))
            Text(ArisRecipientWords.source(choice.target.channel, english: english)).font(.system(size: size)).lineLimit(1)
        }
        .foregroundStyle(.white.opacity(0.5))
        .fixedSize()
    }

    static func icon(_ channel: ArisRecipientChannel) -> String {
        switch channel {
        case .message: return "message"
        case .mail: return "envelope"
        case .phone: return "phone"
        case .service: return "link"
        }
    }
}

/// A candidate row's ground: white 5%, 10% under the pointer, eased over 0.15 s.
private struct ArisRecipientTileHover: ViewModifier {
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: ArisRecipientRows.tileRadius, style: .continuous).fill(.white.opacity(hovered ? 0.1 : 0.05)))
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.15), value: hovered)
    }
}

/// The candidates' one sweep when they come (the mockup's: a 7% band crossing once over 1.3 s after 0.35 s); never
/// repeated, nothing that pulses.
private struct ArisRecipientSweep: View {
    let arrived: Date?
    @State private var across: CGFloat = -0.6

    var body: some View {
        GeometryReader { box in
            LinearGradient(colors: [.clear, .white.opacity(0.07), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: box.size.width * 0.4)
                .offset(x: box.size.width * across)
        }
        .opacity(arrived == nil ? 0 : 1)
        .onAppear { run() }
        .onChange(of: arrived) { _, _ in run() }
    }

    private func run() {
        guard let arrived, Date().timeIntervalSince(arrived) < 1 else { return }
        across = -0.6
        withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 1.3).delay(0.35)) { across = 1.2 }
    }
}

/// Beside the card's buttons while its recipient waits for a pick or a confirm: what to say, or (after a yes that came
/// first) "먼저 받는 사람을 골라 주세요" in amber. One calm fade; nothing blinks.
struct ArisRecipientNote: View {
    let choice: ArisRecipientChoice
    let hears: Bool
    let english: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: choice.nudged ? "exclamationmark.triangle" : "mic.fill").font(.system(size: 10, weight: .medium))
                .foregroundStyle(choice.nudged ? ArisRecipientRows.amber.opacity(0.95) : Color(red: 100 / 255, green: 160 / 255, blue: 1).opacity(0.9))
            Text(choice.nudged ? ArisRecipientWords.nudge(choice, english: english) : ArisRecipientWords.hearing(choice, english: english))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(choice.nudged ? ArisRecipientRows.amber.opacity(0.95) : .white.opacity(0.72))
                .lineLimit(2).minimumScaleFactor(0.85).fixedSize(horizontal: false, vertical: true)
        }
        .animation(.easeOut(duration: 0.2), value: choice.nudged)
        .transition(.opacity.animation(.easeOut(duration: 0.2)))
        .accessibilityElement(children: .combine)
    }

    /// Whether the card shows this note: its recipient waits, and the card listens or a yes came first.
    static func shows(_ choice: ArisRecipientChoice?, hears: Bool) -> Bool {
        guard let choice, !choice.settled else { return false }
        return choice.nudged || (hears && choice.kind != .looking)
    }
}
