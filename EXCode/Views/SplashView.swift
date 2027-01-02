import Perception
import SwiftUI

/// The app's icon, for the screens that introduce it.
struct AppMark: View {
    var side: CGFloat = 80

    var body: some View {
        WithPerceptionTracking {
            Image("AppMark")
                .resizable()
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        }
    }
}

/// Over the app for a moment as it opens. It starts as the empty launch screen ends, on the same background.
struct SplashView: View {
    @State private var isShown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 16) {
                AppMark(side: 96)
                Text("EXCode").font(.title.bold())
            }
            .opacity(isShown ? 1 : 0)
            .scaleEffect(isShown || reduceMotion ? 1 : 0.86)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemBackground))
            .ignoresSafeArea()
            .onAppear { withAnimation(.spring(duration: 0.55, bounce: 0.3)) { isShown = true } }
        }
    }
}

/// The splash of the very first launch: the icon swings into place, catches the light, and the name arrives a letter at
/// a time.
struct FirstSplashView: View {
    /// How long it takes to say everything, and a moment to read it.
    static let duration = 3.4

    @State private var isTileShown = false
    @State private var isShining = false
    @State private var isGlowing = false
    @State private var isNamed = false
    @State private var isTaglineShown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let side: CGFloat = 148

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 24) {
                mark
                VStack(spacing: 8) {
                    HStack(spacing: 0) {
                        ForEach(Array("EXCode".enumerated()), id: \.offset) { number, letter in WithPerceptionTracking {
                            Text(String(letter))
                                .opacity(isNamed ? 1 : 0)
                                .offset(y: isNamed || reduceMotion ? 0 : 18)
                                .blur(radius: isNamed || reduceMotion ? 0 : 6)
                                .animation(.spring(duration: 0.5, bounce: 0.35).delay(Double(number) * 0.07), value: isNamed)
 } }
                    }
                    .font(.largeTitle.bold())
                    Text("Code, build and run. All on this device.")
                        .foregroundStyle(.secondary)
                        .opacity(isTaglineShown ? 1 : 0)
                        .offset(y: isTaglineShown || reduceMotion ? 0 : 8)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("EXCode. Code, build and run. All on this device.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemBackground))
            .ignoresSafeArea()
            .task { await play() }
        }
    }

    private var mark: some View {
        ZStack {
            RoundedRectangle(cornerRadius: side / 4)
                .fill(.blue)
                .blur(radius: 48)
                .opacity(isGlowing ? 0.5 : 0)
                .scaleEffect(isGlowing || reduceMotion ? 1.05 : 0.6)
            AppMark(side: side)
                .overlay {
                    // A glint that crosses the icon once.
                    LinearGradient(colors: [.clear, .white.opacity(0.45), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: side * 0.5, height: side * 2)
                        .rotationEffect(.degrees(25))
                        .offset(x: isShining ? side * 1.2 : -side * 1.2)
                        .opacity(reduceMotion ? 0 : 1)
                }
                .mask { AppMark(side: side) }
        }
        .frame(width: side, height: side)
        .scaleEffect(isTileShown || reduceMotion ? 1 : 0.4)
        .rotationEffect(.degrees(isTileShown || reduceMotion ? 0 : -25))
        .opacity(isTileShown ? 1 : 0)
        .accessibilityHidden(true)
    }

    private func play() async {
        withAnimation(.spring(duration: 0.8, bounce: 0.4)) { isTileShown = true }
        try? await Task.sleep(for: .milliseconds(600))
        withAnimation(.easeInOut(duration: 0.9)) { isShining = true }
        try? await Task.sleep(for: .milliseconds(400))
        withAnimation(.smooth(duration: 0.9)) { isGlowing = true }
        isNamed = true
        try? await Task.sleep(for: .milliseconds(700))
        withAnimation(.smooth(duration: 0.6)) { isTaglineShown = true }
    }
}

/// The first window: the launcher, with the splash and then, the first time, the welcome over it.
/// Covers the app while the disk of an earlier version is converted, as nothing in macOS can be used until then.
private struct DiskConversionView: View {
    let progress: Double

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 16) {
                Text("Repairing the macOS Disk").font(.title2.bold())
                ProgressView(value: progress).frame(maxWidth: 360)
                Text("This happens once and keeps your files and Xcode. It can take a while, so keep EXCode open.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemBackground).ignoresSafeArea())
        }
    }
}

struct RootView: View {
    static let welcomed = "welcomed"

    @AppStorage(RootView.welcomed) private var isWelcomed = false
    @State private var showsSplash = true
    /// Until the welcome has been seen through, the longer splash.
    @State private var isFirstLaunch = !UserDefaults.standard.bool(forKey: RootView.welcomed)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        WithPerceptionTracking {
            let isBehind = showsSplash || !isWelcomed
            ZStack {
                LauncherView()
                    // Its keyboard shortcuts stay quiet behind the welcome.
                    .disabled(!isWelcomed)
                    .accessibilityHidden(!isWelcomed)
                    // Only faded: scaled, its sidebar and toolbar lay out again as it grows.
                    .opacity(isBehind ? 0 : 1)
                if !isWelcomed {
                    OnboardingView(isRevealed: !showsSplash) { isWelcomed = true }
                        .transition(.opacity)
                        .zIndex(1)
                }
                if !showsSplash, let progress = MacEngine.shared.conversion {
                    DiskConversionView(progress: progress).zIndex(1.5)
                }
                if showsSplash {
                    Group {
                        if isFirstLaunch { FirstSplashView() } else { SplashView() }
                    }
                    // A tap moves on, for whoever has seen enough.
                    .onTapGesture(perform: reveal)
                    .transition(leaving(to: 1.15))
                    .zIndex(2)
                }
            }
            .background(Color(.systemBackground).ignoresSafeArea())
            .animation(.smooth(duration: 0.55), value: isWelcomed)
            .task {
                try? await Task.sleep(for: .seconds(isFirstLaunch ? FirstSplashView.duration : 1.1))
                reveal()
            }
        }
    }

    private func reveal() {
        withAnimation(.smooth(duration: 0.55)) { showsSplash = false }
    }

    /// Comes in by fading, and leaves by growing past the screen as it fades.
    private func leaving(to scale: CGFloat) -> AnyTransition {
        .asymmetric(insertion: .opacity, removal: reduceMotion ? .opacity : .scale(scale: scale).combined(with: .opacity))
    }
}
