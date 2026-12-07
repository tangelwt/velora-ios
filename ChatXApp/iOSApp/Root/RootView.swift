import SwiftUI
import ChatXCore

struct RootView: View {

    @AppStorage("chatx.onboardingCompleted") private var onboardingCompleted: Bool = false
    @AppStorage("chatx.theme") private var themePref: ThemePref = .pureWhite
    var body: some View {
        GlobalCompanionPrototypeRootView()
            .background(ChatXColors.themedBackdropView().ignoresSafeArea())
    }
}

#Preview("Root — onboarded") {
    RootView()
        .onAppear {
            UserDefaults.standard.set(true, forKey: "chatx.onboardingCompleted")
        }
}

#Preview("Root — first launch") {
    RootView()
        .onAppear {
            UserDefaults.standard.set(false, forKey: "chatx.onboardingCompleted")
        }
}
