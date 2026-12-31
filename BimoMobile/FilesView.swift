import ImageIO
import QuickLook
import SwiftUI

/// The Files tab: folders on the Mac.
struct FilesView: View {
    let client: BimoClient
    var body: some View {
        NavigationStack { FolderView(path: nil, title: "Files", client: client) }
    }
}

struct FolderView: View {
    let path: String?
    let title: String
    let client: BimoClient
    @State private var folder: RemoteFolder?
    @State private var problem: String?

    var body: some View {
        Group {
            if let folder { FolderContents(folder: folder, isStart: path == nil, client: client) } else if let problem {
                ContentUnavailableView {
                    Label("Can't open this folder", systemImage: "folder.badge.questionmark")
                } description: { Text(problem) } actions: { Button("Try Again") { Task { await load() } }.buttonStyle(SoftButtonStyle(wide: false)) }
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .background(Look.background)
        .navigationTitle(title).navigationBarTitleDisplayMode(path == nil ? .large : .inline)
        .refreshable { await load() }
        // Also when the Mac comes back.
        .task(id: client.status == .connected) { if folder == nil || client.status == .connected { await load() } }
    }

    private func load() async {
        guard client.status == .connected else { if folder == nil { problem = "Your Mac is not connected." }; return }
        do {
            folder = try await client.list(path)
            problem = nil
        } catch {
            // An old list is better than none.
            if folder == nil { problem = error.localizedDescription }
        }
    }
}

struct FolderContents: View {
    let folder: RemoteFolder
    var isStart = false
    let client: BimoClient
    @State private var search = ""
    @AppStorage("files.byName") private var byName = false

    private var items: [RemoteFile] {
        let found = search.isEmpty ? folder.items : folder.items.filter { $0.name.localizedCaseInsensitiveContains(search) }
        return byName ? found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } : found
    }

    var body: some View {
        let list = List {
            Section {
                ForEach(items) { item in
                    if item.isFolder {
                        NavigationLink { FolderView(path: item.path, title: item.name, client: client) } label: {
                            FileLabel(name: item.name, note: item.modified.formatted(date: .abbreviated, time: .shortened), isFolder: true)
                        }
                    } else {
                        FileRow(path: item.path, name: item.name, note: "\(item.size.formatted(.byteCount(style: .file))) · \(item.modified.formatted(date: .abbreviated, time: .shortened))", client: client)
                    }
                }
                .listRowBackground(Look.card)
            } footer: {
                if folder.more > 0 { Text("The newest \(folder.items.count) are shown; \(folder.more) more are on the Mac.") }
            }
        }
        .onBackdrop()
        .overlay {
            if folder.items.isEmpty { ContentUnavailableView("Empty folder", systemImage: "folder") }
            else if items.isEmpty { ContentUnavailableView.search(text: search) }
        }
        if isStart { places } else {
            list.searchable(text: $search, prompt: "Search this folder")
                .toolbar {
                    Menu {
                        Picker("Sort", selection: $byName) { Text("Newest First").tag(false); Text("Name").tag(true) }
                    } label: { Image(systemName: "arrow.up.arrow.down") }.accessibilityLabel("Sort")
                }
        }
    }
}

/// The folders to start from.
extension FolderContents {
    fileprivate var places: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(folder.items.filter { $0.name == Self.made }) { item in
                    link(item) {
                        BimoScene(mood: .done, size: 104, isPlayful: false) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) { Text(item.name).font(.system(.title3, design: .rounded).weight(.bold)); Image(systemName: "chevron.right").font(.footnote.weight(.bold)).opacity(0.6).accessibilityHidden(true) }
                                Text("Reports and documents from your tasks").font(.subheadline).foregroundStyle(.primary.opacity(0.75))
                            }
                        }
                    }
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                    ForEach(folder.items.filter { $0.name != Self.made }) { item in
                        let (symbol, color) = Self.look(item.name)
                        link(item) {
                            VStack(alignment: .leading, spacing: 16) {
                                Tile(symbol: symbol, color: color, size: 44)
                                Text(item.name).font(.system(.headline, design: .rounded))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(16).card()
                        }
                    }
                }
                Label("Hidden files, passwords and keys are never shown.", systemImage: "lock").font(.footnote).foregroundStyle(.secondary).padding(.top, 6)
            }
            .padding(16)
        }
        .overlay { if folder.items.isEmpty { ContentUnavailableView("No folders", systemImage: "folder") } }
        .background(Look.background)
    }

    /// The name the Mac gives to the folder with Bimo's own work.
    private static let made = "Made by Bimo"

    private func link(_ item: RemoteFile, @ViewBuilder _ label: () -> some View) -> some View {
        NavigationLink { FolderView(path: item.path, title: item.name, client: client) } label: { label().multilineTextAlignment(.leading).contentShape(Look.rounded()) }.buttonStyle(CardButtonStyle())
    }

    private static func look(_ name: String) -> (String, Color) {
        switch name {
        case "Downloads": ("arrow.down.circle.fill", Look.green)
        case "Desktop": ("menubar.dock.rectangle", Look.tint)
        case "Documents": ("doc.text.fill", Look.tint)
        case "Pictures": ("photo.fill", Look.plum)
        case "Movies": ("film.fill", Look.red)
        case "Music": ("music.note", Look.amber)
        default: ("folder.fill", Look.tint)
        }
    }
}

