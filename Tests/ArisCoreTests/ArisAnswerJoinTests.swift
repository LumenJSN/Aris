import XCTest
@testable import ArisCore

/// Where one round of an answer meets the next (ArisAnswerJoin; VM soak 2026-11-27): a space after a sentence that
/// ended, a line break before a block, nothing inside words, numbers or code.
final class ArisAnswerJoinTests: XCTestCase {
    private func join(_ before: String, _ next: String) -> String { before + ArisAnswerJoin.separator(before: before, next: next) + next }

    func testASentenceThatEndedGetsASpace() {
        XCTAssertEqual(join("최신 정보가 필요한 내용이라 검색해 드릴게요.", "검색이 지금 되지 않네요."), "최신 정보가 필요한 내용이라 검색해 드릴게요. 검색이 지금 되지 않네요.")
        XCTAssertEqual(join("I'll look it up.", "The search isn't working."), "I'll look it up. The search isn't working.")
        XCTAssertEqual(join("정말요?", "네"), "정말요? 네")
        XCTAssertEqual(join("좋아요!", "다음은"), "좋아요! 다음은")
        XCTAssertEqual(join("잠깐만요…", "찾았어요."), "잠깐만요… 찾았어요.")
        XCTAssertEqual(join("완료했습니다。", "次は"), "완료했습니다。 次は")
        XCTAssertEqual(join("He said \"done.\"", "Then"), "He said \"done.\" Then")
        XCTAssertEqual(join("(확인했어요.)", "이제"), "(확인했어요.) 이제")
    }

    func testWhitespaceAlreadyThereIsKept() {
        XCTAssertEqual(join("드릴게요. ", "검색이"), "드릴게요. 검색이")
        XCTAssertEqual(join("드릴게요.", " 검색이"), "드릴게요. 검색이")
        XCTAssertEqual(join("드릴게요.\n", "검색이"), "드릴게요.\n검색이")
        XCTAssertEqual(join("드릴게요.", "\n\n결과"), "드릴게요.\n\n결과")
    }

    func testNeverInsideAWordOrANumber() {
        XCTAssertEqual(join("검색", "해 드릴게요"), "검색해 드릴게요")
        XCTAssertEqual(join("look", "ing"), "looking")
        XCTAssertEqual(join("3.", "5배"), "3.5배")
        XCTAssertEqual(join("버전 1.2", ".3"), "버전 1.2.3")
        XCTAssertEqual(join("드릴게요", "검색이"), "드릴게요검색이", "no mark, no sentence end: nothing is guessed")
        XCTAssertEqual(join("끝났어요.", ","), "끝났어요.,")
    }

    func testNeverInsideCode() {
        XCTAssertEqual(join("```swift\nlet a = 1.", "b"), "```swift\nlet a = 1.b")
        XCTAssertEqual(join("```\nls -la.", "```"), "```\nls -la.```")
        XCTAssertEqual(join("```\nx\n```\n끝났어요.", "다음"), "```\nx\n```\n끝났어요. 다음", "a closed block is behind")
    }

    func testABlockStartsOnItsOwnLine() {
        XCTAssertEqual(join("정리해 드릴게요.", "```hui\n{}\n```"), "정리해 드릴게요.\n```hui\n{}\n```")
        XCTAssertEqual(join("정리했어요.", "- 디자인: 가벼움"), "정리했어요.\n- 디자인: 가벼움")
        XCTAssertEqual(join("요약이에요.", "# 결과"), "요약이에요.\n# 결과")
        XCTAssertEqual(join("표예요.", "| a | b |"), "표예요.\n| a | b |")
    }

    func testNothingBeforeTheFirstText() {
        XCTAssertEqual(ArisAnswerJoin.separator(before: "", next: "안녕"), "")
        XCTAssertEqual(ArisAnswerJoin.separator(before: "안녕.", next: ""), "")
    }
}
