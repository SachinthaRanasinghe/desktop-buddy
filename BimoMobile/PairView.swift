import AVFoundation
import SwiftUI

struct PairView: View {
    let client: BimoClient
    @State private var scanning = false
    @State private var typing = false
    @State private var code = ""

    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 20) {
                    VStack(spacing: 14) {
                        BimoFigure(size: 180, mood: client.status == .connecting ? .working : .hello)
                        VStack(spacing: 6) {
                            Text("Hi, I'm Bimo").font(.system(.largeTitle, design: .rounded).weight(.bold))
                            Text("I do tasks on your Mac. You give them from here, follow along and approve the important steps.").font(.subheadline).foregroundStyle(.primary.opacity(0.75))
                        }
                        .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 22).padding(.top, 26).padding(.bottom, 28).frame(maxWidth: .infinity)
                    .background { Look.sky.overlay(alignment: .top) { Circle().fill(Look.shine).frame(width: 230, height: 230) } }
                    .clipShape(Look.rounded(28))
                    Text("Connect in three steps").font(.system(.headline, design: .rounded)).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                    VStack(alignment: .leading, spacing: 16) {
                        step(1, "On your Mac, open Bimo's **Settings**, then **iPhone**.")
                        step(2, "Turn on **Let my iPhone reach Bimo**.")
                        step(3, "Choose **Pair an iPhone** and scan the code.")
                    }
                    .padding(18).frame(maxWidth: .infinity, alignment: .leading).card()
                }
                .padding(20).frame(maxWidth: .infinity, minHeight: space.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 14) {
                if client.status == .connecting {
                    HStack(spacing: 10) { ProgressView(); Text("Connecting to your Mac…").foregroundStyle(.secondary) }
                    Button("Cancel") { client.forget() }.buttonStyle(SoftButtonStyle())
                } else {
                    Button { scanning = true } label: { Label("Scan Code", systemImage: "qrcode.viewfinder") }.buttonStyle(BigButtonStyle())
                    Button("Enter the code instead") { typing = true }.buttonStyle(.plain).font(.body.weight(.medium)).foregroundStyle(Look.tint).padding(.vertical, 6)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 12)
        }
        .background(Look.background)
        .sheet(isPresented: $scanning) { ScannerSheet { scanning = false; client.pair(code: $0) } }
        .alert("Pairing code", isPresented: $typing) {
            TextField("BIMO1:…", text: $code).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Pair") { client.pair(code: code); code = "" }
            Button("Cancel", role: .cancel) { code = "" }
        } message: { Text("Choose Copy Code Instead on the Mac, then paste it here.") }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)").font(.subheadline.weight(.semibold)).foregroundStyle(Look.tint)
                .frame(width: 28, height: 28).background(Look.tint.opacity(0.13), in: Circle())
            Text(text)
        }
    }
}

private struct ScannerSheet: View {
    let found: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var allowed: Bool?

    var body: some View {
        NavigationStack {
            Group {
                switch allowed {
                case true?: CodeScanner(found: found).ignoresSafeArea(edges: .bottom)
                case false?:
                    ContentUnavailableView {
                        Label("No camera access", systemImage: "camera.fill")
                    } description: { Text("Allow the camera for Bimo in Settings, or enter the code instead.") } actions: {
                        Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                    }
                case nil: ProgressView()
                }
            }
            .navigationTitle("Scan the code on your Mac").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .task { allowed = await AVCaptureDevice.requestAccess(for: .video) }
    }
}

/// The camera, looking for a Bimo pairing code. Other QR codes are ignored.
private struct CodeScanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    func makeUIViewController(context: Context) -> Controller { Controller(found: found) }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController, @preconcurrency AVCaptureMetadataOutputObjectsDelegate {
        private let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "camera")
        private var preview: AVCaptureVideoPreviewLayer?
        private var found: ((String) -> Void)?

        init(found: @escaping (String) -> Void) { self.found = found; super.init(nibName: nil, bundle: nil) }
        required init?(coder: NSCoder) { nil }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else { return }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            view.layer.addSublayer(layer)
            preview = layer
            // Starting blocks for a moment, so not on the main thread.
            nonisolated(unsafe) let session = session
            queue.async { session.startRunning() }
        }

        override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); preview?.frame = view.bounds }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            nonisolated(unsafe) let session = session
            queue.async { session.stopRunning() }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard let text = objects.lazy.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first(where: { $0.hasPrefix("BIMO") }), let found else { return }
            self.found = nil
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            found(text)
        }
    }
}
