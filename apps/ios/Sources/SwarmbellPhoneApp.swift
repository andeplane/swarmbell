import SwiftUI
import UserNotifications

@MainActor
final class PhoneNotifications: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate, ObservableObject {
  @Published var openedAlert = false
  @Published var receivedAlert = false

  func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    return true
  }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse) async {
    await MainActor.run { self.openedAlert = true }
  }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
    willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
    await MainActor.run { self.receivedAlert = true }
    return [.banner, .sound]
  }
}

@main
struct SwarmbellPhoneApp: App {
  @UIApplicationDelegateAdaptor(PhoneNotifications.self) private var notifications
  @StateObject private var model = SwarmbellPhoneModel()
  @StateObject private var purchase = AwayPurchase()
  @State private var selectedTab = 0
  @Environment(\.scenePhase) private var phase
  var body: some Scene {
    WindowGroup {
      PhoneTabs(model: model, away: model.away, purchase: purchase,
        notifications: notifications, selectedTab: $selectedTab)
        .task(id: phase) {
          #if DEBUG
            guard NSClassFromString("XCTestCase") == nil else { return }
          #endif
          if phase == .background { model.stop(); return }
          guard phase == .active else { return }
          model.start()
          await purchase.start()
          if model.away.session?.remote == true {
            UIApplication.shared.registerForRemoteNotifications()
            await model.away.refresh()
          }
        }
    }
  }
}

struct PhoneTabs: View {
  @ObservedObject var model: SwarmbellPhoneModel
  @ObservedObject var away: PhoneAway
  @ObservedObject var purchase: AwayPurchase
  @ObservedObject var notifications: PhoneNotifications
  @Binding var selectedTab: Int
  @State private var showLocalAlert = false

  var body: some View {
    TabView(selection: $selectedTab) {
      AgentsView(model: model).tabItem { Label("Agents", systemImage: "bell") }.tag(0)
      AwayView(model: model, away: away, purchase: purchase)
        .tabItem { Label("Away", systemImage: "bell.badge") }.tag(3)
      PhoneStatisticsView(model: model).tabItem { Label("Statistics", systemImage: "chart.bar.xaxis") }.tag(1)
      NavigationStack { PairingView(model: model) }
        .tabItem { Label("Connection", systemImage: "desktopcomputer") }.tag(2)
    }
    .tint(.blue)
    .onOpenURL { url in
      guard url.scheme == "swarmbell" else { return }
      switch url.host {
      case "statistics": selectedTab = 1
      case "connection": selectedTab = 2
      case "agents": selectedTab = 0
      case "away": selectedTab = 3
      default: break
      }
    }
    .onChange(of: model.receivedAt) { old, new in
      if old == nil && new != nil && selectedTab == 2 { selectedTab = 0 }
      if let snapshot = model.snapshot, model.isCurrent(at: Date()) { away.observe(snapshot) }
    }
    .onChange(of: notifications.openedAlert, initial: true) { _, value in
      if value {
        selectedTab = 3
        notifications.openedAlert = false
        Task { await away.refresh() }
      }
    }
    .onChange(of: notifications.receivedAlert) { _, value in
      if value {
        notifications.receivedAlert = false
        Task { await away.refresh() }
      }
    }
    .sensoryFeedback(.warning, trigger: away.localBell)
    .onChange(of: away.localBell) { _, _ in showLocalAlert = selectedTab != 3 }
    .alert("Swarmbell Away", isPresented: $showLocalAlert) {
      Button("View runs") { selectedTab = 3 }
      Button("Dismiss", role: .cancel) {}
    } message: { Text(away.message ?? "Your watched runs have changed.") }
  }
}
