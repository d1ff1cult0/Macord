import Foundation

enum Memory {
    /// Hands freed heap pages back to the system instead of letting malloc sit on them.
    static func trim() { malloc_zone_pressure_relief(nil, 0) }

    /// The number Activity Monitor shows in its Memory column.
    static var footprint: UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? info.phys_footprint : 0
    }
}
