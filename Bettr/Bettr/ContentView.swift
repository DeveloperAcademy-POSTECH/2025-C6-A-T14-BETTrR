import SwiftUI

@MainActor
struct ContentView: View {
    private let composition: AppComposition
    private let session: AccountSession
    @State private var scene: AccountScene

    init(composition: AppComposition) {
        self.init(session: AccountSession(composition: composition))
    }

    init(session: AccountSession) {
        self.session = session
        self.composition = session.composition
        _scene = State(initialValue: AccountScene(composition: session.composition))
    }

    var body: some View {
        @Bindable var router = scene.router

        NavigationStack(path: $router.path) {
            composition.makeHomeView(model: scene.home, importModel: scene.importer)
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .home:
                        composition.makeHomeView(model: scene.home, importModel: scene.importer)
                    case .scriptConfirm(let text, let title):
                        composition.makeScriptConfirmView(initialText: text, initialTitle: title)
                    case .memorization(let scriptId, let title):
                        composition.makeMemorizationView(scriptId: scriptId, scriptTitle: title)
                    }
                }
        }
        .environment(router)
        .environment(session)
        .onAppear { session.register(scene) }
        .onDisappear { session.unregister(scene) }
#if DEBUG
        .overlay(alignment: .bottomTrailing) {
            if AppLaunchContext.usesIsolatedDependencies,
               ProcessInfo.processInfo.arguments.contains("--script-confirm-ui-test"),
               router.path.isEmpty {
                Button("Open script confirm fixture") {
                    router.push(Route.scriptConfirm(initialText: "Hello world.", initialTitle: "UI regression"))
                }
                .accessibilityIdentifier("ui-test.open-script-confirm")
            }
        }
#endif
    }
}

#Preview {
    AsyncPreview(operation: { try await PreviewComposition.withDemoData() }) { composition in
        ContentView(composition: composition)
    }
}
