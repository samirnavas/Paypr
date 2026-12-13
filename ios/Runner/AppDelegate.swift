import Flutter
import BackgroundTasks
import SwiftUI
import UIKit
import WidgetKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let refreshIdentifier = "com.paypr.app.widget-refresh"
  private let backgroundChannel = "paypr/widget_background"
  private let backgroundContextKey = "widget_background_context"
  private let recurringDueKey = "paypr_background_recurring_due"
  private let widgetData = UserDefaults(suiteName: "group.com.paypr.app")

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    if #available(iOS 10.0, *) {
      UNUserNotificationCenter.current().delegate = self as UNUserNotificationCenterDelegate
    }
    BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshIdentifier, using: .main) {
      [weak self] task in
      guard let self, let refresh = task as? BGAppRefreshTask else {
        task.setTaskCompleted(success: false)
        return
      }
      self.runWidgetRefresh(refresh)
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(widgetCalendarChanged),
      name: UIApplication.significantTimeChangeNotification, object: nil
    )
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let background = FlutterMethodChannel(
      name: backgroundChannel,
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    background.setMethodCallHandler { [weak self] call, result in
      guard call.method == "schedule", let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      let args = call.arguments as? [String: Any]
      UserDefaults.standard.set(args?["due"] as? NSNumber, forKey: self.recurringDueKey)
      self.scheduleWidgetRefresh()
      result(nil)
    }
    let appInfo = FlutterMethodChannel(
      name: "com.paypr.app/app_info",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    appInfo.setMethodCallHandler { call, result in
      guard call.method == "getVersion" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
      let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
      result(version.map { version in build.map { "\(version) (\($0))" } ?? version })
    }
    let widgetSetup = FlutterMethodChannel(
      name: "com.paypr.app/widget_setup",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    widgetSetup.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "isInstalled":
        if #available(iOS 14.0, *) {
          WidgetCenter.shared.getCurrentConfigurations { configurations in
            DispatchQueue.main.async {
              result(try? configurations.get().contains { $0.kind == "PayprWidget" })
            }
          }
        } else {
          result(nil)
        }
      case "showInstructions":
        let arguments = call.arguments as? [String: Any]
        result(self?.presentWidgetInstructions(dark: arguments?["dark"] as? Bool == true) ?? false)
      case "preview":
        guard #available(iOS 16.0, *),
              let arguments = call.arguments as? [String: Any] else {
          result(nil)
          return
        }
        result(self?.widgetPreview(
          expense: arguments["expense"] as? Bool == true,
          dark: arguments["dark"] as? Bool == true,
          currency: arguments["currency"] as? String ?? ""
        ))
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  @objc private func widgetCalendarChanged() {
    scheduleWidgetRefresh()
    WidgetCenter.shared.reloadTimelines(ofKind: "PayprWidget")
  }

  private func expenseScope() -> String? {
    guard let raw = widgetData?.string(forKey: backgroundContextKey),
          let bytes = raw.data(using: .utf8),
          let scope = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
          scope["expense"] as? Bool == true else { return nil }
    return raw
  }

  private func recurringDue() -> NSNumber? {
    UserDefaults.standard.object(forKey: recurringDueKey) as? NSNumber
  }

  private func widgetInstalled(_ done: @escaping (Bool) -> Void) {
    WidgetCenter.shared.getCurrentConfigurations { configurations in
      let installed = (try? configurations.get().contains { $0.kind == "PayprWidget" }) ?? false
      DispatchQueue.main.async { done(installed) }
    }
  }

  private func scheduleWidgetRefresh(notBefore: Date? = nil) {
    guard let scope = expenseScope() else {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: refreshIdentifier)
      return
    }
    widgetInstalled { [weak self] installed in
      guard let self, self.expenseScope() == scope else { return }
      let now = Date()
      let calendar = Calendar.current
      let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
      let due = self.recurringDue().map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
      let dates = [due, installed ? midnight : nil].compactMap { $0 }
      guard let first = dates.min() else {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: self.refreshIdentifier)
        return
      }
      let request = BGAppRefreshTaskRequest(identifier: self.refreshIdentifier)
      request.earliestBeginDate = max(first, notBefore ?? now)
      do {
        try BGTaskScheduler.shared.submit(request)
      } catch {
        NSLog("Paypr widget refresh scheduling deferred: %@", String(describing: error))
      }
    }
  }

  private func runWidgetRefresh(_ task: BGAppRefreshTask) {
    guard let scope = expenseScope() else {
      task.setTaskCompleted(success: true)
      return
    }
    let startingDue = recurringDue()
    var engine: FlutterEngine?
    var completed = false
    let finish: (Bool) -> Void = { [weak self] success in
      guard !completed else { return }
      completed = true
      task.expirationHandler = nil
      engine?.destroyContext()
      engine = nil
      task.setTaskCompleted(success: success)
      self?.scheduleWidgetRefresh(notBefore: success ? nil : Date().addingTimeInterval(3600))
    }
    task.expirationHandler = { DispatchQueue.main.async { finish(false) } }
    widgetInstalled { [weak self] installed in
      guard !completed, let self else { return }
      guard self.expenseScope() == scope, installed || startingDue != nil else {
        finish(true)
        return
      }
      let flutter = FlutterEngine(name: "paypr-widget-refresh", project: nil, allowHeadlessExecution: true)
      engine = flutter
      guard flutter.run(withEntrypoint: "widgetBackgroundMain") else {
        finish(false)
        return
      }
      GeneratedPluginRegistrant.register(with: flutter)
      let channel = FlutterMethodChannel(name: self.backgroundChannel, binaryMessenger: flutter.binaryMessenger)
      channel.setMethodCallHandler { call, result in
        guard call.method == "ready", !completed else {
          result(FlutterMethodNotImplemented)
          return
        }
        result(nil)
        channel.invokeMethod("run", arguments: installed) { reply in
          DispatchQueue.main.async {
            guard !completed else { return }
            guard let response = reply as? [String: Any] else {
              finish(false)
              return
            }
            if self.expenseScope() == response["context"] as? String,
               self.recurringDue() == startingDue {
              UserDefaults.standard.set(response["due"] as? NSNumber, forKey: self.recurringDueKey)
            }
            finish(true)
          }
        }
      }
    }
  }

  @available(iOS 16.0, *)
  private func widgetPreview(expense: Bool, dark: Bool, currency: String) -> FlutterStandardTypedData? {
    let entry = PayprEntry(
      date: Date(), companyName: "Paypr", companyId: "preview",
      currencySymbol: currency, mode: expense ? "expense" : "ledger",
      spendLabel: "Today", cashInAmount: "2,000", cashOutAmount: "1,000",
      todaySpendAmount: "\(currency) 2,000", spendProgressText: "Month: 2,000/4,000",
      spendPercentText: "50%", spendProgressPercent: 50,
      category1Name: "Food & Dining", category2Name: "Groceries", category3Name: "Travel",
      category1Percent: 45, category2Percent: 30, category3Percent: 25,
      lastSyncTimestamp: "", isPreview: true
    )
    let colors: SwiftUI.ColorScheme = dark ? .dark : .light
    let preview = Group {
      if expense {
        MediumExpenseWidgetView(entry: entry, colorScheme: colors)
      } else {
        MediumWidgetView(entry: entry, colorScheme: colors)
      }
    }
    .frame(width: 340, height: 164)
    .environment(\.colorScheme, colors)
    let renderer = ImageRenderer(content: preview)
    renderer.scale = 3
    guard let bytes = renderer.uiImage?.pngData() else { return nil }
    return FlutterStandardTypedData(bytes: bytes)
  }

  private func presentWidgetInstructions(dark: Bool) -> Bool {
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .filter { $0.activationState == .foregroundActive }
      .flatMap { $0.windows }
      .first(where: { $0.isKeyWindow })
    guard let presenter = window?.rootViewController,
          presenter.presentedViewController == nil else {
      return false
    }
    let sheet = UIAlertController(
      title: "Add the Paypr widget",
      message: """
      1. On your Home Screen, touch and hold an empty area until the apps jiggle.
      2. Tap Edit, then Add Widget. On older versions, tap the + button.
      3. Search for Paypr, choose a size, then tap Add Widget.
      4. Tap Done on the Home Screen.
      """,
      preferredStyle: .actionSheet
    )
    sheet.overrideUserInterfaceStyle = dark ? .dark : .light
    sheet.addAction(UIAlertAction(title: "Done", style: .default))
    if let popover = sheet.popoverPresentationController {
      popover.sourceView = presenter.view
      popover.sourceRect = CGRect(
        x: presenter.view.bounds.midX, y: presenter.view.bounds.maxY - 1,
        width: 1, height: 1
      )
      popover.permittedArrowDirections = []
    }
    presenter.present(sheet, animated: true)
    return true
  }
}
