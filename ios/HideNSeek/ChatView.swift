import AVKit
import ImageIO
import PhotosUI
import SwiftUI

/// Group chat in the style of a modern messaging app: channel pills, grouped gradient bubbles
/// for your messages, avatars beside others' messages, time separators and a pill composer.
struct ChatView: View {
    @Environment(GameClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var channel = "all"
    @State private var text = ""
    @State private var item: PhotosPickerItem?
    @State private var showCamera = false
    @State private var showGifs = false
    @State private var viewing: LocalMessage?
    @FocusState private var typing: Bool

    private func title(_ c: String) -> String { c == "all" ? "Everyone" : c == "seekers" ? "Seekers" : "Hiders" }
    private func icon(_ c: String) -> String { c == "all" ? "person.3.fill" : c == "seekers" ? "eye.fill" : "figure.walk" }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if client.visibleChannels.count > 1 { channelPills }
                let msgs = client.chat.messages.filter { $0.channel == channel }
                ScrollViewReader { proxy in
                    ScrollView {
                        if msgs.isEmpty {
                            emptyState
                        } else {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(msgs.enumerated()), id: \.element.id) { i, m in
                                    let prev = i > 0 ? msgs[i - 1] : nil
                                    let next = i + 1 < msgs.count ? msgs[i + 1] : nil
                                    if prev == nil || m.at - prev!.at > Self.timeGapMs {
                                        Text(Self.time(m.at)).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                                            .padding(.top, prev == nil ? 4 : 14).padding(.bottom, 8)
                                    }
                                    MessageRow(
                                        m: m, first: !Self.sameGroup(prev, m), last: !Self.sameGroup(m, next),
                                        onOpen: { viewing = m }
                                    )
                                    .padding(.top, Self.sameGroup(prev, m) ? 2 : 10)
                                    .id(m.id)
                                }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                        }
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: msgs.count) { _, _ in if let last = msgs.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } } }
                    .onAppear { if let last = msgs.last { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
                composer
            }
            .navigationTitle(title(channel))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .onAppear {
                client.activeChannel = channel
                client.unread[channel] = 0
            }
            .onDisappear { client.activeChannel = nil }
            .onChange(of: channel) { _, c in
                client.activeChannel = c
                client.unread[c] = 0
            }
            .onChange(of: client.visibleChannels) { _, v in if !v.contains(channel) { channel = "all" } }
            .onChange(of: item) { _, new in
                guard let new else { return }
                Task {
                    await send(picked: new)
                    item = nil
                }
            }
            .sheet(isPresented: $showCamera) {
                CameraPicker(
                    onPhoto: { d in Task { await client.sendPhoto(data: d, channel: channel) } },
                    onVideo: { u in Task { await client.sendVideo(file: u, channel: channel) } }
                )
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showGifs) { GifPickerView(channel: channel) }
            .fullScreenCover(item: $viewing) { m in MediaViewer(message: m) }
        }
    }

    // MARK: Grouping

    /// Messages more than 10 minutes apart get a time separator between them.
    static let timeGapMs: Double = 10 * 60_000

    /// Consecutive messages from the same sender within 3 minutes are drawn as one group.
    static func sameGroup(_ a: LocalMessage?, _ b: LocalMessage?) -> Bool {
        guard let a, let b, a.kind != "system", b.kind != "system" else { return false }
        return a.senderId == b.senderId && a.mine == b.mine && abs(b.at - a.at) < 3 * 60_000
    }

    static func time(_ ms: Double) -> String {
        let date = Date(timeIntervalSince1970: ms / 1000)
        return Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(date: .abbreviated, time: .shortened)
    }

    // MARK: Pieces

    private var channelPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(client.visibleChannels, id: \.self) { c in
                    let selected = c == channel
                    let unread = c == channel ? 0 : (client.unread[c] ?? 0)
                    Button {
                        withAnimation(.snappy) { channel = c }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: icon(c)).font(.caption)
                            Text(title(c)).font(.subheadline.weight(.semibold))
                            if unread > 0 {
                                Text("\(unread)").font(.caption2.bold()).foregroundStyle(.white)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.red, in: Capsule())
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .foregroundStyle(selected ? Color(.systemBackground) : .primary)
                        .background(selected ? Color.primary : Color(.secondarySystemFill), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: icon(channel))
                .font(.system(size: 30)).foregroundStyle(.white)
                .frame(width: 72, height: 72)
                .background(ChatStyle.gradient, in: Circle())
            Text(title(channel)).font(.title3.bold())
            Text(channel == "all" ? "Messages here go to every player." : "Only \(title(channel).lowercased()) can see these messages.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(.top, 120).padding(.horizontal, 40)
        .frame(maxWidth: .infinity)
    }

    private var composer: some View {
        let readOnly = !client.canPost(in: channel)
        let enabled = client.state?.settings.chatEnabled != false && !readOnly
        let media = enabled && client.state?.settings.mediaEnabled != false
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(spacing: 4) {
            if readOnly {
                Label("You were tagged, so this is the hiders' chat up to then. New messages won't reach you here.", systemImage: "lock.fill")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else if !enabled {
                Text("Chat is turned off").font(.footnote).foregroundStyle(.secondary)
            }
            HStack(alignment: .bottom, spacing: 8) {
                if media {
                    Button {
                        showCamera = true
                    } label: {
                        Image(systemName: "camera.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(ChatStyle.gradient, in: Circle())
                    }
                    .accessibilityLabel("Camera")
                }
                TextField("Message…", text: $text, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($typing)
                    .disabled(!enabled)
                    .padding(.vertical, 8)
                if hasText {
                    Button("Send") {
                        client.sendText(text, channel: channel)
                        text = ""
                    }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(ChatStyle.accent)
                    .padding(.vertical, 7).padding(.trailing, 6)
                    .disabled(!enabled)
                } else if media {
                    PhotosPicker(selection: $item, matching: .any(of: [.images, .videos])) {
                        Image(systemName: "photo.on.rectangle").font(.title3).frame(width: 34, height: 34)
                    }
                    .accessibilityLabel("Photo library")
                    Button {
                        showGifs = true
                    } label: {
                        Text("GIF").font(.caption.weight(.heavy))
                            .padding(.horizontal, 4).padding(.vertical, 2)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(lineWidth: 1.8))
                            .frame(width: 34, height: 34)
                    }
                    .accessibilityLabel("GIFs")
                }
            }
            .foregroundStyle(.primary)
            .padding(.leading, media ? 5 : 14).padding(.trailing, 6).padding(.vertical, 4)
            .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .animation(.snappy(duration: 0.2), value: hasText)
        }
        .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 8)
    }

    private func send(picked: PhotosPickerItem) async {
        if picked.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
            if let m = try? await picked.loadTransferable(type: MovieFile.self) { await client.sendVideo(file: m.url, channel: channel) }
        } else if let d = try? await picked.loadTransferable(type: Data.self) {
            await client.sendPhoto(data: d, channel: channel)
        }
    }
}

