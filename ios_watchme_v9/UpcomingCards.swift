//
//  UpcomingCards.swift
//  ios_watchme_v9
//
//  What a day will show, before it has anything to show: the same cards in the same order as DayContentView, empty
//  and faint, each saying what will come there (2026-12-29 owner: an empty page should tell what it is for).
//

import SwiftUI

enum UpcomingCard: CaseIterable {
    case timeline, summary, events, communication, people

    var title: String {
        switch self {
        case .timeline: return "タイムライン"
        case .summary: return "この日の要約"
        case .events: return "この日の出来事"
        case .communication: return "この日のコミュニケーション"
        case .people: return "検出された人物"
        }
    }

    var note: String {
        switch self {
        case .timeline: return "録音すると、ここに1分ごとの音声イベントが表示されます。"
        case .summary: return "分析が終わると、会話の内容がここに短くまとまります。"
        case .events: return "褒める・促す などのやりとりや、笑い声が聞こえると、ここに回数が表示されます。"
        case .communication: return "誰から誰への言葉かが分かると、ここに表示されます。"
        case .people: return "人物が検出されると、ここに表示されます。"
        }
    }
}

struct UpcomingCardView: View {
    let card: UpcomingCard
    private let faint = Color.white.opacity(0.07)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(card.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(Color(white: 0.7))
            shape.accessibilityHidden(true)
            Text(card.note)
                .font(.system(size: 13))
                .foregroundColor(Color(white: 0.55))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .detailCard()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var shape: some View {
        switch card {
        case .timeline: chart
        case .summary:
            VStack(alignment: .leading, spacing: 8) { line(1); line(0.9); line(0.55) }
        case .events:
            VStack(spacing: 10) { ForEach([1, 0.62, 0.35], id: \.self) { share in row(mark: RoundedRectangle(cornerRadius: 3), name: 72, share: share) } }
        case .communication:
            VStack(spacing: 10) { ForEach([0.6, 0.45], id: \.self) { share in row(mark: RoundedRectangle(cornerRadius: 3), name: 0, share: share) } }
        case .people:
            VStack(spacing: 10) { ForEach([0.4, 0.3], id: \.self) { share in row(mark: Circle(), name: 0, share: share) } }
        }
    }

    private func line(_ share: CGFloat) -> some View {
        GeometryReader { geometry in Capsule().fill(faint).frame(width: geometry.size.width * share) }.frame(height: 10)
    }

    private func row<Mark: Shape>(mark: Mark, name: CGFloat, share: CGFloat) -> some View {
        HStack(spacing: 10) {
            mark.fill(faint).frame(width: 16, height: 16)
            if name > 0 { Capsule().fill(faint).frame(width: name, height: 10) }
            line(share)
        }
    }

    /// Five minutes of the timeline, without colours: nothing here is a result.
    private var chart: some View {
        Canvas { context, size in
            let place = size.width / 5, middle = size.height * 0.52
            for i in 0...5 {
                let x = min(max(CGFloat(i) * place, 0.5), size.width - 0.5)
                context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) },
                               with: .color(.white.opacity(0.05)))
            }
            for (i, bar) in [(0.45, 0.0), (0.75, 0.2), (0.0, 0.4), (0.6, 0.0), (0.3, 0.25)].enumerated() {
                let x = (CGFloat(i) + 0.5) * place - 17
                let up = middle * bar.0, down = (size.height - middle) * bar.1
                if up > 0 { context.fill(Path(roundedRect: CGRect(x: x, y: middle - up, width: 34, height: up), cornerRadius: 3), with: .color(faint)) }
                if down > 0 { context.fill(Path(roundedRect: CGRect(x: x, y: middle + 1, width: 34, height: down), cornerRadius: 3), with: .color(faint)) }
            }
            context.stroke(Path { $0.move(to: CGPoint(x: 0, y: middle)); $0.addLine(to: CGPoint(x: size.width, y: middle)) },
                           with: .color(.white.opacity(0.25)))
        }
        .frame(height: 130)
    }
}
