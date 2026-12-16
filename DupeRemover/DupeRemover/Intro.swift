#if os(macOS)
import SwiftUI

/// Shown once, on first launch, and from the ••• menu after that. Real screenshots of
/// the things you wouldn't find by looking at the window.
struct IntroSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0

    private static let slides = [
        (image: "IntroHover", title: "Hover over a thumbnail to see it bigger"),
        (image: "IntroCompare", title: "Compare photos side by side"),
        (image: "IntroSelect", title: "Select all the extras at once"),
    ]

    private var isLast: Bool { page == Self.slides.count - 1 }

    var body: some View {
        VStack(spacing: 14) {
            // At their natural size, 440 points at most: small enough to take in at a
            // glance, whatever the size of the window.
            Image(Self.slides[page].image)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .frame(width: 472, height: 356)
                .background(Color(white: 0.118))     // the screenshots' own background
                .accessibilityHidden(true)

            Text(Self.slides[page].title)
                .font(.title3.weight(.semibold))

            HStack {
                Button("Skip") { dismiss() }
                    .buttonStyle(.borderless)
                    .opacity(isLast ? 0 : 1)
                    .disabled(isLast)
                    .frame(width: 80, alignment: .leading)
                Spacer()
                HStack(spacing: 7) {
                    ForEach(Self.slides.indices, id: \.self) { index in
                        Circle()
                            .fill(index == page ? Color.accentColor : Color.secondary.opacity(0.3))
                            .frame(width: 7, height: 7)
                    }
                }
                .accessibilityHidden(true)
                Spacer()
                Button(isLast ? "Start" : "Next") {
                    if isLast { dismiss() } else { page += 1 }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .frame(width: 80, alignment: .trailing)
            }
            .padding([.horizontal, .bottom], 16)
        }
        .frame(width: 472)
    }
}
#endif
