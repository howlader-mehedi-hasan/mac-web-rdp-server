import Foundation
import CoreGraphics

class InputInjector {
    
    // Key mapping from JS KeyboardEvent.code to CGKeyCode (ANSI standard layout)
    let keyMap: [String: CGKeyCode] = [
        "KeyA": 0, "KeyS": 1, "KeyD": 2, "KeyF": 3, "KeyH": 4, "KeyG": 5, "KeyZ": 6, "KeyX": 7, "KeyC": 8, "KeyV": 9,
        "KeyB": 11, "KeyQ": 12, "KeyW": 13, "KeyE": 14, "KeyR": 15, "KeyY": 16, "KeyT": 17, "Digit1": 18, "Digit2": 19,
        "Digit3": 20, "Digit4": 21, "Digit6": 22, "Digit5": 23, "Equal": 24, "Digit9": 25, "Digit7": 26, "Minus": 27,
        "Digit8": 28, "Digit0": 29, "BracketRight": 30, "KeyO": 31, "KeyU": 32, "BracketLeft": 33, "KeyI": 34, "KeyP": 35,
        "Enter": 36, "KeyL": 37, "KeyJ": 38, "Quote": 39, "KeyK": 40, "Semicolon": 41, "Backslash": 42, "Comma": 43,
        "Slash": 44, "KeyN": 45, "KeyM": 46, "Period": 47, "Tab": 48, "Space": 49, "Backquote": 50, "Backspace": 51,
        "Escape": 53, "MetaLeft": 55, "MetaRight": 54, "ShiftLeft": 56, "CapsLock": 57, "AltLeft": 58, "ControlLeft": 59, 
        "ShiftRight": 60, "AltRight": 61, "ControlRight": 62, "ArrowLeft": 123, "ArrowRight": 124, "ArrowDown": 125, "ArrowUp": 126,
        "F1": 122, "F2": 120, "F3": 99, "F4": 118, "F5": 96, "F6": 97, "F7": 98, "F8": 100, "F9": 101, "F10": 109, "F11": 103, "F12": 111,
        "Delete": 117, "Fn": 63
    ]
    
    var currentDisplayID: CGDirectDisplayID?
    var isMultiMode = false
    var totalBounds: CGRect = .zero
    var isLeftMouseDown = false
    var isRightMouseDown = false
    
    init() {
        self.currentDisplayID = CGMainDisplayID()
    }
    
    func setDisplay(_ id: CGDirectDisplayID?) {
        self.currentDisplayID = id
        self.isMultiMode = false
    }
    
    func setMultiMode(totalBounds: CGRect) {
        self.isMultiMode = true
        self.totalBounds = totalBounds
    }
    
    func handleInput(json: [String: Any], type: String) {
        switch type {
        case "mousemove", "mousedown", "mouseup":
            if let xNorm = json["x"] as? Double,
               let yNorm = json["y"] as? Double,
               let button = json["button"] as? Int {
                handleMouseEvent(type: type, xNorm: xNorm, yNorm: yNorm, button: button)
            }
        case "mousemove_relative":
            if let dx = json["dx"] as? Double,
               let dy = json["dy"] as? Double {
                handleRelativeMouseEvent(dx: dx, dy: dy)
            }
        case "keydown", "keyup":

            if let keyCodeStr = json["keyCode"] as? String,
               let keyCode = keyMap[keyCodeStr] {
                handleKeyEvent(type: type, keyCode: keyCode)
            }
        case "scroll":
            if let dx = json["deltaX"] as? Double,
               let dy = json["deltaY"] as? Double {
                handleScrollEvent(deltaX: dx, deltaY: dy)
            }
        case "char":
            if let charStr = json["char"] as? String {
                handleCharEvent(charStr)
            }
        default:
            break
        }
    }
    
    func handleCharEvent(_ charStr: String) {
        let utf16 = Array(charStr.utf16)
        if let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true) {
            event.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
            event.post(tap: .cghidEventTap)
        }
    }
    
    func handleRelativeMouseEvent(dx: Double, dy: Double) {
        let currentPos = CGEvent(source: nil)?.location ?? .zero
        let newPoint = CGPoint(x: currentPos.x + dx, y: currentPos.y + dy)
        if let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: newPoint, mouseButton: .left) {
            event.post(tap: .cghidEventTap)
        }
    }
    
    func handleScrollEvent(deltaX: Double, deltaY: Double) {
        if let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(-deltaY), wheel2: Int32(-deltaX), wheel3: 0) {
            event.post(tap: .cghidEventTap)
        }
    }
    
    func handleMouseEvent(type: String, xNorm: Double, yNorm: Double, button: Int) {
        let x: Double
        let y: Double
        
        if isMultiMode {
            x = Double(totalBounds.origin.x) + (xNorm * Double(totalBounds.width))
            y = Double(totalBounds.origin.y) + (yNorm * Double(totalBounds.height))
        } else if let id = currentDisplayID {
            let displayBounds = CGDisplayBounds(id)
            x = Double(displayBounds.origin.x) + (xNorm * Double(displayBounds.width))
            y = Double(displayBounds.origin.y) + (yNorm * Double(displayBounds.height))
        } else {
            return
        }
        
        let point = CGPoint(x: x, y: y)
        var eventType: CGEventType = .mouseMoved
        var mouseButton: CGMouseButton = .left
        
        if type == "mousedown" {
            if button == 2 {
                eventType = .rightMouseDown
                mouseButton = .right
                isRightMouseDown = true
            } else {
                eventType = .leftMouseDown
                mouseButton = .left
                isLeftMouseDown = true
            }
        } else if type == "mouseup" {
            if button == 2 {
                eventType = .rightMouseUp
                mouseButton = .right
                isRightMouseDown = false
            } else {
                eventType = .leftMouseUp
                mouseButton = .left
                isLeftMouseDown = false
            }
        } else if type == "mousemove" {
            if isLeftMouseDown {
                eventType = .leftMouseDragged
                mouseButton = .left
            } else if isRightMouseDown {
                eventType = .rightMouseDragged
                mouseButton = .right
            } else {
                eventType = .mouseMoved
                mouseButton = .left
            }
        }
        
        if let event = CGEvent(mouseEventSource: nil, mouseType: eventType, mouseCursorPosition: point, mouseButton: mouseButton) {
            event.post(tap: .cghidEventTap)
        }
    }
    
    func handleKeyEvent(type: String, keyCode: CGKeyCode) {
        let isKeyDown = (type == "keydown")
        if let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: isKeyDown) {
            event.post(tap: .cghidEventTap)
        }
    }
}


