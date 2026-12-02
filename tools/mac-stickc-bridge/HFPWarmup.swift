import CoreAudio
import Foundation
import IOBluetooth

/// Opens only the paired controller's output. Core Audio owns the SCO transport.
final class HFPWarmup {
    private static let worker = DispatchQueue(label: "SunCodexIot.HFP.setup")
    private let renderQueue = DispatchQueue(label: "SunCodexIot.HFP.silence")
    private let lock = NSLock()
    private var stopped = false
    private var cancelled: Bool { lock.withLock { stopped } }
    private let address: String
    // Owned by worker, including disposal after cancellation or failed start.
    private var device: AudioDeviceID = 0
    private var io: AudioDeviceIOProcID?
    private var observer: Process?

    init(address: String) { self.address = address }

    func start(_ prepared: @escaping (Bool, String) -> Void) {
        openClassic { self.openOutput(prepared) } failed: { prepared(false, "Classic unavailable") }
    }

    // The system negotiates the HFP service after opening Classic Bluetooth.
    // The controller's status notification confirms service readiness.
    func reconnectService(_ completion: @escaping (Bool) -> Void) {
        openClassic { DispatchQueue.main.async { completion(true) } } failed: { completion(false) }
    }

    private func openClassic(_ connected: @escaping () -> Void, failed: @escaping () -> Void) {
        Self.worker.async {
            guard !self.cancelled else { return }
            guard IOBluetoothDevice(addressString: self.address)?.openConnection() == kIOReturnSuccess else {
                DispatchQueue.main.async(execute: failed)
                return
            }
            guard !self.cancelled else { return }
            connected()
        }
    }

    private func openOutput(_ prepared: @escaping (Bool, String) -> Void) {
        guard !cancelled else { return }
        let uid = address.replacingOccurrences(of: ":", with: "-").uppercased() + ":output"
        guard let output = AudioRoute.list(kAudioHardwarePropertyDevices).first(where: {
            AudioRoute.text($0, kAudioDevicePropertyDeviceUID)?.caseInsensitiveCompare(uid) == .orderedSame &&
            AudioRoute.word($0, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBluetooth &&
            AudioRoute.word($0, kAudioDevicePropertyDeviceIsAlive) == 1
        }) else {
            // The device may enter Core Audio after the Classic connection completes.
            Self.worker.asyncAfter(deadline: .now() + 0.25) { self.openOutput(prepared) }
            return
        }
        // HAL can render into its buffers before the Bluetooth transport is open.
        // Listen only for the paired output's new transport-ready event.
        guard observeTransport(prepared) else {
            DispatchQueue.main.async { prepared(false, "transport event unavailable") }
            return
        }
        device = output
        let created = AudioDeviceCreateIOProcIDWithBlock(&io, output, renderQueue) { _, _, _, buffers, _ in
            for buffer in UnsafeMutableAudioBufferListPointer(buffers) {
                if let data = buffer.mData, buffer.mDataByteSize > 0 {
                    memset(data, 0, Int(buffer.mDataByteSize))
                }
            }
        }
        guard created == noErr, let proc = io, !cancelled else {
            DispatchQueue.main.async { prepared(false, "output registration failed") }
            return
        }
        let status = AudioDeviceStart(output, proc)
        if status != noErr {
            DispatchQueue.main.async { prepared(false, "output start failed (\(status))") }
        }
    }

    private func observeTransport(_ prepared: @escaping (Bool, String) -> Void) -> Bool {
        let uid = address.uppercased() + "-tsco"
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        let filter = NSPredicate(format: "process == %@ AND category == %@ AND eventMessage CONTAINS %@ AND eventMessage ENDSWITH[c] %@",
                                 "bluetoothd", "Server.Audio", "BTAudioMsgIdTransportReady", uid)
        process.arguments = ["stream", "--level", "info", "--style", "ndjson", "--timeout", "9", "--predicate", filter.predicateFormat]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        observer = process
        // A single bounded stream, without storing events or polling the full log.
        DispatchQueue.global(qos: .utility).async {
            let reader = output.fileHandleForReading
            defer { try? reader.close() }
            var buffer = Data()
            while !self.cancelled {
                let data = reader.availableData
                guard !data.isEmpty else { break }
                buffer.append(data)
                while let end = buffer.firstIndex(of: 10) {
                    let line = buffer[..<end]
                    buffer = Data(buffer[buffer.index(after: end)...])
                    guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          let message = event["eventMessage"] as? String,
                          message.localizedCaseInsensitiveContains("msgID: BTAudioMsgIdTransportReady, for UID: " + uid)
                    else { continue }
                    Self.worker.async {
                        guard !self.cancelled else { return }
                        self.stopObserver()
                        DispatchQueue.main.async { prepared(true, "target SCO transport ready") }
                    }
                    return
                }
            }
            if !self.cancelled {
                DispatchQueue.main.async { prepared(false, "no target SCO event") }
            }
        }
        return true
    }

    private func stopObserver() {
        if let process = observer, process.isRunning { process.terminate() }
        observer = nil
    }

    func stop() {
        lock.withLock { stopped = true }
        Self.worker.async {
            self.stopObserver()
            guard let proc = self.io else { return }
            AudioDeviceStop(self.device, proc)
            AudioDeviceDestroyIOProcID(self.device, proc)
            self.io = nil
        }
    }
}
