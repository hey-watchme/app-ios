//
//  AuthFlowView.swift
//  ios_watchme_v9
//
//  Onboarding for new visitors: four white pages drawn in SwiftUI, after the design adopted on 2026-11-19
//  (assets/01_オンボーディング/採用案, the green four-screen mock), brought up to the app of 2026-12: the voice is
//  read as words x tone, the timeline shows warm and hard moments. When it ends they enter sample mode
//  directly (no account is created); signing up comes later from the sample-mode banner.
//

import Charts
import SwiftUI

struct AuthFlowView: View {
    /// Called when the visitor finishes or skips the onboarding.
    let onFinish: () -> Void

    @State private var currentPage = 0
    private let pageCount = 4

    private var isLastPage: Bool { currentPage == pageCount - 1 }

    var body: some View {
        VStack(spacing: 0) {
            header
            TabView(selection: $currentPage) {
                OnboardingMeasurePage().tag(0)
                OnboardingInputPage().tag(1)
                OnboardingMomentsPage().tag(2)
                OnboardingChangePage().tag(3)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            footer
        }
        .background(Color.white.ignoresSafeArea())
        .preferredColorScheme(.light)
    }

    private var header: some View {
        HStack(spacing: 16) {
            Image("WatchMeLogo")
                .resizable()
                .scaledToFit()
                .frame(height: 22)
            Rectangle()
                .fill(Onboarding.ink)
                .frame(height: 1)
            Button("スキップ", action: onFinish)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(Onboarding.ink.opacity(0.55))
                .opacity(isLastPage ? 0 : 1)
                .disabled(isLastPage)
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private var footer: some View {
        HStack {
            HStack(spacing: 8) {
                ForEach(0..<pageCount, id: \.self) { index in
                    Circle()
                        .strokeBorder(index == currentPage ? Onboarding.green : Onboarding.ink.opacity(0.3), lineWidth: 1.5)
                        .background(Circle().fill(index == currentPage ? Onboarding.green : .clear))
                        .frame(width: 10, height: 10)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("\(pageCount) ページ中 \(currentPage + 1) ページ目")
            Spacer()
            Button {
                if isLastPage {
                    onFinish()
                } else {
                    withAnimation { currentPage += 1 }
                }
            } label: {
                HStack(spacing: 10) {
                    Text(isLastPage ? "今すぐ始める" : "次へ")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .bold))
                }
                .font(.system(size: 17, weight: .bold))
                .foregroundColor(.white)
                .padding(.horizontal, 28)
                .frame(height: 52)
                .background(Capsule().fill(Onboarding.greenDark))
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 16)
    }
}

// MARK: - Look

private enum Onboarding {
    static let ink = Color(red: 0.1, green: 0.1, blue: 0.1)
    static let green = Color(red: 0.0, green: 0.67, blue: 0.38)  // #01AC61, the mock's green
    static let greenDark = Color(red: 0.05, green: 0.45, blue: 0.24)

    /// Every page's headline: two lines, one fixed size (no shrinking to fit, so all four match). 38 pt keeps
    /// the longest line (出来事が見える。) on one line on the narrowest iPhone.
    static func headline(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 38, weight: .black))
            .foregroundColor(ink)
            .lineSpacing(2)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The short black bar under the headline.
    static var accentBar: some View {
        Rectangle().fill(ink).frame(width: 3, height: 40)
    }
}

/// The green hill behind a photo: a wavy top edge, flat to the bottom.
private struct GreenHill: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.42))
        path.addCurve(to: CGPoint(x: rect.maxX * 0.62, y: rect.minY + rect.height * 0.12),
                      control1: CGPoint(x: rect.maxX * 0.22, y: rect.minY + rect.height * 0.46),
                      control2: CGPoint(x: rect.maxX * 0.38, y: rect.minY + rect.height * 0.14))
        path.addCurve(to: CGPoint(x: rect.maxX, y: rect.minY),
                      control1: CGPoint(x: rect.maxX * 0.82, y: rect.minY + rect.height * 0.10),
                      control2: CGPoint(x: rect.maxX * 0.92, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// A photo standing on the green hill, filling the rest of the page down to the footer. The photo is as wide
/// as the screen, so the cut-out edges of the people (shoulders, arms) are at the screen's edges and never
/// show; when the page is short it is cut at the bottom, never at the heads.
private struct PhotoOnHill: View {
    let image: String
    /// Where the photo starts, as a share of the area: the hill shows above the heads.
    var top: CGFloat = 0.12

    var body: some View {
        GeometryReader { geometry in
            let size = UIImage(named: image)?.size ?? CGSize(width: 1, height: 1)
            let photoHeight = geometry.size.width * size.height / size.width
            // A tall page: the photo stands on the bottom edge (its own cut-off bottom never shows).
            // A short one: it starts at `top` and is cut at the bottom.
            let photoTop = max(geometry.size.height * top, geometry.size.height - photoHeight)
            ZStack(alignment: .top) {
                GreenHill().fill(Onboarding.green)
                Image(image)
                    .resizable()
                    .frame(width: geometry.size.width, height: photoHeight)
                    .padding(.top, photoTop)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            .clipped()
        }
        .accessibilityHidden(true)
    }
}

/// A voice waveform, the same every time.
private struct Waveform: View {
    var color: Color = Onboarding.green
    var height: CGFloat = 90
    private static let levels: [CGFloat] = [0.1, 0.18, 0.12, 0.3, 0.5, 0.35, 0.7, 0.45, 0.25, 0.12, 0.08, 0.2, 0.4, 0.62, 0.9,
                                            0.55, 0.3, 0.15, 0.1, 0.22, 0.48, 0.75, 1.0, 0.6, 0.38, 0.2, 0.12, 0.3, 0.52, 0.34,
                                            0.18, 0.1, 0.16, 0.42, 0.66, 0.4, 0.22, 0.12, 0.08, 0.14]

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(Self.levels.indices, id: \.self) { index in
                Capsule()
                    .fill(color)
                    .frame(maxWidth: 4)
                    .frame(height: max(6, height * Self.levels[index]))
            }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }
}

// MARK: - Pages

/// 1. こころを測ろう
private struct OnboardingMeasurePage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Onboarding.headline("こころを\n測ろう")
                .padding(.horizontal, 24)
                .padding(.top, 16)
            Onboarding.accentBar
                .padding(.horizontal, 24)
            PhotoOnHill(image: "onboarding-photo-listening")
        }
    }
}

