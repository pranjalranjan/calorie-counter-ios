import SwiftUI

struct RootTabView: View {
    @EnvironmentObject private var container: AppContainer
    @State private var selectedTab: Tab = .today

    enum Tab: Hashable {
        case today
        case log
        case reports
        case profile
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            TodayView(onGoToProfile: { selectedTab = .profile })
                .tabItem {
                    Label("Today", systemImage: "sun.max.fill")
                }
                .tag(Tab.today)

            MealCaptureView(onGoToProfile: { selectedTab = .profile })
                .tabItem {
                    Label("Log", systemImage: "plus.circle.fill")
                }
                .tag(Tab.log)

            ReportsView()
                .tabItem {
                    Label("Reports", systemImage: "chart.bar.xaxis")
                }
                .tag(Tab.reports)

            ProfileView()
                .tabItem {
                    Label("Profile", systemImage: "person.crop.circle")
                }
                .tag(Tab.profile)
        }
    }
}
