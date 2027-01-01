import SwiftUI

@main
struct OpenFuseMobileApp: App {
    @UIApplicationDelegateAdaptor(OpenFuseMobileAppDelegate.self) private var appDelegate
    @StateObject private var model = MobileLibraryModel()
    @AppStorage("openfuse.appearance") private var appearance = "system"

    private var colorScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var body: some Scene {
        WindowGroup {
            MobileRootView()
                .environmentObject(model)
                .preferredColorScheme(colorScheme)
        }
    }
}
