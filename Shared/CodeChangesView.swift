import SwiftUI

/// The files a commit or push would change, and every changed line. Used in both apps.
struct CodeChangesView: View {
    let changes: CodeChanges
    /// On the iPhone the lines open on a page of their own; on the Mac they unfold in the card.
    @State private var isOpen = false

    private var count: Int { changes.files.count + changes.more }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(changes.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange) }
            ForEach(changes.files.prefix(5)) { FileRow(file: $0) }
            if count > 5 { Text("and \(count - 5) more").font(.caption).foregroundStyle(.secondary) }
            if !changes.diff.isEmpty || !changes.earlier.isEmpty {
                #if os(macOS)
                Button(isOpen ? "Hide Changes" : "Show Changes") { isOpen.toggle() }
                if isOpen {
                    ScrollView { CodeChangesText(changes: changes).padding(8).textSelection(.enabled) }
                        .frame(height: 240).background(.background, in: RoundedRectangle(cornerRadius: 8))
                }
                #else
                Button { isOpen = true } label: { Label("See the Changes", systemImage: "doc.text.magnifyingglass").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
                    .sheet(isPresented: $isOpen) {
                        NavigationStack {
                            ScrollView { CodeChangesText(changes: changes).padding() }
                                .navigationTitle(count == 1 ? "1 changed file" : "\(count) changed files").navigationBarTitleDisplayMode(.inline)
                                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { isOpen = false } } }
                        }
                    }
                #endif
            }
        }
    }

    private struct FileRow: View {
        let file: CodeChanges.File
        var body: some View {
            HStack(spacing: 6) {
                Image(systemName: file.isNew ? "plus.square" : file.isDeleted ? "minus.square" : "square.and.pencil").foregroundStyle(.secondary)
                Text(file.path).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if file.isDeleted { Text("deleted").foregroundStyle(.red) }
                else if let added = file.added, let removed = file.removed {
                    if added > 0 { Text("+\(added)").foregroundStyle(.green) }
                    if removed > 0 { Text("−\(removed)").foregroundStyle(.red) }
                } else { Text(file.isNew ? "new" : "changed").foregroundStyle(.secondary) }
            }
            .font(.caption.monospacedDigit())
            .accessibilityElement(children: .combine)
        }
    }
}

/// Git's list of changed lines, without Git's own bookkeeping.
struct CodeChangesText: View {
    let changes: CodeChanges

    enum Line: Equatable { case file(String), gap, added(String), removed(String), same(String), note(String) }

    static func lines(_ diff: String) -> [Line] {
        var out: [Line] = [], inHeader = false
        for line in diff.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("diff --git ") {
                inHeader = true
                // "a/<path> b/<path>": the same path twice.
                let names = line.dropFirst(11)
                out.append(.file(String(names.suffix(max(0, (names.count - 1) / 2 - 2)))))
            } else if line.hasPrefix("@@") {
                if !inHeader { out.append(.gap) }
                inHeader = false
            } else if inHeader {
                if line.hasPrefix("Binary files") { out.append(.note("Not text, so it cannot be shown here.")) }
                if line.hasPrefix("deleted file") { out.append(.note("Deleted")) }
            } else if line.hasPrefix("+") { out.append(.added(String(line.dropFirst()))) }
            else if line.hasPrefix("-") { out.append(.removed(String(line.dropFirst()))) }
            else if line.hasPrefix("\\") || line.isEmpty { continue }
            else { out.append(.same(String(line.dropFirst()))) }
        }
        return out
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if !changes.earlier.isEmpty {
                Text("Commits made earlier that go online too").font(.subheadline.bold()).padding(.bottom, 4)
                ForEach(changes.earlier, id: \.self) { Text($0).font(.caption.monospaced()).foregroundStyle(.secondary) }
            }
            ForEach(Array(Self.lines(changes.diff).enumerated()), id: \.offset) { _, line in row(line) }
            if changes.isCut { Text("There is more than can be shown here. Look at the rest on the Mac before you allow it.").font(.caption).foregroundStyle(.orange).padding(.top, 12) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func row(_ line: Line) -> some View {
        switch line {
        case .file(let name): Text(name).font(.subheadline.bold()).padding(.top, 16).padding(.bottom, 6)
        case .gap: Text("⋯").foregroundStyle(.secondary).padding(.vertical, 2)
        case .note(let text): Text(text).font(.caption).foregroundStyle(.secondary)
        case .added(let text): code("+", text, .green)
        case .removed(let text): code("−", text, .red)
        case .same(let text): code(" ", text, nil)
        }
    }

    private func code(_ sign: String, _ text: String, _ color: Color?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(sign).foregroundStyle(color ?? .secondary).accessibilityLabel(color == nil ? "" : sign == "+" ? "Added" : "Removed")
            Text(text.isEmpty ? " " : text).foregroundStyle(color == nil ? .secondary : .primary).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.caption.monospaced()).padding(.horizontal, 4).padding(.vertical, 1)
        .background(color?.opacity(0.14) ?? .clear)
    }
}
