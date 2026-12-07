import XCTest
@testable import ChatXCore

final class PasswordTests: XCTestCase {

    // Property 21 examples
    func test_minimum_length_8() {
        XCTAssertFalse(PasswordValidator.isValid("abc1234"))    // 7 chars
        XCTAssertTrue (PasswordValidator.isValid("abc12345"))   // 8 chars
    }

    func test_must_contain_letter() {
        XCTAssertFalse(PasswordValidator.isValid("12345678"))
    }

    func test_must_contain_digit() {
        XCTAssertFalse(PasswordValidator.isValid("abcdefgh"))
    }

    func test_unicode_letters_count() {
        XCTAssertTrue(PasswordValidator.isValid("héllo123"))
        // "中文密码1" is only 5 characters → must fail length rule.
        XCTAssertFalse(PasswordValidator.isValid("中文密码1"))
    }

    func test_chinese_letters_with_digit_passes() {
        // CharacterSet.letters includes Han characters per Unicode L category,
        // so 中文密码加数字1 (8+ chars, has letter, has digit) is a valid password.
        XCTAssertTrue(PasswordValidator.isValid("中文密码加数字1"))
    }

    func test_long_password_with_symbols() {
        XCTAssertTrue(PasswordValidator.isValid("MyP@ssw0rd!"))
    }
}
