import SwiftUI

/// Somewhere the reader can go. Folders lead to documents, and documents only to other documents.
enum Place: Hashable {
    case folder(FolderPlace), document(DocumentSource)
}

private let privacyPolicy = URL(string: "https://github.com/tobyglenn/markdown-shelf/blob/main/PRIVACY.md")!

struct HomeView: View {
    private enum Sheet: Identifiable {
        case pair, github, credits
        var id: Self { self }
    }

    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @Environment(\.horizontalSizeClass) private var width
    @State private var folders: [FolderPlace] = []
    @State private var documents: [DocumentSource] = []
    @State private var sheet: Sheet?
    @State private var search = ""
    @State private var offered: ShelfPairing?
    @State private var problem: String?
    @State private var connecting = false

    var body: some View {
        layout
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .pair: PairView()
            case .github: GitHubView { documents = [.github($0)] }
            case .credits: CreditsView()
            }
        }
        .task(id: watched) { if watched != nil { await library.watch() } }
        .onChange(of: phase) {
            if phase == .active, library.pairingProblem != nil { library.restorePairings() }
        }
        // A document can still be open in the other pane, or in a second window.
        .onChange(of: library.macs.map(\.id)) { _, ids in
            folders.removeAll { !ids.contains($0.server) }
            documents.removeAll {
                if case .mac(let server, _, _) = $0 { return !ids.contains(server) }
                return false
            }
        }
        .onChange(of: library.github) { old, current in
            guard old.count > current.count else { return }
            documents.removeAll {
                if case .github(let location) = $0 { return old.contains(location) && !current.contains(location) }
                return false
            }
        }
        .onOpenURL { url in
            do { offered = try ShelfPairing.parse(url.absoluteString) } catch { problem = error.shelfMessage }
        }
        .alert("Pair with \(offered?.name ?? "this Mac")?", isPresented: .constant(offered != nil), presenting: offered) { pairing in
            Button("Pair") {
                offered = nil
                connecting = true
                Task {
                    do { try await library.pair(pairing) } catch { problem = error.shelfMessage }
                    connecting = false
                }
            }
            Button("Cancel", role: .cancel) { offered = nil }
        } message: { _ in Text("Only pair with a Mac you trust.") }
        .alert("Couldn’t pair", isPresented: .constant(problem != nil), presenting: problem) { _ in
            Button("OK") { problem = nil }
        } message: { Text($0) }
    }

    /// The Macs to look for new files on, or nil while the app is off screen.
    private var watched: [String]? { phase == .background ? nil : library.macs.map(\.pairing.did) }

    /// One screen at a time on a phone. On wider screens the files stay beside the document.
    @ViewBuilder private var layout: some View {
        if width == .regular {
            NavigationSplitView {
                NavigationStack(path: Binding(get: { folders.map(Place.folder) }, set: { go(to: $0 + documents.map(Place.document)) })) {
                    files.navigationDestination(for: Place.self, destination: screen)
                }
                .environment(\.shownDocument, Binding(get: { documents.first }, set: { documents = [$0].compactMap { $0 } }))
            } detail: {
                NavigationStack(path: Binding(get: { documents.dropFirst().map(Place.document) },
                                              set: { go(to: folders.map(Place.folder) + documents.prefix(1).map(Place.document) + $0) })) {
                    Group {
                        if let first = documents.first {
                            reader(first)
                        } else {
                            ContentUnavailableView("Choose a file to read", systemImage: "doc.text")
                        }
                    }
                    .navigationDestination(for: Place.self, destination: screen)
                }
            }
        } else {
            NavigationStack(path: Binding(get: { folders.map(Place.folder) + documents.map(Place.document) }, set: go)) {
                files.navigationDestination(for: Place.self, destination: screen)
            }
        }
    }

    private func go(to places: [Place]) {
        folders = places.compactMap { if case .folder(let folder) = $0 { folder } else { nil } }
        documents = places.compactMap { if case .document(let source) = $0 { source } else { nil } }
    }

    @ViewBuilder private func screen(_ place: Place) -> some View {
        switch place {
        case .folder(let folder): FolderView(place: folder)
        case .document(let source): reader(source)
        }
    }

    private func reader(_ source: DocumentSource) -> some View {
        ReaderView(source: source) { documents.append($0) }.id(source)
    }

    private var files: some View {
        List {
            if let problem = library.pairingProblem {
                Section {
                    Text(problem)
                    Button("Try Again") { library.restorePairings() }
                }
            }
            ForEach(library.macs) { MacSections(mac: $0, search: search) }
            if !library.github.isEmpty { githubSection }
        }
        .overlay {
            if connecting { ProgressView("Connecting to your Mac…") }
            else if library.pairingProblem == nil && library.macs.isEmpty && library.github.isEmpty { welcome }
        }
        .navigationTitle("Markdown Shelf")
        .searchable(text: $search, prompt: "Find a file")
        .refreshable { await library.refreshAll() }
        .toolbar {
            Menu("Add", systemImage: "plus") {
                Button("Pair a Mac", systemImage: "qrcode.viewfinder") { sheet = .pair }
                Button("Open from GitHub", systemImage: "link") { sheet = .github }
                Button("Credits", systemImage: "info.circle") { sheet = .credits }
                Link(destination: privacyPolicy) { Label("Privacy Policy", systemImage: "hand.raised") }
            }
        }
    }

    private var githubSection: some View {
        Section("GitHub") {
            ForEach(library.github.filter { search.isEmpty || $0.path.localizedCaseInsensitiveContains(search) }, id: \.self) { location in
                DocumentLink(source: .github(location)) {
                    FileRow(name: (location.path as NSString).lastPathComponent, detail: "\(location.owner)/\(location.repo)", icon: "doc.text")
                }
                .swipeActions { Button("Remove", role: .destructive) { library.forget(location) } }
            }
        }
    }

    private var welcome: some View {
        ContentUnavailableView {
            Label("Your Mac’s Markdown, here", systemImage: "books.vertical")
        } description: {
            #if os(visionOS)
            Text("On your Mac, choose File > Read on Your Phone, then paste the code here.")
            #else
            Text("On your Mac, choose File > Read on Your Phone, then scan the code.")
            #endif
        } actions: {
            Button("Pair a Mac") { sheet = .pair }.buttonStyle(.borderedProminent)
            Button("Open from GitHub") { sheet = .github }
        }
    }
}

