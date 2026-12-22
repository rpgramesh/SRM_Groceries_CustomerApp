import Flutter
import PassKit
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)

    // Apple Wallet hook: Dart sends a server URL that must return a
    // signed .pkpass (Pass Type ID certificate stays on the server).
    // Without that server this returns setup-pending, never fake success.
    if let controller = window?.rootViewController as? FlutterViewController {
      let channel = FlutterMethodChannel(
        name: "com.kisaanfoods.customer/apple_wallet",
        binaryMessenger: controller.binaryMessenger
      )
      channel.setMethodCallHandler { [weak self] call, result in
        guard call.method == "addPassFromUrl" else {
          result(FlutterMethodNotImplemented)
          return
        }
        guard PKAddPassesViewController.canAddPasses() else {
          result(FlutterError(
            code: "wallet_unavailable",
            message: "Apple Wallet is not available on this device.",
            details: nil
          ))
          return
        }
        let args = call.arguments as? [String: Any]
        guard let urlText = args?["url"] as? String,
              let url = URL(string: urlText),
              url.scheme == "https" else {
          result(FlutterError(
            code: "setup_pending",
            message: "Apple Wallet setup pending: signed .pkpass server not configured.",
            details: nil
          ))
          return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let payload = args?["passPayload"],
           let data = try? JSONSerialization.data(withJSONObject: payload) {
          request.httpBody = data
        }
        URLSession.shared.dataTask(with: request) { data, response, error in
          DispatchQueue.main.async {
            if let error = error {
              result(FlutterError(
                code: "pass_download_failed",
                message: error.localizedDescription,
                details: nil
              ))
              return
            }
            guard let data = data,
                  let pass = try? PKPass(data: data),
                  let addController = PKAddPassesViewController(pass: pass) else {
              result(FlutterError(
                code: "invalid_pass",
                message: "Server did not return a valid signed Apple Wallet pass.",
                details: nil
              ))
              return
            }
            self?.window?.rootViewController?.present(
              addController,
              animated: true
            ) {
              result(true)
            }
          }
        }.resume()
      }
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
