import AppKit
import EndlessLoCore
import Foundation

/// Network work belongs to the application. Rust owns the transport and decides
/// which foreground request, if any, still has permission to attach a deck.
@MainActor
final class GenerationController: ObservableObject {
    enum Mode { case local, once, continuous }
    enum Installation: Equatable {
        case ready, missing, downloading(Double), paused, failed, space, busy
    }
    @Published private(set) var installation: Installation = .ready
    @Published private(set) var mode: Mode = .local
    @Published private(set) var notice: GenerationLabel?
    @Published private(set) var connecting = false
    @Published private(set) var connected = false
    private var engine: OpaquePointer?
    private var installer: ModelInstaller?
    private var installTask: Task<Void, Never>?
    private var login: Task<Void, Never>?
    private var authorization: SunoAuthorization?
    private var current: SunoRequest?
    private var nextPoll = ContinuousClock.now
    private var generation: Task<Void, Never>?

    init(engine: OpaquePointer?, modelsDirectory: String?) {
        self.engine = engine
        if let path = endlesslo_missing_model_destination(modelsDirectory) {
            defer { endlesslo_free_string(path) }
            installer = ModelInstaller(destination: URL(fileURLWithPath: String(cString: path)))
            installation = .missing
        }
    }

    func shutdown() {
        installTask?.cancel()
        login?.cancel()
        generation?.cancel()
        authorization = nil
        engine = nil
    }

    func download() {
        guard let installer, installTask == nil else { return }
        installation = .downloading(0)
        installTask = Task { [weak self] in
            defer { self?.installTask = nil }
            do {
                try await installer.install { [weak self] progress in
                    Task { @MainActor in
                        guard case .downloading = self?.installation else { return }
                        self?.installation = .downloading(progress)
                    }
                }
                self?.installation = .ready
                endlesslo_models_installed(self?.engine)
            } catch {
                if Task.isCancelled { self?.installation = .paused }
                else if case ModelInstaller.Failure.space = error { self?.installation = .space }
                else if case ModelInstaller.Failure.busy = error { self?.installation = .busy }
                else { self?.installation = .failed }
            }
        }
    }

    func pauseDownload() { installTask?.cancel() }

    func connect() {
        guard !connecting else { return }
        connecting = true
        notice = nil
        login = Task { [weak self] in
            let auth = SunoAuthorization()
            defer { self?.connecting = false }
            do {
                try await auth.signIn()
                try Task.checkCancellation()
                self?.authorization = auth
                self?.connected = true
            } catch {
                if !Task.isCancelled { self?.notice = .loginFailed }
            }
        }
    }

    func disconnect() {
        login?.cancel()
        useLocal()
        authorization = nil
        connected = false
        notice = nil
    }

    func useLocal() {
        mode = .local
        generation?.cancel()
        current = nil
        endlesslo_set_suno(engine, false)
    }

    func start(_ choice: Mode) {
        guard choice != .local, connected, mode == .local else { return }
        notice = nil
        mode = choice
        nextPoll = .now
        endlesslo_set_suno(engine, true)
    }

    #if DEBUG
    func previewSettings(installation: Installation, connected: Bool) {
        self.installation = installation
        self.connected = connected
    }
    #endif

    private func pending() -> SunoRequest? {
        guard let json = endlesslo_suno_request_json(engine) else { return nil }
        defer { endlesslo_free_string(json) }
        return try? JSONDecoder().decode(SunoRequest.self, from: Data(String(cString: json).utf8))
    }

    func poll(playing: Bool) {
        guard mode != .local, let authorization, ContinuousClock.now >= nextPoll else { return }
        // Do not re-encode and parse the pending plan at the display refresh rate.
        nextPoll = .now + .milliseconds(200)
        guard endlesslo_suno_enabled(engine) else {
            useLocal()
            notice = .fallback
            return
        }
        let plan = pending()
        guard current != plan else { return }
        generation?.cancel()
        if current != nil && mode == .once {
            useLocal()
            return
        }
        current = nil
        guard let plan, playing else { return }
        current = plan
        generation = Task { [weak self] in
            do {
                // Coalesce rapid station changes before even checking credits.
                try await Task.sleep(for: .milliseconds(450))
                let client = try await SunoMCP(token: authorization.token())
                let pcm = try await client.generate(plan) { [weak self] in
                    self?.canSpend(plan) == true
                }
                try Task.checkCancellation()
                self?.finish(plan, samples: pcm, error: nil)
            } catch {
                guard !Task.isCancelled else { return }
                self?.finish(plan, samples: [], error: error as? SunoError ?? .unavailable)
            }
        }
    }

    private func canSpend(_ plan: SunoRequest) -> Bool {
        var snap = EndlessLoSnapshot()
        return current == plan && pending() == plan && endlesslo_poll_snapshot(engine, &snap) && snap.is_playing
    }

    private func finish(_ plan: SunoRequest, samples: [Float], error: SunoError?) {
        guard current == plan, let engine else { return }
        let accepted = samples.withUnsafeBufferPointer {
            endlesslo_finish_suno(engine, plan.id, $0.baseAddress, $0.count)
        }
        guard accepted else { return }
        current = nil
        if let error {
            useLocal()
            switch error {
            case .authorization:
                disconnect()
                notice = .loginFailed
            case .credits: notice = .outOfCredits
            case .unavailable, .playback: notice = .fallback
            }
        } else if mode == .once {
            useLocal()
        }
    }
}
