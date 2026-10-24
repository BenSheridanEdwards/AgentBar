import Foundation
import Testing
@testable import AgentBarKit

struct MCPLineFramerTests {
    @Test
    func `split chunks reassemble and deliver complete lines in order`() {
        var framer = MCPLineFramer()
        #expect(framer.append(Data(#"{"jsonrpc":"2.0","id":1,"meth"#.utf8)).isEmpty)
        #expect(framer.append(Data("od\":\"ping\"}\nsecond\nthi".utf8)) == [
            .line(Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8)),
            .line(Data("second".utf8)),
        ])
        #expect(framer.append(Data("rd\n".utf8)) == [.line(Data("third".utf8))])
        #expect(framer.finish().isEmpty)
    }

    @Test
    func `carriage return newline strips exactly one trailing carriage return`() {
        var framer = MCPLineFramer()
        #expect(framer.append(Data("first\r".utf8)).isEmpty)
        #expect(framer.append(Data("\nsecond\r\r\n".utf8)) == [
            .line(Data("first".utf8)),
            .line(Data("second\r".utf8)),
        ])
    }

    @Test
    func `blank lines are skipped without trimming payload whitespace`() {
        var framer = MCPLineFramer()
        #expect(framer.append(Data("\n\r\n \t\r\n  {} \t\n".utf8)) == [.line(Data("  {} \t".utf8))])
        #expect(framer.append(Data(" \t\r".utf8)).isEmpty)
        #expect(framer.finish().isEmpty)
    }

    @Test(arguments: ["\n", "\r\n"])
    func `exactly one MiB is delivered as a complete line`(_ ending: String) {
        var framer = MCPLineFramer()
        let payload = Data(repeating: 0x78, count: 1_048_576)
        #expect(framer.append(payload).isEmpty)
        if ending == "\r\n" { #expect(framer.append(Data([0x0D])).isEmpty) }
        #expect(framer.append(Data([0x0A])) == [.line(payload)])
        #expect(framer.finish().isEmpty)
    }

    @Test(arguments: ["\n", "\r\n"])
    func `one byte over one MiB reports oversize once and recovers on the next line`(_ ending: String) {
        var framer = MCPLineFramer()
        var chunk = Data(repeating: 0x78, count: 1_048_577)
        chunk.append(Data((ending + "{}" + ending).utf8))
        #expect(framer.append(chunk) == [.oversized, .line(Data("{}".utf8))])
        #expect(framer.finish().isEmpty)
    }

    @Test(arguments: ["x", "\r"])
    func `carriage return beyond the cap becomes oversized when another payload byte follows`(_ next: String) {
        var framer = MCPLineFramer(maxLineBytes: 4)
        #expect(framer.append(Data("1234\r".utf8)).isEmpty)
        #expect(framer.append(Data(next.utf8)) == [.oversized])
        #expect(framer.append(Data("discarded\r\nnext\r\n".utf8)) == [.line(Data("next".utf8))])
        #expect(framer.finish().isEmpty)
    }

    @Test
    func `EOF accepts a trailing carriage return after exactly the line cap`() {
        var framer = MCPLineFramer(maxLineBytes: 4)
        #expect(framer.append(Data("1234\r".utf8)).isEmpty)
        #expect(framer.finish() == [.line(Data("1234".utf8))])
        #expect(framer.finish().isEmpty)
    }

    @Test
    func `fragmented overflow discards through newline without repeating the error`() {
        var framer = MCPLineFramer(maxLineBytes: 4)
        #expect(framer.append(Data("1234".utf8)).isEmpty)
        #expect(framer.append(Data("5".utf8)) == [.oversized])
        #expect(framer.append(Data("discarded".utf8)).isEmpty)
        #expect(framer.append(Data("\r\nnext\n".utf8)) == [.line(Data("next".utf8))])
    }

    @Test
    func `each oversized line produces one error and preserves adjacent valid lines`() {
        var framer = MCPLineFramer(maxLineBytes: 4)
        #expect(framer.append(Data("ok\n12345\n123456\nend\n".utf8)) == [
            .line(Data("ok".utf8)),
            .oversized,
            .oversized,
            .line(Data("end".utf8)),
        ])
    }

    @Test
    func `EOF delivers the trailing fragment only once`() {
        var framer = MCPLineFramer()
        #expect(framer.append(Data("{}\r".utf8)).isEmpty)
        #expect(framer.finish() == [.line(Data("{}".utf8))])
        #expect(framer.finish().isEmpty)
    }

    @Test
    func `EOF after overflow does not deliver discarded bytes or another error`() {
        var framer = MCPLineFramer(maxLineBytes: 4)
        #expect(framer.append(Data("12345".utf8)) == [.oversized])
        #expect(framer.append(Data("discarded".utf8)).isEmpty)
        #expect(framer.finish().isEmpty)
        #expect(framer.finish().isEmpty)
    }

    @Test
    func `line limits count UTF8 bytes and accept sliced data chunks`() {
        var framer = MCPLineFramer(maxLineBytes: 4)
        let chunk = Data("prefixéé\nééx\n{}\n".utf8)
        #expect(framer.append(chunk.dropFirst(6)) == [
            .line(Data("éé".utf8)),
            .oversized,
            .line(Data("{}".utf8)),
        ])
    }
}
