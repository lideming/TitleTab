// Run ./test.sh
import Foundation
var failures = 0
func check(_ name: String, _ ok: Bool) { print(ok ? "ok  " : "FAIL", name); if !ok { failures += 1 } }
func win(_ id: UInt32, _ title: String, app: String = "code", pid: Int32 = 1) -> PinCandidate {
    PinCandidate(id: id, pid: pid, app: app, title: title)
}
func pin(_ title: String, id: UInt32 = 99, pid: Int32 = 1, app: String = "code") -> Pin {
    Pin(app: app, title: title, windowID: id, pid: pid)
}

check("same window survives a title change",
      resolvePins([1: pin("a", id: 5)], [win(4, "a"), win(5, "b")])[1] == PinMatch(id: 5, exact: true))
check("same id in a restarted app is not trusted",
      resolvePins([1: pin("a", id: 5, pid: 9)], [win(5, "b"), win(6, "a")])[1] == PinMatch(id: 6, exact: true))
check("unread counters are ignored",
      resolvePins([1: pin("(3) Inbox")], [win(1, "x"), win(2, "(12) Inbox")])[1] == PinMatch(id: 2, exact: true))
check("project name matches when the file changed",
      resolvePins([1: pin("a.swift — TitleTab")], [win(1, "b.ts — web"), win(2, "c.swift — TitleTab")])[1] == PinMatch(id: 2, exact: false))
check("a part shared by all windows does not count",
      resolvePins([1: pin("GitHub - Me")], [win(1, "News - Me"), win(2, "Mail - Me")])[1] == PinMatch(id: 1, exact: false))
check("falls back to the app's most recent window",
      resolvePins([1: pin("gone")], [win(7, "z", app: "other"), win(3, "x"), win(4, "y")])[1] == PinMatch(id: 3, exact: false))
check("never matches another app",
      resolvePins([1: pin("a")], [win(1, "a", app: "other")]).isEmpty)
let two = resolvePins([1: pin("gone"), 2: pin("x")], [win(3, "x"), win(4, "y")])
check("a guess does not steal a better match", two[2]?.id == 3 && two[1]?.id == 4)
check("two slots never share a window", resolvePins([1: pin("a"), 2: pin("b")], [win(3, "x")]).count == 1)
testEligibleApps()
testSwitcher()
exit(failures == 0 ? 0 : 1)
