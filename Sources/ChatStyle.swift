import SwiftUI

enum ChatTheme: String, CaseIterable, Identifiable {
    case fitTok = "FitTok", cyber = "Cyber Punk", aesthetic = "Aesthetic", dark = "Dark"
    var id: Self { self }
    var scheme: ColorScheme { self == .cyber || self == .dark ? .dark : .light }
    var paint: ChatPaint {
        switch self {
        case .fitTok:
            ChatPaint(top: 0xF7FAF4, bottom: 0xE6F1E7, surface: 0xFFFFFF, text: 0x15291F,
                      accent: 0x245C40, start: 0x25573D, end: 0x132D22, outgoing: 0xFFFFFF)
        case .cyber:
            ChatPaint(top: 0x110E2A, bottom: 0x21103A, surface: 0x2C2346, text: 0xFAF6FF,
                      accent: 0x63FBEE, start: 0x7431DD, end: 0xB42388, outgoing: 0xFFFFFF)
        case .aesthetic:
            ChatPaint(top: 0xFAE8EB, bottom: 0xEDE5FA, surface: 0xFFFDFB, text: 0x432840,
                      accent: 0x883C64, start: 0xA43D66, end: 0x744284, outgoing: 0xFFFFFF)
        case .dark:
            ChatPaint(top: 0x101314, bottom: 0x101516, surface: 0x252B2C, text: 0xF6F7F7,
                      accent: 0xCCF364, start: 0xD6FA76, end: 0xBCE963, outgoing: 0x142115)
        }
    }
    var wallpaper: some View {
        ZStack {
            LinearGradient(colors: [paint.top, paint.bottom], startPoint: .top, endPoint: .bottom)
            if self == .cyber {
                Canvas { context, size in
                    var grid = Path()
                    for p in stride(from: -size.height, through: size.width + size.height, by: 46) {
                        grid.move(to: .init(x: p, y: 0))
                        grid.addLine(to: .init(x: p + size.height * 0.32, y: size.height))
                        grid.move(to: .init(x: 0, y: p))
                        grid.addLine(to: .init(x: size.width, y: p - size.width * 0.32))
                    }
                    context.stroke(grid, with: .color(paint.accent.opacity(0.055)), lineWidth: 0.7)
                }
            } else if self == .aesthetic {
                RadialGradient(colors: [.orange.opacity(0.13), .clear], center: .leading, startRadius: 0, endRadius: 265)
            }
        }.ignoresSafeArea()
    }
}

struct ChatPaint {
    let top, bottom, surface, text, accent, start, end, outgoing: Color
    var bubble: LinearGradient {
        LinearGradient(colors: [start, end], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    init(top: Int, bottom: Int, surface: Int, text: Int, accent: Int, start: Int, end: Int, outgoing: Int) {
        func rgb(_ n: Int) -> Color {
            Color(red: Double(n >> 16) / 255, green: Double((n >> 8) & 255) / 255, blue: Double(n & 255) / 255)
        }
        self.top = rgb(top); self.bottom = rgb(bottom); self.surface = rgb(surface); self.text = rgb(text)
        self.accent = rgb(accent); self.start = rgb(start); self.end = rgb(end); self.outgoing = rgb(outgoing)
    }
}

struct ChatAvatar: View {
    let user: User?
    let name: String
    var size: CGFloat = 38
    var color = FitPalette.ink

    var body: some View {
        AsyncImage(url: user?.avatar) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Text(name.split(separator: " ").prefix(2).map { String($0.prefix(1)) }.joined().uppercased())
                    .font(.system(size: size * 0.36, weight: .bold, design: .rounded))
                    .foregroundStyle(color)
            }
        }
        .frame(width: size, height: size).background(color.opacity(0.12)).clipShape(Circle())
        .accessibilityHidden(true)
    }
}

struct ChatBubble: View {
    static let emojis = ["❤️", "😂", "🔥", "💪", "👏", "👍"]
    let message: ChatMessage
    let viewer: String?
    let theme: ChatTheme
    let maxWidth: CGFloat
    let showName: Bool
    let lastOutgoing: Bool
    let react: (String) -> Void
    @State private var choosing = false

