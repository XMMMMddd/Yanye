import AppKit
import SwiftUI

@MainActor
final class MagpieConnectionWindow: NSWindowController, NSWindowDelegate {
    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 310),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Magpie 连接"
        window.contentMinSize = NSSize(width: 440, height: 280)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    override func showWindow(_ sender: Any?) {
        if let window, window.contentViewController == nil {
            let host = NSHostingController(rootView: MagpieConnectionView())
            host.sizingOptions = []
            window.contentViewController = host
        }
        super.showWindow(sender)
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
    }
}

private struct MagpieConnectionView: View {
    private struct CatalogRequest: Equatable {
        let port: String
        let revision: Int
    }

    private struct TestRequest: Equatable {
        let port: Int
        let modelID: String
    }

    private final class State: ObservableObject {
        @Published var models: [MagpieModel] = []
        @Published var refreshRevision = 0
        @Published var completedCatalog: CatalogRequest?
        @Published var catalogError: String?
        @Published var testRequest: TestRequest?
        @Published var testReply: String?
        @Published var testError: String?
    }

    @AppStorage(MagpieClient.portPreferenceKey) private var port = String(MagpieClient.defaultPort)
    @AppStorage(MagpieClient.modelPreferenceKey) private var modelID = ""
    @StateObject private var state = State()

    private var catalogRequest: CatalogRequest { CatalogRequest(port: port, revision: state.refreshRevision) }
    private var isLoading: Bool { state.completedCatalog != catalogRequest }
    private var currentModels: [MagpieModel] { isLoading ? [] : state.models }
    private var automaticModel: MagpieModel? { currentModels.first }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("砚页通过 Magpie 的本机网关连接模型。测试只发送一条固定消息，所选模型可能由远程服务运行。")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Text("本机网关端口")
                    TextField("本机网关端口", text: $port)
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .frame(width: 80)
                    Button("刷新模型") { state.refreshRevision += 1 }
                }
                .disabled(state.testRequest != nil)

                Picker("文本模型", selection: $modelID) {
                    Text(automaticModel.map { "自动 · \($0.title)" } ?? "自动").tag("")
                    if !modelID.isEmpty && !currentModels.contains(where: { $0.id == modelID }) {
                        Text(modelID).tag(modelID)
                    }
                    ForEach(currentModels) { model in
                        Text(model.title).tag(model.id)
                    }
                }
                .disabled(currentModels.isEmpty || state.testRequest != nil)

                HStack {
                    Button("测试连接", action: beginTest)
                        .buttonStyle(.borderedProminent)
                        .disabled(state.testRequest != nil || selectedModel == nil)
                    if state.testRequest != nil {
                        ProgressView("正在等待模型回复…").controlSize(.small)
                        Button("取消") { state.testRequest = nil }
                    } else if isLoading {
                        ProgressView("正在读取模型…").controlSize(.small)
                    }
                }

                if let catalogError = state.catalogError, !isLoading {
                    Text(catalogError).foregroundStyle(.secondary)
                } else if selectedModel == nil, !currentModels.isEmpty {
                    Text("所选模型目前不可用，请选择列表中的模型。")
                        .foregroundStyle(.secondary)
                }

                if let testError = state.testError {
                    Text(testError).foregroundStyle(.secondary)
                } else if let testReply = state.testReply {
                    Label("已收到模型回复", systemImage: "checkmark.circle")
                    Text(testReply)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .task(id: catalogRequest) { [catalogRequest] in await loadModels(catalogRequest) }
        .task(id: state.testRequest) { [testRequest = state.testRequest] in
            if let testRequest { await testConnection(testRequest) }
        }
        .onChange(of: modelID) { clearTestResult() }
        .onDisappear { state.testRequest = nil }
    }

    private var selectedModel: MagpieModel? {
        modelID.isEmpty ? automaticModel : currentModels.first { $0.id == modelID }
    }

    private func loadModels(_ request: CatalogRequest) async {
        clearTestResult()
        do {
            try await Task.sleep(for: .milliseconds(250))
            let available = try await MagpieClient.shared.models(port: Int(request.port) ?? 0)
            guard !Task.isCancelled, request == catalogRequest else { return }
            state.models = available
            state.catalogError = available.isEmpty ? "请在 Magpie 中启用支持文本输入和输出的模型。" : nil
        } catch {
            guard !Task.isCancelled, request == catalogRequest else { return }
            state.models = []
            state.catalogError = error.localizedDescription
        }
        state.completedCatalog = request
    }

    private func beginTest() {
        guard let selectedModel, let port = Int(port) else { return }
        clearTestResult()
        state.testRequest = TestRequest(port: port, modelID: selectedModel.id)
    }

    private func testConnection(_ request: TestRequest) async {
        do {
            let reply = try await MagpieClient.shared.respond(to: "Reply with exactly YANYE_MAGPIE_OK.",
                                                               modelID: request.modelID, port: request.port)
            guard !Task.isCancelled, state.testRequest == request else { return }
            state.testReply = reply
        } catch {
            guard !Task.isCancelled, state.testRequest == request else { return }
            state.testError = error.localizedDescription
        }
        state.testRequest = nil
    }

    private func clearTestResult() {
        state.testReply = nil
        state.testError = nil
    }
}