enum ChatStyle {
    static let accent = Color(red: 0.36, green: 0.33, blue: 0.97)
    /// Your own bubbles and the chat's accent buttons.
    static let gradient = LinearGradient(
        colors: [Color(red: 0.55, green: 0.24, blue: 0.93), Color(red: 0.24, green: 0.43, blue: 0.98)],
        startPoint: .topLeading, endPoint: .bottomTrailing)
    static let big: CGFloat = 20
    static let small: CGFloat = 5
}

struct MessageRow: View {
    @Environment(GameClient.self) private var client
    let m: LocalMessage
    var first = true  // first message of a run from the same sender
    var last = true  // last message of the run: gets the avatar and the rounded tail corner
    let onOpen: () -> Void

    var body: some View {
        if m.kind == "system" {
            Text(m.body ?? "").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal, 24).frame(maxWidth: .infinity)
        } else {
            HStack(alignment: .bottom, spacing: 8) {
                if m.mine {
                    Spacer(minLength: 56)
                } else {
                    avatar
                }
                VStack(alignment: m.mine ? .trailing : .leading, spacing: 3) {
                    if !m.mine && first { Text(m.senderName).font(.caption).foregroundStyle(.secondary).padding(.leading, 12) }
                    bubble
                    if m.mine, m.status == "sending" { Text("Sending…").font(.caption2).foregroundStyle(.secondary) }
                    if m.mine, m.status == "failed" { Button("Not sent. Tap to retry") { client.retry(m) }.font(.caption2).foregroundStyle(.red) }
                }
                if !m.mine { Spacer(minLength: 56) }
            }
        }
    }

    @ViewBuilder private var avatar: some View {
        if last {
            let p = client.player(m.senderId)
            AvatarView(image: client.avatars[m.senderId], colorHex: p?.color ?? "#888888", initial: m.senderName, size: 28, ring: .clear)
        } else {
            Color.clear.frame(width: 28, height: 28)
        }
    }

    /// Rounded bubble whose corners tighten on the side where it joins the rest of its group.
    private var shape: UnevenRoundedRectangle {
        let big = ChatStyle.big
        let small = ChatStyle.small
        return m.mine
            ? UnevenRoundedRectangle(
                topLeadingRadius: big, bottomLeadingRadius: big, bottomTrailingRadius: last ? big : small, topTrailingRadius: first ? big : small,
                style: .continuous)
            : UnevenRoundedRectangle(
                topLeadingRadius: first ? big : small, bottomLeadingRadius: last ? big : small, bottomTrailingRadius: big, topTrailingRadius: big,
                style: .continuous)
    }

    @ViewBuilder private var bubble: some View {
        switch m.kind {
        case "gif":
            if let s = m.body, let u = URL(string: s) { GIFView(url: u).frame(width: 200, height: 150).clipShape(shape) }
        case "photo", "video":
            mediaBubble
        default:
            let isEmojiOnly = (m.body ?? "").count <= 3 && (m.body ?? "").allSatisfy { $0.isEmoji }
            if isEmojiOnly {
                Text(m.body ?? "").font(.system(size: 44))
            } else {
                Text(m.body ?? "")
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .foregroundStyle(m.mine ? .white : .primary)
                    .background {
                        if m.mine { shape.fill(ChatStyle.gradient) } else { shape.fill(Color(.secondarySystemFill)) }
                    }
            }
        }
    }

    @ViewBuilder private var mediaBubble: some View {
        let url = client.chat.mediaURL(m)
        let ready = url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        Button {
            if ready { onOpen() } else if m.status == "pending" { client.download(m) }
        } label: {
            ZStack {
                if ready, let url {
                    ThumbnailView(url: url, isVideo: m.kind == "video")
                } else {
                    Color(.secondarySystemFill)
                    VStack(spacing: 4) {
                        switch m.status {
                        case "downloading":
                            ProgressView()
                            Text("Downloading…").font(.caption)
                        case "expired":
                            Image(systemName: "clock.badge.xmark")
                            Text("No longer available").font(.caption)
                        default:
                            Image(systemName: m.kind == "video" ? "video.fill" : "photo")
                            Text(m.kind == "video" ? "Tap to download video" : "Tap to download").font(.caption)
                            if let s = m.size { Text(ByteCountFormatter.string(fromByteCount: Int64(s), countStyle: .file)).font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                }
                if ready && m.kind == "video" { Image(systemName: "play.circle.fill").font(.system(size: 44)).foregroundStyle(.white).shadow(radius: 3) }
            }
            .frame(width: 220, height: 280).clipShape(shape)
        }
        .buttonStyle(.plain)
    }
}

private extension Character {
    /// True for characters drawn as emoji (so a lone 👍 is shown big, without a bubble).
    var isEmoji: Bool {
        unicodeScalars.contains { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0x238C) }
    }
}

/// Small preview of a photo/video, created without loading the full-size file into memory.
struct ThumbnailView: View {
    let url: URL
    let isVideo: Bool
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() } else { Color(.secondarySystemBackground) }
        }
        .task(id: url) { image = await Self.thumbnail(url: url, isVideo: isVideo) }
    }

    static func thumbnail(url: URL, isVideo: Bool) async -> UIImage? {
        if isVideo {
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 600, height: 600)
            return (try? await gen.image(at: .zero).image).map { UIImage(cgImage: $0) }
        }
        return await Task.detached {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 600]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary).map { UIImage(cgImage: $0) }
        }.value
    }
}

