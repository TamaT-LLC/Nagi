import SwiftUI

struct StartPage: View {
    @ObservedObject var browser: Browser
    @State private var input = ""
    var theme: Palette { browser.space.palette }
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Landscape(palette: theme)
                VStack(spacing: 0) {
                    TimelineView(.everyMinute) { clock in
                        VStack(spacing: 3) {
                            Text(clock.date, format: .dateTime.month().day().weekday(.wide))
                                .font(.system(size: 14, weight: .medium)).tracking(1)
                                .environment(\.locale, Locale(identifier: "ja_JP"))
                            Text(clock.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                                .environment(\.locale, Locale(identifier: "ja_JP"))
                                .font(
                                    .system(
                                        size: min(88, geo.size.height * 0.116), weight: .light, design: .rounded)
                                )
                                .monospacedDigit()
                        }
                    }
                    .padding(.bottom, 26)
                    QuickOpen(browser: browser, input: $input)
                        .frame(maxWidth: min(510, geo.size.width - 92))
                }
                .foregroundStyle(theme.ink)
                .position(x: geo.size.width / 2, y: geo.size.height * 0.383)
                VStack {
                    Spacer()
                    HStack(spacing: 7) {
                        Image(systemName: theme.symbol)
                        Text(browser.space.name).lineLimit(1)
                    }.font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(theme.ink.opacity(0.32), in: Capsule())
                        .padding(.bottom, 23)
                }
            }
        }
    }
}
