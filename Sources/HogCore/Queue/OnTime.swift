import Darwin

/// Threads that have to run when the machine is at its worst. The highest class an app can ask for (`userInteractive`) is not enough: with 130 threads waiting for eight cores such a thread woke up 0.9 s
/// late, and macOS took 1.4 s to tell it what runs. Something that takes 10 GB a second needs no more than that. macOS knows one more kind of thread, meant for sound: it says how often it needs how
/// little, and goes before everything else. Side by side for two minutes at a load of 300 it was late by 0 ms at most and not by 85, and had the list of all processes within 2 ms and not within 118.
///
/// It needs no privileges. Only for threads that do a few milliseconds of work and wait again: one that goes on and on is put back among the others by macOS itself.
public enum OnTime {
    /// For the thread that calls it, from now on: every so often it needs that much, and has to be done within so long. False when macOS does not agree; then it is one of the highest ordinary class.
    @discardableResult
    public static func now(everyMs: Double = 50, needsMs: Double = 5, withinMs: Double = 20) -> Bool {
        var policy = thread_time_constraint_policy(period: ticks(everyMs), computation: ticks(needsMs), constraint: ticks(withinMs), preemptible: 1)
        let count = mach_msg_type_number_t(MemoryLayout<thread_time_constraint_policy>.size / MemoryLayout<integer_t>.size)
        let done = withUnsafeMutablePointer(to: &policy) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_policy_set(pthread_mach_thread_np(pthread_self()), thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, count) }
        } == KERN_SUCCESS
        if !done { pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0) }
        return done
    }

    /// How much the calling thread has said that it needs, in milliseconds; `nil` = it is an ordinary one.
    static var needsMs: Double? {
        var policy = thread_time_constraint_policy(), isDefault: boolean_t = 0
        var count = mach_msg_type_number_t(MemoryLayout<thread_time_constraint_policy>.size / MemoryLayout<integer_t>.size)
        let told = withUnsafeMutablePointer(to: &policy) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_policy_get(pthread_mach_thread_np(pthread_self()), thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, &count, &isDefault) }
        } == KERN_SUCCESS
        return told && isDefault == 0 ? Double(policy.computation) / Double(ticks(1)) : nil
    }

    private static func ticks(_ ms: Double) -> UInt32 {
        var base = mach_timebase_info_data_t()
        guard mach_timebase_info(&base) == KERN_SUCCESS, base.numer > 0 else { return UInt32(ms * 1e6) }
        return UInt32(ms * 1e6 * Double(base.denom) / Double(base.numer))
    }
}
