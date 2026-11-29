import Darwin
import Foundation
import Virtualization

final class StopMonitor: NSObject, VZVirtualMachineDelegate {
    var hostStopRequested = false

    func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        guard !hostStopRequested else { return }
        print("GUEST_DID_STOP")
        fflush(stdout)
        exit(0)
    }

    func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        fputs("VM_STOP_ERROR: \(error.localizedDescription)\n", stderr)
        exit(4)
    }
}

func fail(_ message: String, code: Int32 = 2) -> Never {
    fputs("ERROR: \(message)\n", stderr)
    exit(code)
}

guard CommandLine.arguments.count == 2 else {
    fail("usage: freestanding-vm IMAGE")
}

let configuration = VZVirtualMachineConfiguration()
configuration.platform = VZGenericPlatformConfiguration()
configuration.bootLoader = VZLinuxBootLoader(kernelURL: URL(fileURLWithPath: CommandLine.arguments[1]))
configuration.cpuCount = 1
configuration.memorySize = 256 * 1024 * 1024

do {
    try configuration.validate()
} catch {
    fail(error.localizedDescription)
}

let queue = DispatchQueue(label: "adamas.freestanding-vm")
let virtualMachine = VZVirtualMachine(configuration: configuration, queue: queue)
let monitor = StopMonitor()

queue.async {
    virtualMachine.delegate = monitor
    virtualMachine.start { result in
        if case .failure(let error) = result {
            fail("VM_START_ERROR: \(error.localizedDescription)")
        }
        print("VM_STARTED")
        fflush(stdout)
        queue.asyncAfter(deadline: .now() + .seconds(3)) {
            monitor.hostStopRequested = true
            print("HOST_TIMEOUT")
            fflush(stdout)
            virtualMachine.stop { error in
                if let error {
                    fputs("HOST_STOP_ERROR: \(error.localizedDescription)\n", stderr)
                    exit(5)
                }
                print("HOST_STOP_COMPLETE")
                fflush(stdout)
                exit(3)
            }
        }
    }
}

dispatchMain()
