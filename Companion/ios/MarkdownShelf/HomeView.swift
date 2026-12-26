import SwiftUI

struct HomeView: View {
    private enum Sheet: Identifiable {
        case pair, github, credits
        var id: Self { self }
    }

    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @State private var path = NavigationPath()
    @State private var sheet: Sheet?
    @State private var search = ""
    @State private var offered: ShelfPairing?
    @State private var problem: String?
    @State private var connecting = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(library.macs) { MacSections(mac: $0, search: search) }
                if !library.github.isEmpty { githubSection }
            }
            .overlay {
                if connecting { ProgressView("Connecting to your Mac…") }
                else if library.macs.isEmpty && library.github.isEmpty { welcome }
            }
            .navigationTitle("Markdown Shelf")
            .searchable(text: $search, prompt: "Find a file")
            .refreshable { await library.refreshAll() }
            .toolbar {
                Menu("Add", systemImage: "plus") {
                    Button("Pair a Mac", systemImage: "qrcode.viewfinder") { sheet = .pair }
                    Button("Open from GitHub", systemImage: "link") { sheet = .github }
                    Button("Credits", systemImage: "info.circle") { sheet = .credits }
                }
            }
            .navigationDestination(for: DocumentSource.self) { ReaderView(source: $0, path: $path).id($0) }
            .navigationDestination(for: FolderPlace.self) { FolderView(place: $0) }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .pair: PairView()
            case .github: GitHubView { path.append(DocumentSource.github($0)) }
            case .credits: CreditsView()
            }
        }
        .onChange(of: phase, initial: true) { _, phase in
            if phase == .active { Task { await library.refreshAll() } }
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

    private var githubSection: some View {
        Section("GitHub") {
            ForEach(library.github.filter { search.isEmpty || $0.path.localizedCaseInsensitiveContains(search) }, id: \.self) { location in
                NavigationLink(value: DocumentSource.github(location)) {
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
            Text("On your Mac, choose File > Read on Your Phone, then scan the code.")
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

    private func matches(_ item: ShelfItem) -> Bool {
        search.isEmpty || item.name.localizedCaseInsensitiveContains(search)
            || item.folder?.localizedCaseInsensitiveContains(search) == true
    }

    var body: some View {
        Section {
            ForEach(mac.recents.filter(matches)) { item in
                NavigationLink(value: DocumentSource.mac(server: mac.id, id: item.id, name: item.name)) { FileRow(item: item) }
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
                Text("Can’t reach this Mac. Open the app there and join the same network, then pull to refresh.")
            }
        }
        .confirmationDialog("Forget \(mac.pairing.name)?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Forget This Mac", role: .destructive) { library.forget(mac.id) }
        } message: { Text("Its saved copies are deleted from this phone. Files on the Mac aren’t affected.") }

        if !mac.folders.filter(matches).isEmpty {
            Section("Project folders") {
                ForEach(mac.folders.filter(matches)) { folder in
                    NavigationLink(value: FolderPlace(server: mac.id, item: folder)) {
                        Label(folder.name, systemImage: "folder")
                    }
                }
            }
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
        } icon: { Image(systemName: icon) }
        .accessibilityElement(children: .combine)
    }
}

struct FolderView: View {
    @Environment(Library.self) private var library
    var place: FolderPlace
    @State private var items: [ShelfItem]?
    @State private var problem: String?

    var body: some View {
        List(items ?? []) { item in
            if item.isFolder {
                NavigationLink(value: FolderPlace(server: place.server, item: item)) { Label(item.name, systemImage: "folder") }
            } else {
                NavigationLink(value: DocumentSource.mac(server: place.server, id: item.id, name: item.name)) { FileRow(item: item) }
            }
        }
        .overlay {
            if let problem {
                ContentUnavailableView {
                    Label("Couldn’t open this folder", systemImage: "folder")
                } description: { Text(problem) } actions: { Button("Try Again") { Task { await load() } } }
            } else if items == nil {
                ProgressView()
            } else if items?.isEmpty == true {
                ContentUnavailableView("No Markdown files", systemImage: "folder")
            }
        }
        .navigationTitle(place.item.name)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        problem = nil
        do { items = try await library.contents(of: place) } catch is CancellationError {} catch {
            if items == nil { problem = error.shelfMessage }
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
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("owner/repo or a github.com address", text: $address)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .submitLabel(.go).onSubmit(find)
                } footer: { Text(message ?? "Works with public files, folders and repositories.") }
                if busy { ProgressView() }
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
                ToolbarItem(placement: .confirmationAction) { Button("Find", action: find).disabled(address.isEmpty || busy) }
            }
        }
    }

    private func finish(_ location: GitHubLocation) {
        dismiss()
        open(location)
    }

    private func find() {
        files = []
        guard let parsed = GitHubLocation.parse(address) else {
            message = GitHubError.badAddress.errorDescription
            return
        }
        if parsed.isFile { return finish(parsed) }
        location = parsed
        busy = true
        message = nil
        Task {
            do {
                files = try await GitHubClient.markdownFiles(in: parsed)
                if files.isEmpty { message = "There are no Markdown files there." }
            } catch { message = error.localizedDescription }
            busy = false
        }
    }
}