    private var mine: Bool { viewer != nil && message.sender?._id?.lowercased() == viewer }
    private var paint: ChatPaint { theme.paint }
    private var sender: String { message.sender?.displayName ?? message.sender?.username ?? "FitTok member" }
    private var selected: String? { viewer.flatMap { message.reactions?[$0] } }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if !mine {
                ChatAvatar(user: message.sender, name: sender, size: 30, color: paint.accent)
                    .padding(.bottom, 18)
            }
            VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
                if showName && !mine { Text(sender).font(.caption.bold()).foregroundStyle(paint.accent) }
                content
                    .padding(.horizontal, 15).padding(.vertical, 11)
                    .foregroundStyle(mine ? paint.outgoing : paint.text)
                    .background(mine ? AnyShapeStyle(paint.bubble) : AnyShapeStyle(paint.surface),
                                in: UnevenRoundedRectangle(topLeadingRadius: 21, bottomLeadingRadius: mine ? 21 : 6,
                                                          bottomTrailingRadius: mine ? 6 : 21, topTrailingRadius: 21))
                    .onLongPressGesture { choosing = true }
                    .accessibilityAction(named: "React to message") { choosing = true }
                    .popover(isPresented: $choosing) { reactionPicker }
                if let reactions = message.reactions, !reactions.isEmpty {
                    Button { choosing = true } label: {
                        HStack(spacing: 3) {
                            ForEach(Self.emojis, id: \.self) { emoji in
                                let count = reactions.values.filter { $0 == emoji }.count
                                if count > 0 {
                                    Text(emoji)
                                    if count > 1 { Text("\(count)").font(.caption.bold()) }
                                }
                            }
                        }
                        .font(.footnote).padding(.horizontal, 7).padding(.vertical, 3)
                        .background(paint.surface, in: Capsule())
                        .overlay(Capsule().stroke(paint.accent.opacity(selected == nil ? 0.12 : 0.52)))
                    }.buttonStyle(.plain).padding(.top, -8)
                }
                HStack(spacing: 4) {
                    if let date = message.date { Text(date, format: .dateTime.hour().minute()) }
                    if mine && lastOutgoing {
                        Image(systemName: message.read == true ? "checkmark.circle.fill" :
                                message.delivered == true ? "checkmark.circle" : "checkmark")
                            .foregroundStyle(paint.accent).accessibilityHidden(true)
                        Text(message.receipt)
                    }
                }.font(.caption2).foregroundStyle(paint.text.opacity(0.72)).padding(.horizontal, 3)
            }
            .frame(maxWidth: maxWidth, alignment: mine ? .trailing : .leading)
        }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(mine ? "Sent by you" : "Sent by \(sender)")
    }

    private var reactionPicker: some View {
        HStack(spacing: 0) {
            ForEach(Self.emojis, id: \.self) { emoji in
                Button {
                    choosing = false
                    react(selected == emoji ? "" : emoji)
                } label: {
                    Text(emoji).font(.title2).frame(width: 43, height: 48)
                        .background(paint.accent.opacity(selected == emoji ? 0.2 : 0), in: Circle())
                }.accessibilityLabel(selected == emoji ? "Remove \(emoji)" : "React \(emoji)")
            }
        }.buttonStyle(.plain).padding(5).presentationCompactAdaptation(.popover)
    }

    @ViewBuilder private var content: some View {
        if let url = message.mediaUrl, message.type == "gif" {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image): image.resizable().scaledToFit()
                case .failure: Label("GIF unavailable", systemImage: "photo")
                default: ProgressView().accessibilityLabel("Loading GIF")
                }
            }.frame(maxHeight: 160).accessibilityLabel("GIF")
        } else if let url = message.mediaUrl, message.type == "voice" {
            NavigationLink {
                PlaybackScreen(url: url).navigationTitle("Voice message")
            } label: {
                Label("Voice message", systemImage: "play.circle.fill")
            }.buttonStyle(.plain)
        } else {
            Text(message.text.flatMap { $0.isEmpty ? nil : $0 } ?? "Attachment")
                .fixedSize(horizontal: false, vertical: true)
                .onTapGesture { choosing = true }
        }
    }
}
