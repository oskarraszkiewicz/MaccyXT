import Darwin
import Foundation
import XCTest

/// Heavy synthetic benchmarks are opt-in so the routine suite stays fast.
/// The MaccyBenchmarks test plan sets `MACCY_RUN_BENCHMARKS=1`.
enum BenchmarkRun {
  static let environmentKey = "MACCY_RUN_BENCHMARKS"

  static var isEnabled: Bool {
    ProcessInfo.processInfo.environment[environmentKey] == "1"
  }

  static func skipUnlessEnabled() throws {
    try XCTSkipUnless(
      isEnabled,
      "Use the MaccyBenchmarks test plan or set \(environmentKey)=1 to measure synthetic benchmarks"
    )
  }
}

/// Repeatable wall-clock samples. Setup and warm-up are deliberately excluded.
struct SyntheticBenchmark {
  let name: String
  let scale: Int
  private(set) var milliseconds: [Double] = []
  private var cpuMilliseconds: [Double] = []

  mutating func sample<T>(_ operation: () async throws -> T) async rethrows -> T {
    let clock = ContinuousClock()
    let cpuStart = Self.cpuTime()
    let start = clock.now
    let value = try await operation()
    let elapsed = start.duration(to: clock.now).components
    milliseconds.append(Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15)
    cpuMilliseconds.append(max(0, Self.cpuTime() - cpuStart) * 1_000)
    return value
  }

  func report() throws {
    let ordered = milliseconds.sorted()
    XCTAssertFalse(ordered.isEmpty)
    guard !ordered.isEmpty else { return }
    func percentile(_ fraction: Double) -> Double {
      ordered[max(0, min(ordered.count - 1, Int(ceil(Double(ordered.count) * fraction)) - 1))]
    }
    let object: [String: Any] = [
      "name": name, "scale": scale, "samples": ordered.count,
      "p50_ms": percentile(0.5), "p95_ms": percentile(0.95),
      "min_ms": ordered[0], "max_ms": ordered[ordered.count - 1],
      "process_cpu_total_ms": cpuMilliseconds.reduce(0, +),
      "resident_mib": Self.residentMiB() as Any,
      "physical_footprint_mib": Self.physicalFootprintMiB(),
      "os": ProcessInfo.processInfo.operatingSystemVersionString,
      "thermal_state": ProcessInfo.processInfo.thermalState.rawValue,
      "low_power_mode": ProcessInfo.processInfo.isLowPowerModeEnabled,
      "processors": ProcessInfo.processInfo.activeProcessorCount
    ]
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    print("MACCY_BENCHMARK " + String(decoding: data, as: UTF8.self))
  }

  // Whole test-host process, not a per-cache allocation estimate. Keep these
  // observations separate from assertions: allocator/framework caches can stay
  // resident even when every resource owned by the application was released.
  static func reportMemory(_ phase: String, cycle: Int) throws {
    let data = try JSONSerialization.data(withJSONObject: [
      "phase": phase, "cycle": cycle, "resident_mib": residentMiB(),
      "physical_footprint_mib": physicalFootprintMiB()
    ], options: [.sortedKeys])
    print("MACCY_MEMORY " + String(decoding: data, as: UTF8.self))
  }

  private static func physicalFootprintMiB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
  }

  private static func cpuTime() -> Double {
    var usage = rusage()
    guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
      + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
  }

  private static func residentMiB() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
      }
    }
    return result == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : -1
  }
}
