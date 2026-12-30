import Foundation

public struct Quote: Equatable, Sendable {
    public var text: String
    public var author: String
    public init(text: String, author: String) {
        self.text = text; self.author = author
    }
    public func formatted() -> String { "\"\(text)\" — \(author)" }
}

public enum QuotesEngine {
    public static let fallbackQuotes: [Quote] = [
        Quote(text: "Discipline is the bridge between goals and accomplishment.", author: "Jim Rohn"),
        Quote(text: "We are what we repeatedly do. Excellence, then, is not an act, but a habit.", author: "Will Durant"),
        Quote(text: "You do not rise to the level of your goals. You fall to the level of your systems.", author: "James Clear"),
        Quote(text: "Amateurs sit and wait for inspiration, the rest of us just get up and go to work.", author: "Stephen King"),
        Quote(text: "The secret of getting ahead is getting started.", author: "Mark Twain"),
        Quote(text: "What gets measured gets managed.", author: "Peter Drucker"),
        Quote(text: "Focus is saying no to a thousand good ideas.", author: "Steve Jobs"),
        Quote(text: "Don't watch the clock; do what it does. Keep going.", author: "Sam Levenson"),
        Quote(text: "The successful warrior is the average man, with laser-like focus.", author: "Bruce Lee"),
        Quote(text: "If you spend too much time thinking about a thing, you'll never get it done.", author: "Bruce Lee"),
        Quote(text: "Doubt kills more dreams than failure ever will.", author: "Suzy Kassem"),
        Quote(text: "Small disciplines repeated with consistency every day lead to great achievements gained slowly over time.", author: "John C. Maxwell"),
    ]

    /// The quote changes every local half-day (noon and midnight), cycling through the 12 quotes.
    public static func quoteForInstant(_ utcTimestamp: String, timezone: String) -> Quote {
        let zone = TimeZone.validated(timezone)
        let instant = IsoTime.parse(utcTimestamp) ?? Date()
        let local = LocalDate(date: instant, timeZone: zone)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let hour = cal.component(.hour, from: instant)
        let ordinal0 = local.dayOfYear - 1
        let slot = ordinal0 * 2 + (hour >= 12 ? 1 : 0)
        return fallbackQuotes[((slot % fallbackQuotes.count) + fallbackQuotes.count) % fallbackQuotes.count]
    }
}
