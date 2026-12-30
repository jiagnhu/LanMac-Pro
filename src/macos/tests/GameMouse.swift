
func check(_ good: Bool, _ what: String, line: Int = #line) {
    guard good else { print("FAIL \(what), line \(line): \(posted.map { ($0.type.rawValue, $0.location) })"); exit(1) }
}
let injector = MacInputInjector(bounds: CGRect(x: 0, y: 0, width: 1512, height: 982))
// What games read, as they read it.
func last() -> (type: CGEventType, at: CGPoint, dx: CGFloat, dy: CGFloat, button: Int) {
    let ev = posted.last!, seen = NSEvent(cgEvent: ev)!
    return (ev.type, ev.location, seen.deltaX, seen.deltaY, Int(ev.getIntegerValueField(.mouseEventButtonNumber)))
}
injector.handleGameMouse(.move(dx: 25, dy: -10))
injector.handleGameMouse(.move(dx: 5, dy: 5))
let second = posted.removeLast()
check(last() == (.mouseMoved, CGPoint(x: 425, y: 290), 25, -10, 0), "moves the pointer from where it is")
posted.append(second)
check(last().at == CGPoint(x: 430, y: 295), "the next one goes on from there, although the system is not that far")
usleep(6000)
injector.handleGameMouse(.move(dx: 5, dy: 5))
check(last().at == CGPoint(x: 405, y: 305), "a game that has put the pointer back keeps it")
pointer = CGPoint(x: 1510, y: 2); usleep(6000)
injector.handleGameMouse(.move(dx: 900, dy: -700))
check(last() == (.mouseMoved, CGPoint(x: 1511, y: 0), 900, -700, 0), "at the edge the view still turns")
pointer = CGPoint(x: 400, y: 300); usleep(6000)
injector.handleGameMouse(.button(1, down: true))
check(last().type == .rightMouseDown && last().at == pointer, "aims where the pointer is")
injector.handleGameMouse(.move(dx: -3, dy: 0))
check(last().type == .rightMouseDragged && last().dx == -3, "turns while the button is held")
injector.handleGameMouse(.button(0, down: true)); injector.handleGameMouse(.button(0, down: false))
check(posted.suffix(2).map(\.type) == [.leftMouseDown, .leftMouseUp], "and shoots")
injector.handleGameMouse(.button(3, down: true))
check(last().type == .otherMouseDown && last().button == 3, "side button")
injector.handleGameMouse(.button(3, down: false))
check(last().type == .otherMouseUp && last().button == 3, "side button up")
injector.handleGameMouse(.button(4, down: true))
posted = []
injector.releaseAllInputs()
let released = posted.map { ($0.type, Int($0.getIntegerValueField(.mouseEventButtonNumber))) }
check(released.contains { $0 == (.otherMouseUp, 4) } && released.contains { $0.0 == .rightMouseUp } && !released.contains { $0.0 == .leftMouseUp }, "nothing stays pressed after the connection ends")
check(posted.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == LANMAC_INJECTED_TAG }, "marked as ours")
posted = []
injector.handleMouseMove(0, 65535)
check(last().at == CGPoint(x: 0, y: 981), "the usual mouse is as before")
injector.handleMouseBtn(2, true, 32768, 32768)
check(last().type == .otherMouseDown && last().button == 2, "and its middle button")
print("PASS game mouse on the controlled Mac, no event left this test")
