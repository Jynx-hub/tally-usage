import Foundation

enum Timestamp {
    /// "2026-12-21T08:05:18.749Z" → unix seconds (fraction dropped).
    static func seconds(_ s: String?) -> Int64? {
        guard let s else { return nil }
        let u = Array(s.utf8)
        guard u.count >= 19 else { return nil }
        func num(_ a: Int, _ b: Int) -> Int? {
            var v = 0
            for i in a..<b {
                let c = u[i]
                guard c >= 48 && c <= 57 else { return nil }
                v = v * 10 + Int(c - 48)
            }
            return v
        }
        guard let year = num(0, 4), let month = num(5, 7), let day = num(8, 10),
              let hour = num(11, 13), let minute = num(14, 16), let second = num(17, 19) else { return nil }
        var t = tm()
        t.tm_year = Int32(year - 1900)
        t.tm_mon = Int32(month - 1)
        t.tm_mday = Int32(day)
        t.tm_hour = Int32(hour)
        t.tm_min = Int32(minute)
        t.tm_sec = Int32(second)
        var secs = Int64(timegm(&t))
        // Honor an explicit "+HH:MM" / "-HH:MM" offset; "Z" needs nothing.
        var i = 19
        while i < u.count, u[i] != UInt8(ascii: "+"), u[i] != UInt8(ascii: "-"), u[i] != UInt8(ascii: "Z") { i += 1 }
        if i + 5 < u.count, u[i] != UInt8(ascii: "Z"), let oh = num(i + 1, i + 3), let om = num(i + 4, i + 6) {
            let offset = Int64(oh * 3600 + om * 60)
            secs += u[i] == UInt8(ascii: "+") ? -offset : offset
        }
        return secs
    }
}
