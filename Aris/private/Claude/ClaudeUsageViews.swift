//
//  ClaudeUsageViews.swift
//  Aris
//
//  Usage gauges in the open Claude tab: a compact 5h / 7d row with the window the
//  ear's ring shows lit, or, on an API key, today's spend against the budget.
//

import SwiftUI

enum UsageTint {
    static func color(for percent: Double) -> Color {
        if percent >= ClaudeUsage.warnAt[1] { return Color(ClaudeAccent.error) }
        if percent >= ClaudeUsage.warnAt[0] { return Color(ClaudeAccent.approval) }
        return Color.white.opacity(0.75)
    }
}

struct UsageRing: View {
    let percent: Double
    var lineWidth: CGFloat = 2.5
    /// What the ring is filling with, for VoiceOver: a plan's window or the daily budget (ClaudeUsageWords.ringLabel).
    let reading: ClaudeRingReading

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.12), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: percent / 100)
                .stroke(UsageTint.color(for: percent), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .animation(.easeOut(duration: 0.4), value: percent)
        .accessibilityLabel(ClaudeUsageWords.ringLabel(reading))
    }
}

/// How the usage line fits the Claude tab's 150-point column, which is narrower than the line ("5h ◔ 63%   7d ◔ 21%
/// 귀: 5시간" is 170 points; it wrapped: "63" over "%", "5" over "h"). The line keeps to one line: drawn whole when it
/// fits, else the whole line a step smaller (`scales`), and past the last step its least needed words (the ring's
/// mark, the session's name) are cut in the middle while the numbers keep their room.
enum UsageFit {
    /// The sizes tried, largest first; 1 is the line as it always was.
    static let scales: [CGFloat] = [1, 0.94, 0.88, 0.82]
}

/// "5h ◔ 63%   7d ◔ 21%   귀: 5시간", with the reset time on hover; the label of the window the ear's ring shows is lit.
struct UsageMeter: View {
    let usage: ClaudeUsage
    /// The window the ear's ring follows (ClaudeRingReading.window), and what the mark after the gauges says.
    var showing: ClaudeLimitWindow? = nil
    var mark: String? = nil

    var body: some View {
        let now = Date()
        // The first that fits its width (UsageFit); the last is laid out in the room there is.
        ViewThatFits(in: .horizontal) {
            row(now: now, scale: UsageFit.scales[0])
            row(now: now, scale: UsageFit.scales[1])
            row(now: now, scale: UsageFit.scales[2])
            row(now: now, scale: UsageFit.scales[3])
        }
    }

    private func row(now: Date, scale: CGFloat) -> some View {
        HStack(spacing: 10 * scale) {
            if let window = usage.fiveHour {
                gauge("5h", .fiveHour, window, now: now, lit: showing == .fiveHour, reset: window.resetsAt.formatted(date: .omitted, time: .shortened), scale: scale)
            }
            if let window = usage.sevenDay {
                gauge("7d", .sevenDay, window, now: now, lit: showing == .sevenDay, reset: window.resetsAt.formatted(.dateTime.weekday(.abbreviated).hour().minute()), scale: scale)
            }
            if let mark, usage.fiveHour != nil || usage.sevenDay != nil {
                Text(mark).font(.system(size: 9.5 * scale)).foregroundStyle(.gray).lineLimit(1).truncationMode(.middle)
            }
        }
        .lineLimit(1)
    }

    private func gauge(_ label: String, _ name: ClaudeLimitWindow, _ window: UsageWindow, now: Date, lit: Bool, reset: String, scale: CGFloat) -> some View {
        let percent = window.percent(at: now)
        return HStack(spacing: 4 * scale) {
            UsageLabel(text: label, lit: lit, scale: scale)
            UsageRing(percent: percent, lineWidth: 2 * scale, reading: .limit(name, percent)).frame(width: 11 * scale, height: 11 * scale)
            // Claude Code reports whole percents; rounding up never makes a limit read lower than it is.
            Text("\(Int(percent.rounded(.up)))%")
                .font(.system(size: 10.5 * scale, weight: .semibold).monospacedDigit())
                .foregroundStyle(UsageTint.color(for: percent))
                .animation(.easeOut(duration: 0.4), value: UsageTint.color(for: percent))
        }
        .fixedSize()
        .help("\(label) limit resets \(reset)")
        // The gauges keep their room; only the mark gives way.
        .layoutPriority(1)
    }
}

/// An API key's line: "오늘 ◔ $1.24 / $5   이 세션 $0.75" (the budget's ring and "/ $Y" only while the budget is on).
struct SpendMeter: View {
    let spent: Double
    let budget: Double?
    let session: Double?

    var body: some View {
        // The first that fits its width (UsageFit); the last is laid out in the room there is.
        ViewThatFits(in: .horizontal) {
            row(scale: UsageFit.scales[0])
            row(scale: UsageFit.scales[1])
            row(scale: UsageFit.scales[2])
            row(scale: UsageFit.scales[3])
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ClaudeUsageWords.today(spent: spent, budget: budget, session: session))
    }

    /// Past the last size, today's name and money keep their room first, then this session's money, then the budget;
    /// the session's name gives way first, cut in the middle (today's money was what got cut: "$1…"). One row, so the
    /// priorities reach across both parts: the session's part starts 10 after today's (4 apart, and 6 more).
    private func row(scale: CGFloat) -> some View {
        let reading = ClaudeRingReading.budget(spent: spent, budget: budget)
        let tint = reading.percent.map(UsageTint.color(for:)) ?? Color.white.opacity(0.75)
        let number = Font.system(size: 10.5 * scale, weight: .semibold).monospacedDigit()
        return HStack(spacing: 4 * scale) {
            UsageLabel(text: ClaudeUsageWords.todayLabel(), lit: true, scale: scale).fixedSize().layoutPriority(3)
            if let percent = reading.percent { UsageRing(percent: percent, lineWidth: 2 * scale, reading: reading).frame(width: 11 * scale, height: 11 * scale) }
            Text(ClaudeBudget.money(spent)).font(number).foregroundStyle(tint).fixedSize().layoutPriority(3)
            if let budget { Text("/ \(ClaudeBudget.money(budget))").font(.system(size: 10.5 * scale).monospacedDigit()).foregroundStyle(.gray).layoutPriority(1) }
            if let session {
                UsageLabel(text: ClaudeUsageWords.sessionLabel(), lit: false, scale: scale).truncationMode(.middle)
                    .padding(.leading, 6 * scale)
                Text(ClaudeBudget.money(session)).font(number).foregroundStyle(.white.opacity(0.75)).layoutPriority(2)
            }
        }
        .lineLimit(1)
    }
}

/// A gauge's name: grey, or bright for the one the ear shows.
private struct UsageLabel: View {
    let text: String
    let lit: Bool
    /// The usage line's size (UsageFit).
    var scale: CGFloat = 1

    var body: some View {
        Text(text).font(.system(size: 9.5 * scale, weight: .bold))
            .foregroundStyle(lit ? Color.white.opacity(0.9) : Color.gray)
            .animation(.easeInOut(duration: 0.3), value: lit)
    }
}
