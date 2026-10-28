import Foundation

/// A tiny SVG path parser for the drawings Candy ships (M, L, Q, T and Z, absolute
/// or relative). It returns absolute segments, so the app can draw them with any
/// graphics API and tests can check them without one.
enum SVGPath {
    struct Point: Equatable {
        var x: Double
        var y: Double
    }

    enum Segment: Equatable {
        case move(Point)
        case line(Point)
        case quad(control: Point, to: Point)
        case close
    }

    static func parse(_ d: String) -> [Segment] {
        let tokens = tokenize(d)
        var segments: [Segment] = []
        var index = 0
        var command: Character = "M"
        var current = Point(x: 0, y: 0)
        var start = current
        var lastControl: Point? = nil

        func number() -> Double? {
            guard index < tokens.count, case .number(let value) = tokens[index] else { return nil }
            index += 1
            return value
        }

        while index < tokens.count {
            if case .command(let c) = tokens[index] {
                command = c
                index += 1
                if c == "Z" || c == "z" {
                    segments.append(.close)
                    current = start
                    lastControl = nil
                    continue
                }
            }
            let relative = command.isLowercase
            func point() -> Point? {
                guard let x = number(), let y = number() else { return nil }
                return relative ? Point(x: current.x + x, y: current.y + y) : Point(x: x, y: y)
            }
            switch command.uppercased() {
            case "M":
                guard let p = point() else { return segments }
                segments.append(.move(p))
                current = p
                start = p
                lastControl = nil
                // Extra pairs after a move are implicit line-tos.
                command = relative ? "l" : "L"
            case "L":
                guard let p = point() else { return segments }
                segments.append(.line(p))
                current = p
                lastControl = nil
            case "Q":
                guard let c = point() else { return segments }
                guard let p = point() else { return segments }
                // Both points of a relative Q are relative to the segment's start (`current`).
                segments.append(.quad(control: c, to: p))
                current = p
                lastControl = c
            case "T":
                let control = lastControl.map { Point(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                guard let p = point() else { return segments }
                segments.append(.quad(control: control, to: p))
                current = p
                lastControl = control
            default:
                index += 1 // unsupported command: skip a token rather than loop forever
            }
        }
        return segments
    }

    private enum Token { case command(Character), number(Double) }

    private static func tokenize(_ d: String) -> [Token] {
        var tokens: [Token] = []
        var buffer = ""
        func flush() {
            if let value = Double(buffer) { tokens.append(.number(value)) }
            buffer = ""
        }
        for ch in d {
            if "MmLlQqTtZz".contains(ch) {
                flush()
                tokens.append(.command(ch))
            } else if ch == "-" {
                // A minus starts a new number unless it follows an exponent.
                if let last = buffer.last, last == "e" || last == "E" { buffer.append(ch) }
                else { flush(); buffer.append(ch) }
            } else if ch == "." {
                // "2.6.8" is "2.6" then ".8".
                if buffer.contains(".") { flush() }
                buffer.append(ch)
            } else if ch.isNumber || ch == "e" || ch == "E" {
                buffer.append(ch)
            } else {
                flush() // spaces and commas
            }
        }
        flush()
        return tokens
    }
}
