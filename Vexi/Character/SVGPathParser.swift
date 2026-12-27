import CoreGraphics

// Milestone 21a: turns the path text of an SVG shape (its `d` attribute) into a CGPath.
// It reads only the commands the companion art uses: absolute M, L, H, V, C and Z. Any
// other command, a missing number or a path that does not start with M gives nil, so a
// wrong file fails a test instead of drawing something odd.
enum SVGPathParser {
    private enum Token: Equatable {
        case command(Character)
        case number(Double)
    }

    static func path(from text: String) -> CGPath? {
        guard let tokens = tokenise(text), case .command("M")? = tokens.first else { return nil }
        let path = CGMutablePath()
        var current = CGPoint.zero
        var start = CGPoint.zero
        var hasPoint = false
        var index = 0

        // The next `count` numbers, or nil when the text runs out or meets a command.
        func numbers(_ count: Int) -> [Double]? {
            guard index + count <= tokens.count else { return nil }
            var values: [Double] = []
            for offset in 0..<count {
                guard case .number(let value) = tokens[index + offset] else { return nil }
                values.append(value)
            }
            index += count
            return values
        }
        func nextIsNumber() -> Bool {
            if index < tokens.count, case .number = tokens[index] { return true }
            return false
        }

        while index < tokens.count {
            guard case .command(let command) = tokens[index] else { return nil }
            index += 1
            switch command {
            case "M":
                guard let first = numbers(2) else { return nil }
                current = CGPoint(x: first[0], y: first[1])
                start = current
                path.move(to: current)
                hasPoint = true
                // More pairs after a move are lines.
                while nextIsNumber() {
                    guard let pair = numbers(2) else { return nil }
                    current = CGPoint(x: pair[0], y: pair[1])
                    path.addLine(to: current)
                }
            case "L":
                guard hasPoint else { return nil }
                repeat {
                    guard let pair = numbers(2) else { return nil }
                    current = CGPoint(x: pair[0], y: pair[1])
                    path.addLine(to: current)
                } while nextIsNumber()
            case "H":
                guard hasPoint else { return nil }
                repeat {
                    guard let value = numbers(1) else { return nil }
                    current = CGPoint(x: value[0], y: current.y)
                    path.addLine(to: current)
                } while nextIsNumber()
            case "V":
                guard hasPoint else { return nil }
                repeat {
                    guard let value = numbers(1) else { return nil }
                    current = CGPoint(x: current.x, y: value[0])
                    path.addLine(to: current)
                } while nextIsNumber()
            case "C":
                guard hasPoint else { return nil }
                repeat {
                    guard let curve = numbers(6) else { return nil }
                    current = CGPoint(x: curve[4], y: curve[5])
                    path.addCurve(to: current,
                                  control1: CGPoint(x: curve[0], y: curve[1]),
                                  control2: CGPoint(x: curve[2], y: curve[3]))
                } while nextIsNumber()
            case "Z":
                guard hasPoint else { return nil }
                path.closeSubpath()
                current = start
            default:
                return nil
            }
        }
        return path
    }

    // Splits the text into command letters and numbers. nil on anything that is neither.
    private static func tokenise(_ text: String) -> [Token]? {
        var tokens: [Token] = []
        let characters = Array(text)
        var position = 0
        while position < characters.count {
            let character = characters[position]
            if character == " " || character == "," || character == "\n" || character == "\t" || character == "\r" {
                position += 1
            } else if character.isLetter {
                tokens.append(.command(character))
                position += 1
            } else if character == "-" || character == "+" || character == "." || character.isASCII && character.isNumber {
                var end = position + 1
                var seenDot = character == "."
                while end < characters.count {
                    let next = characters[end]
                    if next.isASCII && next.isNumber {
                        end += 1
                    } else if next == "." && !seenDot {
                        seenDot = true
                        end += 1
                    } else {
                        break
                    }
                }
                guard let value = Double(String(characters[position..<end])), value.isFinite else { return nil }
                tokens.append(.number(value))
                position = end
            } else {
                return nil
            }
        }
        return tokens
    }
}
