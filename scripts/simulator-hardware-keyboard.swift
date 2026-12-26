// Connects or disconnects a simulator's hardware keyboard, as Simulator.app's
// I/O > Keyboard menu does, through CoreSimulator's SimDevice method.
// Only the named simulator changes; the Simulator app's global preference is untouched.
// Usage: swift simulator-hardware-keyboard.swift <udid> <0|1>
//   0 disconnects the hardware keyboard, so the on-screen keyboard shows when a field is focused;
//   1 connects it again. Restore 1 when done so tools that type into the simulator still work.
import Foundation
import ObjectiveC

let args = CommandLine.arguments
guard args.count == 3, let wanted = Int(args[2]) else {
    print("usage: simulator-hardware-keyboard.swift <udid> <0|1>"); exit(2)
}
let udid = args[1].uppercased()
let developerDir = ProcessInfo.processInfo.environment["DEVELOPER_DIR"] ?? "/Applications/Xcode.app/Contents/Developer"
guard dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW) != nil,
      let contextClass = NSClassFromString("SimServiceContext") else {
    print("CoreSimulator not available"); exit(1)
}

typealias SharedContext = @convention(c) (AnyClass, Selector, NSString, UnsafeMutablePointer<NSError?>?) -> AnyObject?
let sharedSelector = NSSelectorFromString("sharedServiceContextForDeveloperDir:error:")
guard let sharedMethod = class_getClassMethod(contextClass, sharedSelector) else { print("no shared context"); exit(1) }
var error: NSError?
guard let context = unsafeBitCast(method_getImplementation(sharedMethod), to: SharedContext.self)(
    contextClass, sharedSelector, developerDir as NSString, &error) else {
    print("context failed: \(String(describing: error))"); exit(1)
}

typealias DeviceSet = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> AnyObject?
let setSelector = NSSelectorFromString("defaultDeviceSetWithError:")
guard let setMethod = class_getInstanceMethod(object_getClass(context), setSelector),
      let deviceSet = unsafeBitCast(method_getImplementation(setMethod), to: DeviceSet.self)(context, setSelector, &error),
      let devices = deviceSet.value(forKey: "devices") as? [NSObject] else {
    print("device set failed: \(String(describing: error))"); exit(1)
}
guard let device = devices.first(where: { ($0.value(forKey: "UDID") as? UUID)?.uuidString == udid }) else {
    print("no device \(udid)"); exit(1)
}

typealias SetKeyboard = @convention(c) (AnyObject, Selector, Bool, UInt8, UnsafeMutablePointer<NSError?>?) -> Bool
let keyboardSelector = NSSelectorFromString("setHardwareKeyboardEnabled:keyboardType:error:")
guard let keyboardMethod = class_getInstanceMethod(object_getClass(device), keyboardSelector) else {
    print("no keyboard setter"); exit(1)
}
let ok = unsafeBitCast(method_getImplementation(keyboardMethod), to: SetKeyboard.self)(
    device, keyboardSelector, wanted != 0, 0, &error)
print(ok ? "hardware keyboard \(wanted != 0 ? "connected" : "disconnected") on \(udid)" : "failed: \(String(describing: error))")
exit(ok ? 0 : 1)
