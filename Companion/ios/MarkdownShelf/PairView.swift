import SwiftUI
#if !os(visionOS)
import AVFoundation
#endif

struct PairView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var message: String?
    @State private var busy = false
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
                    TextField("Pairing code", text: $code)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.go).onSubmit { pair(code) }
                    if !camera {
                        PasteButton(payloadType: String.self) { copied in
                            code = copied.first ?? ""
                            pair(code)
                        }
                    }
                } header: { Text(camera ? "Or paste the code" : "Paste the code") } footer: {
                    Text(message ?? instructions)
                        .foregroundStyle(message == nil ? Color.secondary : Color.red)
                }
                if busy { ProgressView("Connecting to your Mac…") }
            }
            .navigationTitle("Pair a Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Pair") { pair(code) }.disabled(code.isEmpty || busy) }
            }
        }
    }

    private var instructions: String {
        #if os(visionOS)
        "On your Mac, choose File > Read on Your Phone and click Copy Code. If both devices use the same Apple Account, you can paste it here."
        #else
        "Use Copy Code on your Mac and send it to this device."
        #endif
    }

    private func pair(_ text: String) {
        guard !busy else { return }
        busy = true
        message = nil
        Task {
            do {
                try await library.pair(try ShelfPairing.parse(text))
                dismiss()
            } catch { message = error.shelfMessage }
            busy = false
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
        private var preview: AVCaptureVideoPreviewLayer?
        private var lastCode: String?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            AVCaptureDevice.requestAccess(for: .video) { allowed in
                DispatchQueue.main.async { allowed ? self.start() : self.denied() }
            }
        }

        private func start() {
            let output = AVCaptureMetadataOutput()
            guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input), session.canAddOutput(output) else { return denied() }
            session.addInput(input)
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            preview = layer
            let session = session
            DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview?.frame = view.bounds
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            let session = session
            DispatchQueue.global(qos: .userInitiated).async { session.stopRunning() }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue, text != lastCode else { return }
            lastCode = text
            found(text)
        }
    }
}
#endif
