import SwiftUI

/// Green when the phone has no network (airplane mode), orange otherwise.
struct OfflineBadge: View {
    @Environment(NetworkMonitor.self) private var net

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: net.isOffline ? "airplane" : "wifi")
            Text(net.isOffline ? "Offline" : "Online")
        }
            .font(.caption.weight(.semibold))
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(net.isOffline ? .green : .orange)
            .background((net.isOffline ? Color.green : Color.orange).opacity(0.15), in: .capsule)
            .accessibilityLabel(net.isOffline ? "Offline. Nothing leaves this phone." : "Network is on")
    }
}

struct SpeakerAvatar: View {
    let speaker: Speaker
    var size: CGFloat = 28

    var body: some View {
        Text(speaker.initials)
            .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(speaker.color.gradient, in: .circle)
            .accessibilityHidden(true)
    }
}

/// One transcript line: avatar, name, time, text.
struct TranscriptRow: View {
    let speaker: Speaker
    let text: String
    let time: TimeInterval?
    var isVolatile = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            SpeakerAvatar(speaker: speaker)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(speaker.name).font(.subheadline.weight(.semibold)).foregroundStyle(speaker.color)
                    if let time {
                        Text(time.clock).font(.caption).monospacedDigit().foregroundStyle(.tertiary)
                    }
                }
                Text(text)
                    .font(.body)
                    .foregroundStyle(isVolatile ? .secondary : .primary)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
    }
}

/// Icon and text with a tight gap. List rows widen the gap of a plain Label.
struct Tag: View {
    let text: String
    let icon: String
    init(_ text: String, systemImage: String) { self.text = text; self.icon = systemImage }

    var body: some View {
        HStack(spacing: 4) { Image(systemName: icon); Text(text) }
    }
}

/// Live level meter, like Voice Memos.
struct Waveform: View {
    let levels: [Float]
    var color: Color = .red

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(levels.indices, id: \.self) { i in
                Capsule()
                    .fill(color.opacity(0.35 + 0.65 * Double(i) / Double(max(levels.count, 1))))
                    .frame(width: 3, height: max(3, CGFloat(levels[i]) * 36))
            }
        }
        .frame(height: 40)
        .animation(.easeOut(duration: 0.08), value: levels)
        .accessibilityHidden(true)
    }
}