struct MediaViewer: View {
    @Environment(GameClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let message: LocalMessage

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if let url = client.chat.mediaURL(message) {
                if message.kind == "video" {
                    VideoPlayer(player: AVPlayer(url: url)).ignoresSafeArea()
                } else if let img = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: img).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill").font(.largeTitle).foregroundStyle(.white.opacity(0.9)).padding()
            }
        }
    }
}

extension LocalMessage: Hashable { func hash(into h: inout Hasher) { h.combine(id) } }

struct GifPickerView: View {
    @Environment(GameClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let channel: String
    @State private var query = ""
    @State private var gifs: [Transfer.GifItem] = []
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                if let error { Text(error).foregroundStyle(.secondary).padding() }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(gifs) { g in
                        Button {
                            client.sendGif(url: g.url, channel: channel)
                            dismiss()
                        } label: {
                            Color(.secondarySystemBackground).overlay {
                                if let u = URL(string: g.animatedPreview) { GIFView(url: u, fill: true, maxPixel: 300) }
                            }
                            .frame(height: 110).clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }.padding(8)
                Text("Powered by GIPHY").font(.caption2).foregroundStyle(.secondary).padding()
            }
            .searchable(text: $query, prompt: "Search GIFs")
            .navigationTitle("GIFs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Cancel") { dismiss() } } }
            .task(id: query) {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, let ep = client.endpointForGifs() else { return }
                do {
                    gifs = try await Transfer.gifs(query: query, endpoint: ep)
                    error = gifs.isEmpty ? "No GIFs found" : nil
                } catch {
                    self.error = error.localizedDescription
                }
            }
        }
    }
}
