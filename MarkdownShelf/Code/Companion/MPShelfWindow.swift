import CoreImage.CIFilterBuiltins
import SwiftUI

@objc(MPShelfWindow) final class ShelfWindow: NSObject, NSWindowDelegate {
    @objc(sharedWindow) static let shared = ShelfWindow()
    private var window: NSWindow?

    @objc func show() {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: ShelfView(server: .shared)))
            window.title = "Read on Your Phone"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { ShelfServer.shared.endPairing() }
}

private struct ShelfView: View {
    @ObservedObject var server: ShelfServer
    @State private var folders = FolderAccess.shared.projectFolders

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Share with paired phones", isOn: Binding(get: { server.enabled }, set: server.setEnabled))
                    .toggleStyle(.switch)
                Text(server.enabled ? server.status : "Paired phones can read your recent files and project folders while this app is open on the same network. They can’t change anything.")
                    .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let error = server.saveError {
                Text(error).foregroundColor(.red).fixedSize(horizontal: false, vertical: true)
                Button("Try Saving Again") { server.retrySave() }
            }
            if server.enabled {
                if let pairing = server.pairing, let url = pairing.url {
                    HStack(alignment: .top, spacing: 16) {
                        if let code = Self.qr(url.absoluteString) {
                            Image(nsImage: code).interpolation(.none).resizable().frame(width: 200, height: 200)
                                .accessibilityLabel("Pairing code")
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Scan this with the phone app.")
                            Text("It works for 10 minutes and for one phone. Anyone who scans it can read your shared files.")
                                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                            Button("Copy Code") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(url.absoluteString, forType: .string)
                            }
                            Button("Cancel") { server.endPairing() }
                        }
                    }
                } else {
                    Button("Pair a Phone…") { server.beginPairing() }.disabled(server.readyPort == nil)
                }
                section("Phones", empty: "No phones paired yet.", server.phones) { phone in
                    Text(phone.name).lineLimit(1).help(phone.name)
                    if let seen = phone.lastSeen {
                        Text(seen, style: .date).foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("Remove") { server.remove(phone) }
                }
                section("Project folders", empty: "Folders you open with File > Open Folder appear here.",
                        folders.map(Folder.init)) { folder in
                    Text(folder.url.lastPathComponent).lineLimit(1).help(folder.url.path)
                    Spacer()
                    Button("Stop Sharing") {
                        FolderAccess.shared.forgetProject(folder.url)
                        folders = FolderAccess.shared.projectFolders
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 460, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            folders = FolderAccess.shared.projectFolders
        }
    }

    private struct Folder: Identifiable {
        var url: URL
        var id: String { url.path }
    }

    private func section<Item: Identifiable, Row: View>(_ title: String, empty: String, _ items: [Item],
                                                        @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            if items.isEmpty { Text(empty).foregroundColor(.secondary) }
            if items.count > 4 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(items) { item in HStack { row(item) } }
                    }
                    .padding(.trailing, 12)
                }
                .frame(height: 120)
            } else {
                ForEach(items) { item in HStack { row(item) } }
            }
        }
    }

    private static func qr(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: output.extent.size)
    }
}
