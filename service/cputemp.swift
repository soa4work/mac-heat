// Prints the hottest CPU core sensor (pACC/eACC) on Apple Silicon, in °C.
import Foundation
import IOKit
@_silgen_name("smcTemperatures") private func smcTemperatures(_ values: UnsafeMutablePointer<Int32>)
typealias Client = OpaquePointer
@_silgen_name("IOHIDEventSystemClientCreate") func create(_ a: CFAllocator?) -> Client
@_silgen_name("IOHIDEventSystemClientSetMatching") func setMatch(_ c: Client, _ m: CFDictionary)
@_silgen_name("IOHIDEventSystemClientCopyServices") func services(_ c: Client) -> CFArray?
@_silgen_name("IOHIDServiceClientCopyProperty") func prop(_ s: OpaquePointer, _ k: CFString) -> CFTypeRef?
@_silgen_name("IOHIDServiceClientCopyEvent") func event(_ s: OpaquePointer, _ t: Int64, _ a: Int32, _ b: Int64) -> OpaquePointer?
@_silgen_name("IOHIDEventGetFloatValue") func fval(_ e: OpaquePointer, _ f: Int32) -> Double

let c = create(kCFAllocatorDefault)
setMatch(c, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
var maxT = -1.0
for s in (services(c) as? [AnyObject]) ?? [] {
  let sp = OpaquePointer(Unmanaged.passUnretained(s).toOpaque())
  guard let name = prop(sp, "Product" as CFString) as? String,
        name.hasPrefix("pACC") || name.hasPrefix("eACC"),
        let e = event(sp, 15, 0, 0) else { continue }
  let t = fval(e, 15 << 16)
  if t > 0 && t < 150 { maxT = max(maxT, t) }
}
if maxT <= 0 {
  var values = [Int32](repeating: 0, count: 3)
  smcTemperatures(&values)
  maxT = Double(max(values[0], values[1]))
}
guard maxT > 0 else { exit(1) }
print(Int(maxT))
