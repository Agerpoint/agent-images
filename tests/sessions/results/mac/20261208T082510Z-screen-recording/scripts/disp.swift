import CoreGraphics
import Foundation
var ids = [CGDirectDisplayID](repeating: 0, count: 16)
var n: UInt32 = 0
let e = CGGetActiveDisplayList(16, &ids, &n)
print("CGGetActiveDisplayList err=\(e.rawValue) count=\(n)")
for i in 0..<Int(n) { let d = ids[i]; print("display \(d): \(CGDisplayPixelsWide(d))x\(CGDisplayPixelsHigh(d)) main=\(CGDisplayIsMain(d))") }
var on: UInt32 = 0
let e2 = CGGetOnlineDisplayList(16, &ids, &on)
print("CGGetOnlineDisplayList err=\(e2.rawValue) count=\(on)")
print("CGMainDisplayID=\(CGMainDisplayID())")
print("CGPreflightScreenCaptureAccess=\(CGPreflightScreenCaptureAccess())")
if let w = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] {
  print("on-screen windows: \(w.count)")
  for x in w.prefix(15) { print("  \(x[kCGWindowOwnerName as String] ?? "?") | \(x[kCGWindowName as String] ?? "") | layer \(x[kCGWindowLayer as String] ?? "?")") }
}