private struct MacSections: View {
    @Environment(Library.self) private var library
    var mac: Library.Mac
    var search: String
    @State private var confirming = false
    @State private var forgetProblem: String?

    private func matches(_ item: ShelfItem) -> Bool {
        search.isEmpty || item.name.localizedCaseInsensitiveContains(search)
            || item.folder?.localizedCaseInsensitiveContains(search) == true
    }

    var body: some View {
        Section {
            ForEach(mac.recents.filter(matches)) { item in
                DocumentLink(source: .mac(server: mac.id, id: item.id, name: item.name)) { FileRow(item: item) }
            }
            if mac.recents.isEmpty && mac.state == .online {
                Text("Files you open on this Mac appear here.").foregroundStyle(.secondary)
            }
        } header: {
            HStack {
                Text(mac.pairing.name)
                Spacer()
                switch mac.state {
                case .loading: ProgressView().controlSize(.small)
                case .offline: Text("Saved copies").foregroundStyle(.secondary)
                default: EmptyView()
                }
                Menu("Options for \(mac.pairing.name)", systemImage: "ellipsis") {
                    Button("Forget This Mac", systemImage: "trash", role: .destructive) { confirming = true }
                }
                .labelStyle(.iconOnly)
            }
            .textCase(nil)
        } footer: {
            if mac.state == .offline {
                Text("Can’t reach this Mac. Open the app there and join the same network.")
            }
        }
        .confirmationDialog("Forget \(mac.pairing.name)?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Forget This Mac", role: .destructive) {
                do { try library.forget(mac.id) } catch { forgetProblem = error.localizedDescription }
            }
        } message: { Text("Its saved copies are deleted from this device. Files on the Mac aren’t affected.") }
        .alert("Couldn’t forget this Mac", isPresented: .constant(forgetProblem != nil), presenting: forgetProblem) { _ in
            Button("OK") { forgetProblem = nil }
        } message: { Text($0) }

        if !mac.folders.filter(matches).isEmpty {
            Section("Project folders") {
                ForEach(mac.folders.filter(matches)) { folder in
                    NavigationLink(value: Place.folder(FolderPlace(server: mac.id, item: folder))) {
                        Label(folder.name, systemImage: "folder")
                    }
                }
            }
        }
    }
}

private extension EnvironmentValues {
    /// The document beside the list, or nil where there is only room for one of them.
    @Entry var shownDocument: Binding<DocumentSource?>?
}

