// swiftc Parser.swift Transfer.swift Downloads.swift Intro.swift IntroTests.swift -o /tmp/relay-intro-tests
import Foundation

@main enum IntroTests {
    static func main() {
        typealias Frame = IntroMatch.Frame
        let silence = [Frame](repeating:.zero,count:100)
        var theme = [Frame]()
        for index in 0..<96 {
            var frame = Frame.zero
            frame[(index*5+index/11)%16] = 1
            theme.append(frame)
        }
        let a = silence + theme + silence
        let b = Array(silence.prefix(16)) + theme + silence
        guard let intro = IntroMatch.range(a,b) else { fatalError("Missing shared opening") }
        precondition(abs(intro.lowerBound-25)<2 && abs(intro.upperBound-49)<2)
        precondition(IntroMatch.range(silence,silence) == nil)
        precondition(IntroMatch.range(a,silence) == nil)
        precondition(IntroMatch.range(a,Array(theme.prefix(20))) == nil)
        let tone = [Frame](repeating:theme[0],count:120)+silence
        precondition(IntroMatch.range(tone,tone) == nil)
        precondition(IntroMatch.frames(Data(repeating:0,count:8000)) == Array(silence.prefix(4)))
        print("Intro tests passed")
    }
}
