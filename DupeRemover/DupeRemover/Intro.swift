import SwiftUI

/// Shown once, on first launch, and from the ••• menu after that. Real screenshots of
/// the things you wouldn't find by looking at the window.
struct IntroSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0

    #if os(macOS)
    private static let slides = [
        (image: "IntroHover", title: "Hover over a thumbnail to see it bigger"),
        (image: "IntroCompare", title: "Compare photos side by side"),
        (image: "IntroSelect", title: "Select all the extras at once"),
    ]
    #else
    private static let slides = [
        (image: "IntroTouch", title: "Touch and hold a photo to see it bigger"),
        (image: "IntroComparePhone", title: "Compare photos before you delete"),
        (image: "IntroSelectPhone", title: "Select all the extras at once"),
    ]
    #endif

    private var isLast: Bool { page == Self.slides.count - 1 }

    var body: some View {
        VStack(spacing: 14) {
            #if os(macOS)
            // At their natural size, 440 points at most: small enough to take in at a
            // glance, whatever the size of the window.
            Image(Self.slides[page].image)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .frame(width: 472, height: 356)
                .background(Color(white: 0.118))     // the screenshots' own background
                .accessibilityHidden(true)
            #else
            Spacer(minLength: 0)
            Image(Self.slides[page].image)
                .resizable()
                .scaledToFit()      // shrinks on small phones and with large text
                .clipShape(RoundedRectangle(cornerRadius: 24))
                .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(.gray.opacity(0.3)) }
                .frame(maxWidth: 300)
                .padding([.horizontal, .top], 24)
                .accessibilityHidden(true)
            #endif

            Text(Self.slides[page].title)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)

            #if os(iOS)
            Spacer(minLength: 0)
            #endif

            HStack {
                Button("Skip") { dismiss() }
                    .buttonStyle(.borderless)
                    .opacity(isLast ? 0 : 1)
                    .disabled(isLast)
                    .frame(minWidth: 80, alignment: .leading)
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
                .frame(minWidth: 80, alignment: .trailing)
            }
            .padding([.horizontal, .bottom], 16)
        }
        #if os(macOS)
        .frame(width: 472)
        #endif
    }
}
