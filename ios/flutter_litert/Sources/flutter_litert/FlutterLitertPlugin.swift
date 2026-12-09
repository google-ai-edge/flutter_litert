import Flutter
import UIKit
import flutter_litert_custom_ops
import flutter_litert_delegate_symbols
import flutter_litert_npu_shim

public class FlutterLitertPlugin: NSObject, FlutterPlugin {
  public static func register(with registrar: FlutterPluginRegistrar) {
    FlutterLitertRetainFfiSymbols()
    FlutterLitertRetainCustomOps()
    // Dart FFI resolves the explicit Core ML NPU bridge via dlsym(RTLD_DEFAULT).
    FlutterLitertRetainLiteRtCoreMlNpuShim()
    let channel = FlutterMethodChannel(name: "flutter_litert", binaryMessenger: registrar.messenger())
    let instance = FlutterLitertPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getPlatformVersion":
      result("iOS " + UIDevice.current.systemVersion)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
