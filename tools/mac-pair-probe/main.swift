import Foundation
import IOBluetooth
import Darwin
setbuf(stdout, nil)
let args = Array(CommandLine.arguments.dropFirst())
guard args.count == 2, ["--info", "--pair"].contains(args[0]),
      args[1].range(of: "^[0-9a-fA-F]{2}(:[0-9a-fA-F]{2}){5}$", options: .regularExpression) != nil,
      let device = IOBluetoothDevice(addressString: args[1]) else {
    fputs("Usage: mac-pair-probe --info|--pair aa:bb:cc:dd:ee:ff\n", stderr); exit(2)
}
print("name=\(device.name ?? "unknown") address=\(device.addressString ?? "unknown") paired=\(device.isPaired()) connected=\(device.isConnected())")
if args[0] == "--info" { exit(0) }
final class PairDelegate: NSObject, IOBluetoothDevicePairDelegate {
    func devicePairingStarted(_ sender: Any!) { print("pairing started") }
    func devicePairingConnecting(_ sender: Any!) { print("connecting") }
    func devicePairingConnected(_ sender: Any!) { print("baseband connected") }
    func devicePairingPINCodeRequest(_ sender: Any!) {
        print("Unexpected legacy PIN request; not supplying a guessed PIN.")
    }
    func devicePairingUserConfirmationRequest(_ sender: Any!, numericValue: BluetoothNumericValue) {
        print("Numeric comparison requested: \(numericValue); not auto-confirmed.")
    }
    func devicePairingFinished(_ sender: Any!, error: IOReturn) {
        let d = (sender as? IOBluetoothDevicePair)?.device()
        print("pairing finished error=\(error) paired=\(d?.isPaired() ?? false) connected=\(d?.isConnected() ?? false)")
        exit(error == 0 && d?.isPaired() == true ? 0 : 1)
    }
}
let delegate = PairDelegate()
let pairing = IOBluetoothDevicePair(device: device)!
pairing.delegate = delegate
let result = pairing.start()
print("start result=\(result)")
if result != 0 { exit(1) }
Timer.scheduledTimer(withTimeInterval: 45, repeats: false) { _ in
    pairing.stop(); print("Pairing timed out"); exit(1)
}
RunLoop.main.run()
