import SwiftUI

// MARK: - 3-Tier Material & Surface Hierarchy

enum BentoCardElevation {
    case standard
    case hero
}

/// Pure GPU atmospheric window canvas behind elevated cards and the macOS Liquid Glass toolbar.
struct AtmosphericCanvasView: View {
    let isGuarding: Bool
    let hasClaimable: Bool

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        LinearGradient(
            colors: gradientColors,
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }

    private var gradientColors: [Color] {
        if scheme == .dark {
            let topTint: Color = hasClaimable
                ? Color(red: 0.110, green: 0.082, blue: 0.063) // #1C1510
                : (isGuarding ? Color(red: 0.055, green: 0.102, blue: 0.114) : Color(red: 0.063, green: 0.075, blue: 0.102))
            return [topTint, Color(red: 0.043, green: 0.055, blue: 0.078)] // -> #0B0E14
        } else {
            let topTint: Color = hasClaimable
                ? Color(red: 0.965, green: 0.933, blue: 0.898) // #F6EEE5
                : (isGuarding ? Color(red: 0.898, green: 0.949, blue: 0.933) : Color(red: 0.914, green: 0.933, blue: 0.965))
            return [topTint, Color(red: 0.882, green: 0.906, blue: 0.941)] // -> #E1E7F0
        }
    }
}

extension View {
    /// Clean elevated bento card surface with analytical shape shadows and optional top ambient wash for the hero card.
    func bentoCard(
        cornerRadius: CGFloat = 18,
        elevation: BentoCardElevation = .standard,
        accentTint: Color? = nil
    ) -> some View {
        modifier(BentoCardSurfaceModifier(
            cornerRadius: cornerRadius,
            elevation: elevation,
            accentTint: accentTint
        ))
    }

    /// Recessed inner container surface for control wells and grouped metrics inside cards.
    func insetWell(cornerRadius: CGFloat = 13) -> some View {
        modifier(InsetWellModifier(cornerRadius: cornerRadius))
    }

    /// Standard crisp action button without live CABackdropLayer refraction inside scrolling content.
    @ViewBuilder
    func dashboardActionButton(prominent: Bool = false, tint: Color? = nil) -> some View {
        if prominent {
            self.buttonStyle(.borderedProminent).tint(tint)
        } else {
            self.buttonStyle(.bordered).tint(tint)
        }
    }
}

extension ToolbarContent {
    @ToolbarContentBuilder
    func adaptiveSharedBackgroundHidden() -> some ToolbarContent {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self.sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

private struct BentoCardSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    let elevation: BentoCardElevation
    let accentTint: Color?
    @Environment(\.colorScheme) private var scheme

    private var fillColor: Color {
        if scheme == .dark {
            return elevation == .hero
                ? Color(red: 0.114, green: 0.137, blue: 0.188) // #1D2330
                : Color(red: 0.098, green: 0.118, blue: 0.165) // #191E2A
        } else {
            return Color.white
        }
    }

    private var borderColor: Color {
        scheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.08)
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isHero = elevation == .hero

        return content
            .background {
                ZStack {
                    shape
                        .fill(fillColor)
                        .shadow(
                            color: Color.black.opacity(scheme == .dark ? (isHero ? 0.32 : 0.24) : (isHero ? 0.075 : 0.055)),
                            radius: isHero ? (scheme == .dark ? 16 : 14) : (scheme == .dark ? 10 : 8),
                            x: 0,
                            y: isHero ? (scheme == .dark ? 6 : 5) : (scheme == .dark ? 3 : 2.5)
                        )
                        .shadow(
                            color: Color.black.opacity(scheme == .dark ? 0 : (isHero ? 0.055 : 0.04)),
                            radius: isHero ? 2 : 1.5,
                            x: 0,
                            y: isHero ? 1 : 0.5
                        )

                    if isHero, let accentTint {
                        shape
                            .fill(
                                LinearGradient(
                                    colors: [
                                        accentTint.opacity(scheme == .dark ? 0.12 : 0.065),
                                        accentTint.opacity(0.0),
                                    ],
                                    startPoint: .top,
                                    endPoint: UnitPoint(x: 0.5, y: 0.42)
                                )
                            )
                            .allowsHitTesting(false)
                    }
                }
            }
            .overlay {
                shape
                    .strokeBorder(borderColor, lineWidth: isHero ? 1 : 0.75)
            }
    }
}

private struct InsetWellModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return content
            .background(
                scheme == .dark
                    ? Color.white.opacity(0.045)
                    : Color(red: 0.953, green: 0.962, blue: 0.978),
                in: shape
            )
            .overlay {
                shape.strokeBorder(
                    scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.065),
                    lineWidth: 0.75
                )
            }
    }
}
