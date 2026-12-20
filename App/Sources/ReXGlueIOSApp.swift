import SwiftUI

@main
struct ReXGlueIOSApp: App {
    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        let fw = Bundle.main.privateFrameworksURL?.path ?? ""
        selftest_set_frameworks_dir(fw)
        if let docs = docs {
            selftest_set_documents_dir(docs.path)
            let logPath = docs.appendingPathComponent("rexglue-ios-crash.log").path
            crashlog_install(logPath)
            crashlog_set_rexglue_logs(docs.appendingPathComponent("rexglue/logs").path)
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
        }
    }
}
