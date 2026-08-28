//
//  FocusTimerView.swift
//  Focus Timer — "High-Level UI" Edition
//
//  A Pomodoro-style focus timer with a breathing progress ring,
//  session presets, ambient background, and streak tracking.
//
//  Requires iOS 16+
//

import SwiftUI

// MARK: - Models

enum SessionType: String, CaseIterable, Identifiable {
    case focus = "Focus"
    case shortBreak = "Short Break"
    case longBreak = "Long Break"

    var id: String { rawValue }

    var duration: TimeInterval {
        switch self {
        case .focus: return 25 * 60
        case .shortBreak: return 5 * 60
        case .longBreak: return 15 * 60
        }
    }

    var color: Color {
        switch self {
        case .focus: return .orange
        case .shortBreak: return .mint
        case .longBreak: return .indigo
        }
    }

    var icon: String {
        switch self {
        case .focus: return "brain.head.profile"
        case .shortBreak: return "cup.and.saucer.fill"
        case .longBreak: return "bed.double.fill"
        }
    }
}

struct CompletedSession: Identifiable {
    let id = UUID()
    let type: SessionType
    let completedAt: Date
}

// MARK: - Focus Timer View

struct FocusTimerView: View {

    // Timer state
    @State private var sessionType: SessionType = .focus
    @State private var timeRemaining: TimeInterval = SessionType.focus.duration
    @State private var isRunning = false
    @State private var timer: Timer?
    @State private var breathe = false

    // History / stats
    @State private var completedSessions: [CompletedSession] = []
    @State private var streak = 3

    // Presets sheet
    @State private var showingCustomizer = false
    @State private var customMinutes: Double = 25

    private var progress: Double {
        1 - (timeRemaining / sessionType.duration)
    }

