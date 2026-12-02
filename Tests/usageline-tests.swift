// fix133b: the Claude Code tab's usage line overflowed its 150-point column on the Mac (found by the Windows port's
// comparison). "5h ◔ 63%   7d ◔ 21%   귀: 5시간" is about 170 points: the percents wrapped ("63" over "%"), then the
// names ("5" over "h"); an API key's line cut today's money ("$1…"). Now it keeps to one line: drawn whole when it fits,
// else a step smaller (UsageFit.scales), and past the last step only the ring's mark or the session's name is cut in
// the middle. The real UsageMeter and SpendMeter drawn offscreen (NSHostingView + cacheDisplay), read from their pixels.
import AppKit
import SwiftUI

private func usageLineSource(_ path: String) -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("..").standardized
    return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
}

/// The column's width (ClaudeTabView: SessionColumn's `.frame(width: 150)`).
private let usageColumn: CGFloat = 150
/// A glyph's anti-aliased edge may tint the one pixel after a text's frame (a cut mark's last letter ends at 150.x).
private let usageInk: CGFloat = 1

/// A line drawn in the column, with room to its right to see anything drawn past it.
private struct UsageLineStage<Line: View>: View {
    let line: Line
    var body: some View {
        line.frame(width: usageColumn, alignment: .leading).frame(width: usageColumn + 120, alignment: .leading)
    }
}

/// Height of the line in the column, and the rightmost point anything is drawn at.
@MainActor
private func usageLineDrawn<Line: View>(_ line: Line) -> (height: CGFloat, right: CGFloat) {
    let host = NSHostingView(rootView: UsageLineStage(line: line))
    let size = host.fittingSize
    host.frame = CGRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return (size.height, .infinity) }
    host.cacheDisplay(in: host.bounds, to: rep)
    var right = -1
    for x in 0..<rep.pixelsWide {
        for y in 0..<rep.pixelsHigh where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 { right = x; break }
    }
    return (size.height, CGFloat(right + 1) * size.width / CGFloat(rep.pixelsWide))
}

/// One line's height at the usage line's full size.
@MainActor
private func usageOneLine() -> CGFloat {
    NSHostingView(rootView: Text("5h 63%").font(.system(size: 10.5, weight: .semibold)).fixedSize()).fittingSize.height
}

@MainActor
func runUsageLineTests() {
    let soon = Date().addingTimeInterval(3_600), later = Date().addingTimeInterval(3 * 86_400)
    func usage(_ five: Double?, _ seven: Double?) -> ClaudeUsage {
        ClaudeUsage(fiveHour: five.map { UsageWindow(percent: $0, resetsAt: soon) },
                    sevenDay: seven.map { UsageWindow(percent: $0, resetsAt: later) }, updatedAt: Date())
    }
    let one = usageOneLine()
    let limits: [(String, ClaudeUsage, ClaudeLimitWindow, ClaudeRingMode, Bool)] = [
        ("5시간", usage(63, 21), .fiveHour, .fiveHour, false),
        ("자동 · 5시간", usage(63, 21), .fiveHour, .auto, false),
        ("주간, 100 %", usage(100, 100), .sevenDay, .sevenDay, false),
        ("자동 · 주간, 100 %", usage(100, 100), .sevenDay, .auto, false),
        ("5-hour", usage(63, 21), .fiveHour, .fiveHour, true),
        ("auto · weekly, 100 %", usage(100, 100), .sevenDay, .auto, true),
        ("5시간 only", usage(8, nil), .fiveHour, .fiveHour, false),
    ]
    for (name, reading, window, mode, english) in limits {
        let mark = ClaudeUsageWords.ringMark(mode: mode, window: window, english: english)
        let drawn = usageLineDrawn(UsageMeter(usage: reading, showing: window, mark: mark))
        check(drawn.height <= one + 0.5, "usage line (\(name)): one line in the column, no percent or name wrapped (\(drawn.height) vs \(one))")
        check(drawn.right <= usageColumn + usageInk, "usage line (\(name)): nothing drawn past the column (\(drawn.right))")
    }
    let spends: [(String, Double, Double?, Double?)] = [
        ("$1.24 / $5, $0.75", 1.24, 5, 0.75), ("$123.45 / $500, $98.76", 123.45, 500, 98.76),
        ("$12.50, $3.20", 12.5, nil, 3.2), ("$1234.56 / $2000, $999.99", 1234.56, 2000, 999.99),
    ]
    for (name, spent, budget, session) in spends {
        let drawn = usageLineDrawn(SpendMeter(spent: spent, budget: budget, session: session))
        check(drawn.height <= one + 0.5, "usage line (spend \(name)): one line in the column (\(drawn.height))")
        check(drawn.right <= usageColumn + usageInk, "usage line (spend \(name)): nothing drawn past the column (\(drawn.right))")
    }

    // A line that fits is drawn as it always was: the first size is 1, and the line at it is the line before the fix.
    check(UsageFit.scales.first == 1 && UsageFit.scales == UsageFit.scales.sorted(by: >) && (UsageFit.scales.last ?? 0) >= 0.8,
          "usage line: whole first, then smaller steps, never below 0.8")
    let fits = usageLineDrawn(UsageMeter(usage: usage(8, nil), showing: .fiveHour, mark: "귀: 5시간"))
    let wide = NSHostingView(rootView: UsageMeter(usage: usage(8, nil), showing: .fiveHour, mark: "귀: 5시간").fixedSize()).fittingSize
    check(wide.width < usageColumn && abs(fits.right - wide.width) < 1.5, "usage line: a line that fits keeps its full size (\(fits.right) vs \(wide.width))")

    // The numbers keep their room; only the words around them give way, cut in the middle.
    let views = usageLineSource("Aris/private/Claude/ClaudeUsageViews.swift")
    check(views.contains("ViewThatFits(in: .horizontal)") && views.components(separatedBy: "ViewThatFits(in: .horizontal)").count == 3,
          "usage line: both the plan's line and an API key's line take the first size that fits")
    check(views.contains(".foregroundStyle(.gray).lineLimit(1).truncationMode(.middle)")
          && views.contains("UsageLabel(text: ClaudeUsageWords.sessionLabel(), lit: false, scale: scale).truncationMode(.middle)"),
          "usage line: the ring's mark and the session's name are what is cut, in the middle")
    check(views.contains("Text(ClaudeBudget.money(spent)).font(number).foregroundStyle(tint).fixedSize().layoutPriority(3)"),
          "usage line: today's money is never cut")
    let tab = usageLineSource("Aris/private/Claude/ClaudeTabView.swift")
    check(tab.contains(".frame(width: 150)"), "usage line: the column is still 150 points (the width these checks draw in)")
}
