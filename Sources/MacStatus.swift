// Mémoire libre et état thermique du Mac, tels que macOS les annonce.

import SwiftUI

struct MacStatus: Equatable {
    let free: UInt64  // octets, d’après le niveau de mémoire libre du noyau
    let pressure: Int  // 1 normale, 2 élevée, 4 critique
    let thermal: ProcessInfo.ThermalState

    static func current() -> MacStatus {
        func value(_ name: String) -> Int64 {
            var result: Int64 = 0
            var size = MemoryLayout<Int64>.size
            return sysctlbyname(name, &result, &size, nil, 0) == 0 ? result : 0
        }
        let level = max(0, value("kern.memorystatus_level"))
        return MacStatus(free: UInt64(value("hw.memsize")) / 100 * UInt64(level),
                         pressure: Int(value("kern.memorystatus_vm_pressure_level")),
                         thermal: ProcessInfo.processInfo.thermalState)
    }

    static func gigabytes(_ bytes: UInt64) -> String {
        String(format: "%.1f Go", Double(bytes) / 1_073_741_824).replacingOccurrences(of: ".", with: ",")
    }

    static func pressureColor(_ pressure: Int) -> Color { pressure >= 4 ? .red : pressure >= 2 ? .orange : .secondary }

    static func pressureLabel(_ pressure: Int) -> String? {
        pressure >= 4 ? "critique" : pressure >= 2 ? "élevée" : nil
    }

    /// `nil` quand tout va bien.
    static func thermalWarning(_ state: ProcessInfo.ThermalState) -> (text: String, color: Color)? {
        switch state {
        case .fair: ("Mac chaud", .orange)
        case .serious: ("Mac ralenti (chaleur)", .red)
        case .critical: ("Mac en surchauffe", .red)
        default: nil
        }
    }
}

struct MacStatusLine: View {
    let status: MacStatus

    var body: some View {
        let pressure = MacStatus.pressureLabel(status.pressure)
        let memoryText = pressure.map { "\(MacStatus.gigabytes(status.free)) de mémoire libre · pression \($0)" }
            ?? "\(MacStatus.gigabytes(status.free)) de mémoire libre"
        HStack(spacing: 10) {
            Label(memoryText, systemImage: "memorychip")
                .foregroundStyle(MacStatus.pressureColor(status.pressure))
                .help("Mémoire libre selon macOS. Orange ou rouge : pression mémoire élevée ou critique.")
            Spacer(minLength: 4)
            if let warning = MacStatus.thermalWarning(status.thermal) {
                Label(warning.text, systemImage: "thermometer.medium").foregroundStyle(warning.color)
                    .help("État thermique de macOS : le Mac ralentit.")
            }
        }
        .font(.caption2).monospacedDigit()
    }
}
