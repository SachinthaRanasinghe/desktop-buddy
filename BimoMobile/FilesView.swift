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
                } description: { Text(problem) } actions: { Button("Try Again") { Task { await load() } }.buttonStyle(.bordered) }
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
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
        guard !isStart else { return found }
        return byName ? found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } : found
    }

    var body: some View {
        let list = List {
            Section {
                ForEach(items) { item in
                    if item.isFolder {
                        NavigationLink { FolderView(path: item.path, title: item.name, client: client) } label: {
                            FileLabel(name: item.name, note: isStart ? nil : item.modified.formatted(date: .abbreviated, time: .shortened), isFolder: true)
                        }
                    } else {
                        FileRow(path: item.path, name: item.name, note: "\(item.size.formatted(.byteCount(style: .file))) · \(item.modified.formatted(date: .abbreviated, time: .shortened))", client: client)
                    }
                }
            } footer: {
                if folder.more > 0 { Text("The newest \(folder.items.count) are shown; \(folder.more) more are on the Mac.") }
                else if isStart { Text("Hidden files, passwords and keys are never shown.") }
            }
        }
        .overlay {
            if folder.items.isEmpty { ContentUnavailableView("Empty folder", systemImage: "folder") }
            else if items.isEmpty { ContentUnavailableView.search(text: search) }
        }
        if isStart { list } else {
            list.searchable(text: $search, prompt: "Search this folder")
                .toolbar {
                    Menu {
                        Picker("Sort", selection: $byName) { Text("Newest First").tag(false); Text("Name").tag(true) }
                    } label: { Image(systemName: "arrow.up.arrow.down") }.accessibilityLabel("Sort")
                }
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
}

struct FileLabel: View {
    let name: String
    let note: String?
    let isFolder: Bool
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isFolder ? "folder.fill" : FileKind(name).symbol).font(.title3).foregroundStyle(Look.blue).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).lineLimit(2)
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

/// A picture shown right in the result.
struct InlineImage: View {
    let path: String
    let name: String
    let client: BimoClient
    @State private var image: UIImage?
    @State private var shown: URL?

    private var file: URL? { if case .ready(let url)? = client.files.states[path] { url } else { nil } }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 340)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .onTapGesture { shown = file }
                    .accessibilityLabel(name).accessibilityAddTraits(.isButton)
            } else if case .loading? = client.files.states[path] {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .task(id: client.status == .connected) { if image == nil, client.status == .connected { client.fetch(path) } }
        .task(id: file) {
            guard let file else { return }
            image = await Task.detached { Self.small(file) }.value.map { UIImage(cgImage: $0) }
        }
        .quickLookPreview($shown)
    }

    /// Reads the picture at screen size, so a big photo does not fill the memory.
    private nonisolated static func small(_ file: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                               kCGImageSourceThumbnailMaxPixelSize: 1200] as CFDictionary)
    }
}
