import SwiftUI

struct ReportsView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "Reports & History",
                systemImage: "chart.bar.xaxis",
                description: Text("Daily weight trends (7-day EMA), Week-over-Week & Month-over-Month calorie deficit charts, micronutrient gap alerts, and Home vs. Office Cafeteria vs. Restaurant breakdowns will be added in PR #5.")
            )
            .navigationTitle("Reports")
        }
    }
}