/// 2. What is read from the voice
private struct OnboardingInputPage: View {
    private let rows = [
        ("言葉", "誰が・何を言ったか"),
        ("声", "高さ・強さ・揺らぎ"),
        ("まわりの音", "笑い声・泣き声・生活音"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Onboarding.headline("音声を\n入力すると、")
                .padding(.top, 16)
            HStack(alignment: .center, spacing: 16) {
                Onboarding.accentBar
                Waveform()
            }
            .padding(.vertical, 28)
            VStack(spacing: 0) {
                Divider().overlay(Onboarding.ink)
                ForEach(rows, id: \.0) { row in
                    HStack(spacing: 14) {
                        Text(row.0)
                            .font(.system(size: 19, weight: .heavy))
                            .frame(width: 110, alignment: .leading)
                        Rectangle().fill(Onboarding.ink.opacity(0.4)).frame(width: 1, height: 20)
                        Text(row.1)
                            .font(.system(size: 15))
                        Spacer(minLength: 0)
                    }
                    .foregroundColor(Onboarding.ink)
                    .padding(.vertical, 16)
                    Divider().overlay(Onboarding.ink.opacity(0.5))
                }
            }
            HStack(alignment: .top, spacing: 12) {
                Rectangle().fill(Onboarding.ink).frame(width: 2, height: 46)
                Text("言葉と声から、その場の雰囲気を読み取ります。")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(Onboarding.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 28)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
    }
}

/// 3. Moments found in the conversation
private struct OnboardingMomentsPage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Onboarding.headline("会話から、\n出来事が見える。")
                .padding(.horizontal, 24)
                .padding(.top, 16)
            VStack(spacing: 0) {
                callout(time: "00:12", words: "ひとりでできたね", mood: "褒める")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 28)
                connector.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 88)
                Waveform(height: 64)
                connector.frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 88)
                callout(time: "00:18", words: "早く着替えて", mood: "促す")
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 28)
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)
            PhotoOnHill(image: "onboarding-photo-laughing", top: 0.03)
                .padding(.top, 8)
        }
    }

    private var connector: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Onboarding.ink).frame(width: 1.5, height: 14)
            Circle()
                .strokeBorder(Onboarding.green, lineWidth: 3)
                .background(Circle().fill(.white))
                .frame(width: 14, height: 14)
        }
        .frame(width: 14)
    }

    private func callout(time: String, words: String, mood: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(time).font(.system(size: 14, weight: .bold).monospacedDigit())
                Text(words).font(.system(size: 15, weight: .bold))
            }
            Text(mood).font(.system(size: 12)).foregroundColor(Onboarding.ink.opacity(0.7))
        }
        .foregroundColor(Onboarding.ink)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(.white))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Onboarding.ink, lineWidth: 1.2))
    }
}

/// 4. How it changes over the days
private struct OnboardingChangePage: View {
    private let days = ["月", "火", "水", "木", "金", "土", "日"]
    private let warm = [6, 8, 7, 10, 11, 14, 13]
    private let hard = [9, 11, 8, 7, 8, 5, 4]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Onboarding.headline("心の変化が\n見える")
                .padding(.top, 16)
            chart(title: "ポジティブな場面", values: warm, color: Onboarding.green)
                .padding(.top, 28)
            chart(title: "ネガティブな場面", values: hard, color: Onboarding.ink)
                .padding(.top, 24)
            Text("毎日の記録を重ねると、家族のやりとりの移り変わりが見えてきます。")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(Onboarding.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 24)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
    }

    private func chart(title: String, values: [Int], color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(title).font(.system(size: 17, weight: .heavy))
                Text("（回）").font(.system(size: 12, weight: .medium))
            }
            .foregroundColor(Onboarding.ink)
            Chart(Array(values.enumerated()), id: \.offset) { item in
                LineMark(x: .value("曜日", days[item.offset]), y: .value("回数", item.element))
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 2.5))
                PointMark(x: .value("曜日", days[item.offset]), y: .value("回数", item.element))
                    .symbol {
                        Circle().strokeBorder(color, lineWidth: 2.5).background(Circle().fill(.white)).frame(width: 10, height: 10)
                    }
            }
            .chartYScale(domain: 0...16)
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, 5, 10, 15]) { _ in
                    AxisGridLine().foregroundStyle(Onboarding.ink.opacity(0.15))
                    AxisValueLabel().foregroundStyle(Onboarding.ink)
                }
            }
            .chartXAxis {
                AxisMarks { _ in
                    AxisValueLabel().foregroundStyle(Onboarding.ink)
                }
            }
            .frame(height: 120)
            .accessibilityLabel("\(title)の週の推移の例")
        }
    }
}

#Preview {
    AuthFlowView(onFinish: {})
}