    private var timeString: String {
        let minutes = Int(timeRemaining) / 60
        let seconds = Int(timeRemaining) % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    var body: some View {
        ZStack {
            backgroundView

            ScrollView(showsIndicators: false) {
                VStack(spacing: 28) {
                    header

                    sessionPicker

                    ringView
                        .padding(.top, 12)

                    controls

                    streakCard

                    historySection
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 40)
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) {
                breathe = true
            }
        }
        .onDisappear { timer?.invalidate() }
        .sheet(isPresented: $showingCustomizer) {
            customizerSheet
        }
    }

    // MARK: - Background

    private var backgroundView: some View {
        ZStack {
            LinearGradient(
                colors: [Color.black, sessionType.color.opacity(0.15), Color.black],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            Circle()
                .fill(sessionType.color.opacity(0.25))
                .frame(width: 320, height: 320)
                .blur(radius: 100)
                .offset(y: breathe ? -260 : -300)
                .animation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true), value: breathe)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(greeting)
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundColor(.gray)
                Text("Focus Timer")
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .foregroundColor(.white)
            }
            Spacer()

            Button {
                customMinutes = sessionType.duration / 60
                showingCustomizer = true
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.body.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(12)
                    .background(.ultraThinMaterial)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 1))
            }
        }
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 0..<12: return "Good morning ☀️"
        case 12..<17: return "Good afternoon 🌤️"
        default: return "Good evening 🌙"
        }
    }

    // MARK: - Session Picker

    private var sessionPicker: some View {
        HStack(spacing: 8) {
            ForEach(SessionType.allCases) { type in
                let isSelected = type == sessionType
                HStack(spacing: 6) {
                    Image(systemName: type.icon)
                        .font(.caption)
                    Text(type.rawValue)
                        .font(.system(.footnote, design: .rounded).weight(.semibold))
                }
                .foregroundColor(isSelected ? .black : .white.opacity(0.7))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(Color.white)
                            .matchedGeometryEffect(id: "sessionPill", in: pickerNamespace)
                    }
                }
                .onTapGesture {
                    guard !isRunning else { return }
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) {
                        sessionType = type
                        timeRemaining = type.duration
                    }
                    UISelectionFeedbackGenerator().selectionChanged()
                }
            }
        }
        .padding(6)
        .background(.ultraThinMaterial)
        .clipShape(Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.1), lineWidth: 1))
        .opacity(isRunning ? 0.5 : 1)
    }

    @Namespace private var pickerNamespace

    // MARK: - Ring

    private var ringView: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.08), lineWidth: 18)

            Circle()
                .trim(from: 0, to: progress)
                .stroke(
                    AngularGradient(
                        colors: [sessionType.color.opacity(0.4), sessionType.color, sessionType.color.opacity(0.9)],
                        center: .center
                    ),
                    style: StrokeStyle(lineWidth: 18, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 1), value: progress)
                .shadow(color: sessionType.color.opacity(0.6), radius: 12)

            // Pulsing dot at progress head
            GeometryReader { geo in
                let dotPosition: CGPoint = ringDotPosition(in: geo.size, progress: progress)
                Circle()
                    .fill(Color.white)
                    .frame(width: 14, height: 14)
                    .shadow(color: sessionType.color, radius: 8)
                    .position(dotPosition)
                    .opacity(isRunning ? 1 : 0)
            }

            VStack(spacing: 8) {
                Image(systemName: sessionType.icon)
                    .font(.title2)
                    .foregroundColor(sessionType.color)

                Text(timeString)
                    .font(.system(size: 52, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .monospacedDigit()
                    .contentTransition(.numericText())

                Text(isRunning ? "Stay focused" : "Ready when you are")
                    .font(.system(.footnote, design: .rounded))
                    .foregroundColor(.gray)
            }
        }
        .frame(width: 260, height: 260)
        .scaleEffect(breathe && !isRunning ? 1.02 : 1.0)
    }

    // MARK: - Controls

    private var controls: some View {
        HStack(spacing: 20) {
            Button {
                reset()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.title3.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(width: 56, height: 56)
                    .background(.ultraThinMaterial)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 1))
            }

            Button {
                toggleRunning()
            } label: {
                Image(systemName: isRunning ? "pause.fill" : "play.fill")
                    .font(.title.weight(.bold))
                    .foregroundColor(.black)
                    .frame(width: 84, height: 84)
                    .background(sessionType.color.gradient)
                    .clipShape(Circle())
                    .shadow(color: sessionType.color.opacity(0.5), radius: 18, y: 8)
            }
            .scaleEffect(isRunning ? 1.0 : 1.0)

            Button {
                skip()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(width: 56, height: 56)
                    .background(.ultraThinMaterial)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 1))
            }
        }
    }

    // MARK: - Streak Card

    private var streakCard: some View {
        HStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(Color.orange.gradient)
                    .frame(width: 48, height: 48)
                Image(systemName: "flame.fill")
                    .foregroundColor(.white)
                    .font(.title3)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("\(streak)-day streak")
                    .font(.system(.subheadline, design: .rounded).weight(.bold))
                    .foregroundColor(.white)
                Text("Keep it going — you've got this")
                    .font(.system(.caption, design: .rounded))
                    .foregroundColor(.gray)
            }

            Spacer()

            Text(focusSessionsTodayCount)
                .font(.system(.title3, design: .rounded).weight(.heavy))
                .foregroundColor(.white)
            Text("today")
                .font(.system(.caption2, design: .rounded))
                .foregroundColor(.gray)
        }
        .padding(16)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.white.opacity(0.1), lineWidth: 1)
        )
    }

    /// Number of completed focus sessions today, precomputed so the Text view
    /// above doesn't force the type-checker to resolve filter+count inline.
    private var focusSessionsTodayCount: String {
        let count: Int = completedSessions.filter { $0.type == .focus }.count
        return String(count)
    }

    // MARK: - History

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Today's Sessions")
                .font(.system(.headline, design: .rounded))
                .foregroundColor(.white)

            if completedSessions.isEmpty {
                HStack {
                    Spacer()
                    VStack(spacing: 8) {
                        Image(systemName: "moon.zzz.fill")
                            .font(.title2)
                            .foregroundColor(.gray)
                        Text("No sessions yet — start your first focus block")
                            .font(.system(.footnote, design: .rounded))
                            .foregroundColor(.gray)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.vertical, 20)
                    Spacer()
                }
            } else {
                VStack(spacing: 10) {
                    ForEach(completedSessions.reversed()) { session in
                        HStack(spacing: 12) {
                            Image(systemName: session.type.icon)
                                .foregroundColor(session.type.color)
                                .frame(width: 32, height: 32)
                                .background(session.type.color.opacity(0.15))
                                .clipShape(Circle())

                            Text(session.type.rawValue)
                                .font(.system(.subheadline, design: .rounded))
                                .foregroundColor(.white)

                            Spacer()

                            Text(session.completedAt, style: .time)
                                .font(.system(.caption, design: .rounded))
                                .foregroundColor(.gray)
                        }
                        .padding(12)
                        .background(.ultraThinMaterial)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color.white.opacity(0.08), lineWidth: 1)
                        )
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
            }
        }
    }

    // MARK: - Customizer Sheet

    private var customizerSheet: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                VStack(spacing: 28) {
                    Text("\(Int(customMinutes)) min")
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .monospacedDigit()

                    Slider(value: $customMinutes, in: 5...60, step: 5)
                        .tint(sessionType.color)
                        .padding(.horizontal, 32)

                    Button {
                        timeRemaining = customMinutes * 60
                        showingCustomizer = false
                    } label: {
                        Text("Set Duration")
                            .font(.system(.headline, design: .rounded))
                            .foregroundColor(.black)
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .padding(.horizontal, 32)
                }
                .padding(.top, 40)
            }
            .navigationTitle("Custom Duration")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { showingCustomizer = false }
                        .foregroundColor(.white)
                }
            }
        }
        .presentationDetents([.height(320)])
        .presentationBackground(.black)
    }

    // MARK: - Helpers

    /// Computes the point on the ring circumference for the given progress.
    /// Pulled out of the view builder (with explicit types) so the compiler
    /// doesn't have to type-check trig + generic modifiers in one expression.
    private func ringDotPosition(in size: CGSize, progress: Double) -> CGPoint {
        let radius: Double = Double(size.width) / 2 - 9
        let center: Double = Double(size.width) / 2
        let angle: Double = 2 * .pi * progress - .pi / 2
        let x: Double = center + radius * cos(angle)
        let y: Double = center + radius * sin(angle)
        return CGPoint(x: x, y: y)
    }

    // MARK: - Logic

    private func toggleRunning() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        isRunning.toggle()

        if isRunning {
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                if timeRemaining > 0 {
                    withAnimation { timeRemaining -= 1 }
                } else {
                    completeSession()
                }
            }
        } else {
            timer?.invalidate()
        }
    }

    private func reset() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        timer?.invalidate()
        isRunning = false
        withAnimation { timeRemaining = sessionType.duration }
    }

    private func skip() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        completeSession(auto: false)
    }

    private func completeSession(auto: Bool = true) {
        timer?.invalidate()
        isRunning = false

        if auto {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            withAnimation(.spring(response: 0.5, dampingFraction: 0.7)) {
                completedSessions.append(CompletedSession(type: sessionType, completedAt: Date()))
            }
        }

        withAnimation { timeRemaining = sessionType.duration }
    }
}