enum FileKind {
    case image, video, audio, pdf, sheet, document, code, archive, other

    init(_ name: String) {
        self = switch (name as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "tiff", "tif", "bmp": .image
        case "mov", "mp4", "m4v", "avi", "mkv", "webm": .video
        case "mp3", "m4a", "wav", "aac", "flac", "aiff": .audio
        case "pdf": .pdf
        case "xlsx", "xls", "csv", "tsv", "numbers": .sheet
        case "docx", "doc", "rtf", "txt", "md", "pages", "odt": .document
        case "swift", "js", "ts", "tsx", "jsx", "py", "html", "css", "json", "java", "go", "rs", "c", "cpp", "h", "sh": .code
        case "zip", "dmg", "gz", "tar", "rar", "7z", "pkg": .archive
        default: .other
        }
    }

    var symbol: String {
        switch self {
        case .image: "photo"
        case .video: "film"
        case .audio: "waveform"
        case .pdf: "doc.richtext"
        case .sheet: "tablecells"
        case .document: "doc.text"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .archive: "doc.zipper"
        case .other: "doc"
        }
    }

    /// So a kind of file can be spotted without reading.
    var color: Color {
        switch self {
        case .image, .video: Look.plum
        case .audio, .archive: Look.amber
        case .pdf: Look.red
        case .sheet: Look.green
        case .document, .code: Look.tint
        case .other: .secondary
        }
    }
}