/// Opens a document beside the list where there is room, and on top of it otherwise.
private struct DocumentLink<Row: View>: View {
    @Environment(\.shownDocument) private var shown
    var source: DocumentSource
    @ViewBuilder var row: Row

    var body: some View {
        if let shown {
            Button { shown.wrappedValue = source } label: { row.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }
                .foregroundStyle(.primary)
                .listRowBackground(shown.wrappedValue == source ? RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.18)) : nil)
                .accessibilityAddTraits(shown.wrappedValue == source ? .isSelected : [])
        } else {
            NavigationLink(value: Place.document(source)) { row }
        }
    }
}

struct FileRow: View {
    var name: String
    var detail: String?
    var icon: String

    init(name: String, detail: String?, icon: String) {
        self.name = name
        self.detail = detail
        self.icon = icon
    }

    init(item: ShelfItem) {
        let age = item.modified?.formatted(.relative(presentation: .named))
        self.init(name: item.name, detail: [item.folder, age].compactMap { $0 }.joined(separator: " · "),
                  icon: item.isFolder ? "folder" : "doc.text")
    }

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).lineLimit(2)
                if let detail, !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            }
        } icon: { Image(systemName: icon).foregroundStyle(.tint) }
        .accessibilityElement(children: .combine)
    }
}

struct FolderView: View {
    @Environment(Library.self) private var library
    var place: FolderPlace
    @State private var listing: FolderListing?
    @State private var problem: String?

    var body: some View {
        List(listing?.items ?? []) { item in
            if item.isFolder {
                NavigationLink(value: Place.folder(FolderPlace(server: place.server, item: item))) { Label(item.name, systemImage: "folder") }
            } else {
                DocumentLink(source: .mac(server: place.server, id: item.id, name: item.name)) { FileRow(item: item) }
            }
        }
        .overlay {
            if let problem {
                ContentUnavailableView {
                    Label("Couldn’t open this folder", systemImage: "folder")
                } description: { Text(problem) } actions: { Button("Try Again") { Task { await load() } } }
            } else if listing == nil {
                ProgressView()
            } else if listing?.items.isEmpty == true {
                ContentUnavailableView("No Markdown files", systemImage: "folder")
            }
        }
        .safeAreaInset(edge: .top) {
            if listing?.isSavedCopy == true {
                Text("Mac offline. Only saved files can be opened.").font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 6).background(.bar)
            }
        }
        .navigationTitle(place.item.name)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task(id: library.checks) { await load() }
    }

    private func load() async {
        do {
            listing = try await library.contents(of: place)
            problem = nil
        } catch is CancellationError {} catch {
            listing = nil
            problem = error.shelfMessage
        }
    }
}

struct GitHubView: View {
    @Environment(\.dismiss) private var dismiss
    var open: (GitHubLocation) -> Void
    @State private var address = ""
    @State private var location: GitHubLocation?
    @State private var files: [String] = []
    @State private var message: String?
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("owner/repo or a github.com address", text: $address)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .submitLabel(.go).onSubmit(find)
                        .onChange(of: address) {
                            searchTask?.cancel()
                            searchTask = nil
                            files = []
                            message = nil
                        }
                } footer: { Text(message ?? "Works with public files, folders and repositories.") }
                if searchTask != nil { ProgressView() }
                if !files.isEmpty, let location {
                    Section("Markdown files") {
                        ForEach(files, id: \.self) { file in
                            Button(file) { finish(location.file(file, ref: location.ref ?? "HEAD")) }
                        }
                    }
                }
            }
            .navigationTitle("Open from GitHub")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Find", action: find).disabled(address.isEmpty || searchTask != nil) }
            }
        }
        .onDisappear { searchTask?.cancel() }
    }

    private func finish(_ location: GitHubLocation) {
        dismiss()
        open(location)
    }

    private func find() {
        guard searchTask == nil else { return }
        files = []
        guard let parsed = GitHubLocation.parse(address) else {
            message = GitHubError.badAddress.errorDescription
            return
        }
        if parsed.isFile { return finish(parsed) }
        location = parsed
        message = nil
        searchTask = Task {
            do {
                let result = try await GitHubClient.markdownFiles(in: parsed)
                guard !Task.isCancelled else { return }
                files = result
                if files.isEmpty { message = "There are no Markdown files there." }
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
            }
            searchTask = nil
        }
    }
}
