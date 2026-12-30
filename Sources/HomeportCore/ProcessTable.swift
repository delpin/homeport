import Darwin
import Foundation

public struct Proc {
    public var ref: ProcRef
    public var parent: Int32
    public var group: Int32
    public var uid: uid_t
    public var name: String
    public var isZombie: Bool
}

/// Снимок процессов и слушаемых портов без внешних программ.
public enum ProcessTable {
    public static func all() -> [Int32: Proc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var list: [kinfo_proc] = []
        for _ in 0..<5 {
            var size = 0
            guard sysctl(&mib, 3, nil, &size, nil, 0) == 0 else { return [:] }
            size += 64 * MemoryLayout<kinfo_proc>.stride
            list = Array(repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
            size = list.count * MemoryLayout<kinfo_proc>.stride
            if sysctl(&mib, 3, &list, &size, nil, 0) == 0 {
                list.removeLast(list.count - size / MemoryLayout<kinfo_proc>.stride)
                break
            }
            list = [] // за это время процессов стало больше, пробуем ещё раз
        }
        var out: [Int32: Proc] = [:]
        out.reserveCapacity(list.count)
        for item in list {
            let p = convert(item)
            if p.ref.pid > 0 { out[p.ref.pid] = p }
        }
        return out
    }

    public static func one(_ pid: Int32) -> Proc? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var item = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard pid > 0, sysctl(&mib, 4, &item, &size, nil, 0) == 0, size > 0 else { return nil }
        return convert(item)
    }

    public static func isAlive(_ ref: ProcRef) -> Bool {
        guard let p = one(ref.pid) else { return false }
        return p.ref == ref && !p.isZombie
    }

    private static func convert(_ item: kinfo_proc) -> Proc {
        let start = item.kp_proc.p_un.__p_starttime
        let name = withUnsafeBytes(of: item.kp_proc.p_comm) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return Proc(ref: ProcRef(pid: item.kp_proc.p_pid, start: Int64(start.tv_sec) * 1_000_000 + Int64(start.tv_usec)),
                    parent: item.kp_eproc.e_ppid, group: item.kp_eproc.e_pgid, uid: item.kp_eproc.e_ucred.cr_uid,
                    name: name, isZombie: Int32(item.kp_proc.p_stat) == SZOMB)
    }

    /// Порты, которые слушает процесс.
    public static func listening(_ pid: Int32) -> Set<Int> {
        let need = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard need > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = Array(repeating: proc_fdinfo(), count: Int(need) / stride + 16)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
        guard got > 0 else { return [] }
        var ports: Set<Int> = []
        for fd in fds.prefix(Int(got) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.stride)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  Int(info.psi.soi_kind) == SOCKINFO_TCP,
                  info.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            let raw = UInt16(truncatingIfNeeded: info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport)
            ports.insert(Int(UInt16(bigEndian: raw)))
        }
        return ports
    }

    /// Аргументы и окружение. У системных программ macOS окружение не отдаёт.
    public static func arguments(_ pid: Int32) -> (args: [String], env: [String]) {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return ([], []) }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return ([], []) }
        let argc = Int(buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var i = 4
        while i < size && buf[i] != 0 { i += 1 } // путь к программе
        while i < size && buf[i] == 0 { i += 1 }
        var strings: [String] = []
        var from = i
        while i < size {
            if buf[i] == 0 {
                if strings.count >= argc && from == i { break }
                strings.append(String(decoding: buf[from..<i], as: UTF8.self))
                from = i + 1
            }
            i += 1
        }
        return (Array(strings.prefix(argc)), Array(strings.dropFirst(argc)))
    }

    public static func marker(_ pid: Int32) -> String? {
        let prefix = Marker.key + "="
        return arguments(pid).env.first { $0.hasPrefix(prefix) }.flatMap { Marker.run(from: String($0.dropFirst(prefix.count))) }
    }

    public static func folder(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }

    /// Отвечает ли кто-нибудь на порту. Видит и процессы других пользователей.
    public static func answers(port: Int) -> Bool {
        var v4 = sockaddr_in()
        v4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        v4.sin_family = sa_family_t(AF_INET)
        v4.sin_port = UInt16(port).bigEndian
        v4.sin_addr.s_addr = inet_addr("127.0.0.1")
        var v6 = sockaddr_in6()
        v6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        v6.sin6_family = sa_family_t(AF_INET6)
        v6.sin6_port = UInt16(port).bigEndian
        v6.sin6_addr = in6addr_loopback
        return connects(&v4, AF_INET) || connects(&v6, AF_INET6)
    }

    private static func connects<A>(_ address: inout A, _ family: Int32) -> Bool {
        let fd = socket(family, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<A>.size)) == 0
            }
        }
    }
}
