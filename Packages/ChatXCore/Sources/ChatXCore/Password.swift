import Foundation

/// Password validation rule for email sign-up (Requirement 2.6.3, Property 21).
///
/// "At least 8 characters containing at least one letter and one digit."
public enum PasswordValidator {

    public static func isValid(_ password: String) -> Bool {
        guard password.count >= 8 else { return false }
        var hasLetter = false
        var hasDigit  = false
        for scalar in password.unicodeScalars {
            if !hasLetter, CharacterSet.letters.contains(scalar) { hasLetter = true }
            if !hasDigit,  CharacterSet.decimalDigits.contains(scalar) { hasDigit = true }
            if hasLetter && hasDigit { return true }
        }
        return hasLetter && hasDigit
    }
}