struct FileLabel: View {
    let name: String
    let note: String?
    let isFolder: Bool
    var body: some View {
        HStack(spacing: 12) {
            Tile(symbol: isFolder ? "folder.fill" : FileKind(name).symbol, color: isFolder ? Look.tint : FileKind(name).color)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).fontWeight(.medium).lineLimit(2)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

/// A file on the Mac. A tap brings it here and shows it; from there it can be shared or saved.
struct FileRow: View {
    let path: String
    let name: String
    let note: String
    let client: BimoClient
    @State private var wanted = false
    @State private var shown: URL?

    private var state: FileFetcher.State? { client.files.states[path] }

    var body: some View {
        Button {
            if case .loading = state { return }
            wanted = true
            client.fetch(path)
        } label: {
            HStack(spacing: 8) {
                FileLabel(name: name, note: problem ?? note, isFolder: false)
                if case .loading(let done) = state, wanted {
                    ProgressView(value: done).progressViewStyle(.circular).accessibilityLabel("Loading")
                    Button { wanted = false; client.files.cancel(path) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.borderless).accessibilityLabel("Stop")
                }
            }
        }
        .buttonStyle(.plain)
        .onChange(of: state) { _, new in
            guard wanted, case .ready(let url)? = new else { return }
            wanted = false
            shown = url
        }
        .quickLookPreview($shown)
    }

    private var problem: String? { if wanted, case .failed(let why)? = state { why } else { nil } }
}

/// A file in a result: a picture is shown large, anything else as a card. A tap opens it.
struct FileCard: View {
    let file: RemoteDetail.Output
    let client: BimoClient
    @State private var image: UIImage?
    @State private var wanted = false
    @State private var shown: URL?

    private var state: FileFetcher.State? { client.files.states[file.path] }
    private var url: URL? { if case .ready(let url)? = state { url } else { nil } }
    private var isPicture: Bool { FileKind(file.name) == .image && (file.size ?? .max) < 12_000_000 }
    /// The folder's name says enough; the full path is for the Mac.
    private var folder: String { (file.place as NSString).lastPathComponent }

    var body: some View {
        if file.isFolder {
            NavigationLink { FolderView(path: file.path, title: file.name, client: client) } label: { card("Folder on your Mac") { chip("Open") }.card(shape) }.buttonStyle(.plain)
        } else if let size = file.size {
            Button(action: open) {
                VStack(spacing: 0) {
                    if isPicture { picture }
                    card(note(size)) { action }
                }
            }
            .buttonStyle(.plain)
            .clipShape(shape).card(shape)
            .task(id: client.status == .connected) { if isPicture, image == nil, client.status == .connected { client.fetch(file.path) } }
            .task(id: url) {
                guard isPicture, let url else { return }
                image = await Task.detached { Self.small(url) }.value.map { UIImage(cgImage: $0) }
            }
            .onChange(of: state) { _, _ in if wanted, let url { wanted = false; shown = url } }
            .quickLookPreview($shown)
        } else {
            card("Not on the Mac any more, or not allowed") { EmptyView() }.card(shape).opacity(0.5)
        }
    }

    private var shape: RoundedRectangle { Look.rounded() }

    private func open() {
        if case .loading? = state { wanted = true; return }
        wanted = true
        client.fetch(file.path)
    }

    private func note(_ size: Int64) -> String {
        if case .failed(let why)? = state { return why }
        return "\(size.formatted(.byteCount(style: .file))) · \(folder)" + (file.verified ? "" : " · not checked")
    }

    @ViewBuilder private var picture: some View {
        if let image {
            Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 380).background(.black.opacity(0.06)).accessibilityLabel("Picture: \(file.name)")
        } else if case .failed? = state { EmptyView() } else {
            ProgressView().frame(maxWidth: .infinity, minHeight: 160)
        }
    }

    @ViewBuilder private var action: some View {
        if case .loading(let done)? = state, wanted {
            HStack(spacing: 8) {
                ProgressView(value: done).progressViewStyle(.circular)
                Text("\(Int(done * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button { wanted = false; client.files.cancel(file.path) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.borderless).accessibilityLabel("Stop")
            }
        } else { chip("Open") }
    }

    private func chip(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(Look.tint).padding(.horizontal, 14).padding(.vertical, 7).background(Look.tint.opacity(0.13), in: Capsule())
    }

    private func card(_ note: String, @ViewBuilder _ trailing: () -> some View) -> some View {
        HStack(spacing: 12) {
            Tile(symbol: file.isFolder ? "folder.fill" : FileKind(file.name).symbol, color: file.isFolder ? Look.tint : FileKind(file.name).color)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).fontWeight(.medium).lineLimit(2)
                Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            trailing()
        }
        .padding(12).contentShape(Rectangle())
    }

    /// Reads the picture at screen size, so a big photo does not fill the memory.
    private nonisolated static func small(_ file: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                               kCGImageSourceThumbnailMaxPixelSize: 1200] as CFDictionary)
    }
}
