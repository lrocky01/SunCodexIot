import Foundation
import CoreFoundation

// Reproduce a host scheduling hazard without sending any desktop input.
let loop = CFRunLoopGetCurrent()
let tracking = CFRunLoopMode(rawValue:"StickC.test-tracking" as CFString)
CFRunLoopAddCommonMode(loop, tracking)
var legacy = 0, common = 0
let defaultTimer = Timer.scheduledTimer(withTimeInterval:0.01,repeats:true) { _ in legacy += 1 }
let commonTimer = Timer(timeInterval:0.01,repeats:true) { _ in common += 1 }
RunLoop.current.add(commonTimer,forMode:.common)
CFRunLoopRunInMode(tracking,0.25,false)
assert(legacy == 0, "Default timers should reproduce tracking-mode suspension")
assert(common >= 10, "Common-mode timer must continue while tracking")
CFRunLoopRunInMode(.defaultMode,0.06,false)
assert(legacy > 0, "Default timer resumes after tracking")
defaultTimer.invalidate();commonTimer.invalidate()
print("PASS: default timer suspended in tracking mode; common timer kept running. This proves a scheduling hazard, not the cause of historical BLE gaps.")
