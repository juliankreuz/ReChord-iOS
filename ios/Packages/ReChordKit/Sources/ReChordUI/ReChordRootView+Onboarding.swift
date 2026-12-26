// ReChordUI — Fresh-install onboarding presentation modifier for ReChordRootView.
// Extracted into a sibling file to keep ReChordRootView strictly under the 1,000-line cap.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordDesignSystem
import ReChordFeatureUI
import ReChordNetwork
import SwiftUI

extension View {
    func rechordOnboardingPresentation(
        settings: AppSettings,
        online: OnlineMusicStore,
        listenTogether: ListenTogetherStore,
        reduceDynamicBlur: Bool
    ) -> some View {
        let isPresented = Binding<Bool>(
            get: { !settings.hasCompletedOnboarding },
            set: { showing in
                if !showing {
                    settings.hasCompletedOnboarding = true
                }
            }
        )
        #if os(iOS)
        return self.fullScreenCover(isPresented: isPresented) {
            OnboardingView(
                settings: settings,
                online: online,
                listenTogether: listenTogether,
                onComplete: {
                    settings.hasCompletedOnboarding = true
                }
            )
            .environment(\.rechordReduceDynamicBlur, reduceDynamicBlur)
            .interactiveDismissDisabled(true)
        }
        #else
        return self.sheet(isPresented: isPresented) {
            OnboardingView(
                settings: settings,
                online: online,
                listenTogether: listenTogether,
                onComplete: {
                    settings.hasCompletedOnboarding = true
                }
            )
            .environment(\.rechordReduceDynamicBlur, reduceDynamicBlur)
            .interactiveDismissDisabled(true)
        }
        #endif
    }
}
