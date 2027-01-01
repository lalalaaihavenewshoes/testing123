import SwiftUI

/// Aurora backdrop in the Frutiger Aero style. Reduced Gloss gives a flat, high-contrast black.
struct AeroBackground: View {
    let reduced: Bool

    var body: some View {
        ZStack {
            if reduced {
                Color.black
            } else {
                LinearGradient(colors: [Color(red: 0.01, green: 0.08, blue: 0.25),
                                        Color(red: 0.00, green: 0.36, blue: 0.52),
                                        Color(red: 0.16, green: 0.50, blue: 0.22)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                GeometryReader { geometry in
                    ribbon(.cyan, geometry.size, y: 0.22, angle: -18)
                    ribbon(Color(red: 0.6, green: 1, blue: 0.3), geometry.size, y: 0.78, angle: -12)
                }
            }
        }
        .ignoresSafeArea()
    }

    private func ribbon(_ color: Color, _ size: CGSize, y: CGFloat, angle: Double) -> some View {
        Ellipse()
            .fill(color.opacity(0.35))
            .frame(width: size.width * 1.5, height: size.height * 0.14)
            .blur(radius: 40)
            .rotationEffect(.degrees(angle))
            .position(x: size.width / 2, y: size.height * y)
    }
}

private struct Glass: ViewModifier {
    let reduced: Bool
    var radius: CGFloat = 20

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if reduced {
            content
                .background(Color(white: 0.1), in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.7), lineWidth: 1))
        } else {
            content
                .background {
                    shape.fill(.ultraThinMaterial)
                    // Specular highlight along the top edge.
                    shape.fill(LinearGradient(stops: [.init(color: .white.opacity(0.35), location: 0),
                                                      .init(color: .white.opacity(0.08), location: 0.45),
                                                      .init(color: .clear, location: 0.5)],
                                              startPoint: .top, endPoint: .bottom))
                }
                .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.8), .white.opacity(0.15)],
                                                           startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 5)
        }
    }
}

extension View {
    func glass(reduced: Bool, radius: CGFloat = 20) -> some View {
        modifier(Glass(reduced: reduced, radius: radius))
    }
}

/// A round glossy button with a caption under it.
struct OrbButton: View {
    let title: String
    let icon: String
    var tint = Color.cyan
    let reduced: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    Circle().fill(reduced ? AnyShapeStyle(Color(white: 0.18))
                        : AnyShapeStyle(RadialGradient(colors: [tint, tint.opacity(0.35)],
                                                       center: .bottom, startRadius: 2, endRadius: 48)))
                    if !reduced {
                        Ellipse()
                            .fill(LinearGradient(colors: [.white.opacity(0.75), .clear],
                                                 startPoint: .top, endPoint: .bottom))
                            .frame(width: 36, height: 22)
                            .offset(y: -13)
                    }
                    Circle().strokeBorder(.white.opacity(0.6), lineWidth: 1)
                    Image(systemName: icon).font(.title2.bold()).foregroundStyle(.white)
                }
                .frame(width: 54, height: 54)
                .shadow(color: reduced ? .clear : tint.opacity(0.6), radius: 8)
                Text(title).font(.caption.bold()).foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }
}
