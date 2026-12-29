import SwiftUI
#if !os(visionOS)
import AVFoundation
#endif

struct PairView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var message: String?
    @State private var pairingTask: Task<Void, Never>?
    @State private var camera = Self.hasCamera

    /// Apps on Apple Vision Pro can’t use the camera, so the code is pasted there.
    private static var hasCamera: Bool {
        #if os(visionOS)
        false
        #else
        AVCaptureDevice.default(for: .video) != nil
        #endif
    }

    var body: some View {
        NavigationStack {
            Form {
                #if !os(visionOS)
                if camera {
                    Section {
                        Scanner(found: pair, denied: { camera = false })
                            .frame(height: 280).listRowInsets(EdgeInsets())
                            .accessibilityLabel("Camera for scanning the pairing code")
                    } footer: { Text("On your Mac, choose File > Read on Your Phone, then point the camera at the code.") }
                }
                #endif
                Section {
                    SecureField("Pairing code", text: $code)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.go).onSubmit { pair(code) }
                        .disabled(pairingTask != nil)
                    if !camera {
                        PasteButton(payloadType: String.self) { copied in
                            code = copied.first ?? ""
                            pair(code)
                        }
                        .disabled(pairingTask != nil)
                    }
                } header: { Text(camera ? "Or paste the code" : "Paste the code") } footer: {
                    Text(message ?? instructions)
                        .foregroundStyle(message == nil ? Color.secondary : Color.red)
                }
                if pairingTask != nil { ProgressView("Connecting to your Mac…") }
            }
            .navigationTitle("Pair a Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { pairingTask?.cancel(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Pair") { pair(code) }.disabled(code.isEmpty || pairingTask != nil) }
            }
        }
        .onDisappear { pairingTask?.cancel() }
    }

    private var instructions: String {
        #if os(visionOS)
        "On your Mac, choose File > Read on Your Phone and click Copy Code. If both devices use the same Apple Account, you can paste it here."
        #else
        "Use Copy Code on your Mac and send it to this device."
        #endif
    }

    private func pair(_ text: String) {
        guard pairingTask == nil else { return }
        message = nil
        pairingTask = Task {
            defer { pairingTask = nil }
            do {
                let pairing = try ShelfPairing.parse(text)
                code = text // A scanned code can be retried after granting network access.
                try await library.pair(pairing)
                if !Task.isCancelled { dismiss() }
            } catch { if !Task.isCancelled { message = error.shelfMessage } }
        }
    }
}

#if !os(visionOS)
private struct Scanner: UIViewControllerRepresentable {
    var found: (String) -> Void
    var denied: () -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.found = found
        controller.denied = denied
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) { controller.found = found }

    final class Controller: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var found: (String) -> Void = { _ in }
        var denied: () -> Void = {}
        private let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "org.markdownshelf.scanner")
        private var preview: AVCaptureVideoPreviewLayer?
        private var lastCode: String?
        private var visible = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            visible = true
            AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
                DispatchQueue.main.async {
                    guard let self, self.visible else { return }
                    allowed ? self.start() : self.denied()
                }
            }
        }

        private func start() {
            if preview != nil { return startSession() }
            let output = AVCaptureMetadataOutput()
            guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else { return denied() }
            session.addInput(input)
            guard session.canAddOutput(output) else { return denied() }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            guard output.availableMetadataObjectTypes.contains(.qr) else { return denied() }
            output.metadataObjectTypes = [.qr]
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            preview = layer
            startSession()
        }

        private func startSession() {
            let session = session
            queue.async { session.startRunning() }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview?.frame = view.bounds
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            visible = false
            let session = session
            queue.async { session.stopRunning() }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard visible, let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue, text != lastCode else { return }
            lastCode = text
            found(text)
        }
    }
}
#endif
