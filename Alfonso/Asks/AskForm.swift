import Foundation
import SubcChatAskSupport

/// A form ask: one ask carrying up to six typed questions, answered together
/// on one page. Prefrontal marks it with `answerKind` "form" and carries the
/// questions in `rounds`; a follow-up round adds questions to the same ask.
///
/// Everything here is pure, so the rules the page follows (what is
/// preselected, what may be sent, what a refusal means) are tested without a
/// view.
enum AskForm {
    /// The longest answer each text kind takes, in Unicode scalars, the unit
    /// prefrontal counts in.
    static let textLimit = 200
    static let longTextLimit = 2_000

    /// The kinds this build can answer. A question of any other kind is shown
    /// with its recommended answer and left unanswered, so prefrontal applies that
    /// recommendation: a value the phone made up for a kind it doesn't know
    /// would be refused, and the refusal would hold back the whole form.
    enum Kind: Equatable {
        case single, multi, text, longText, number
        case unknown(String)

        init(_ wire: String) {
            switch wire {
            case "single": self = .single
            case "multi": self = .multi
            case "text": self = .text
            case "long_text": self = .longText
            case "number": self = .number
            default: self = .unknown(wire)
            }
        }

        var isAnswerable: Bool {
            if case .unknown = self { return false }
            return true
        }
    }

    static func isForm(_ ask: AskRequest) -> Bool { ask.answerKind == "form" }

    /// The round the person answers now: the one the record names as current,
    /// or the last when it names none. Nil when the form has no readable round,
    /// which the page shows as a form this build can't read.
    static func currentRound(of ask: AskRequest) -> AskFormRound? {
        guard let rounds = ask.rounds, !rounds.isEmpty else { return nil }
        guard let current = ask.round else { return rounds.last }
        return rounds.first { $0.round == current }
    }

    /// The rounds answered before the current one, oldest first.
    static func earlierRounds(of ask: AskRequest) -> [AskFormRound] {
        guard let current = currentRound(of: ask) else { return [] }
        return (ask.rounds ?? []).filter { $0.round < current.round }
    }

    /// Every round of a settled form, oldest first, for showing what was
    /// recorded.
    static func allRounds(of ask: AskRequest) -> [AskFormRound] {
        (ask.rounds ?? []).sorted { $0.round < $1.round }
    }

    // MARK: Numbers

    /// How many decimals a number question's values can have: as many as its
    /// step or its minimum use, none for a whole-number question, and up to six
    /// when it has no step at all.
    static func decimals(for question: AskFormQuestion) -> Int {
        if question.integer == true { return 0 }
        guard let step = question.step else { return 6 }
        return max(fractionDigits(step), fractionDigits(question.min ?? 0))
    }

    private static func fractionDigits(_ value: Double) -> Int {
        var scaled = abs(value)
        var digits = 0
        while digits < 6, abs(scaled - scaled.rounded()) > 1e-9 {
            scaled *= 10
            digits += 1
        }
        return digits
    }

    /// Writes a number the way the phone's region writes it, with no grouping
    /// separator so that the text reads back as the same number.
    static func numberText(_ value: Double, for question: AskFormQuestion, locale: Locale = .current) -> String {
        formatter(decimals: decimals(for: question), locale: locale).string(from: NSNumber(value: value))
            ?? String(value)
    }

    /// Reads a typed number. The phone's own region decides the decimal mark,
    /// and the other mark is accepted as well, because people type either.
    static func number(from text: String, locale: Locale = .current) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if let value = formatter(decimals: 6, locale: locale).number(from: trimmed)?.doubleValue,
           value.isFinite {
            return value
        }
        // One comma or one point, whichever the region doesn't use, is read as
        // the decimal mark too.
        let separators = trimmed.filter { $0 == "," || $0 == "." }
        if separators.count == 1, let value = Double(trimmed.replacingOccurrences(of: ",", with: ".")),
           value.isFinite {
            return value
        }
        return nil
    }

    private static func formatter(decimals: Int, locale: Locale) -> NumberFormatter {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = decimals
        return formatter
    }

    /// The next value one step up or down from `value`, kept on the question's
    /// steps and inside its range. Nil when the question has no step to move by.
    static func stepped(_ value: Double?, by direction: Int, for question: AskFormQuestion) -> Double? {
        guard let step = question.step ?? (question.integer == true ? 1 : nil), step > 0 else { return nil }
        let low = question.min ?? -Double.greatestFiniteMagnitude
        let high = question.max ?? Double.greatestFiniteMagnitude
        let start = value ?? recommendedNumber(question) ?? low
        let origin = question.min ?? 0
        let index = ((start - origin) / step).rounded() + Double(direction)
        return Swift.min(Swift.max(origin + index * step, low), high)
    }

    static func recommendedNumber(_ question: AskFormQuestion) -> Double? {
        if case let .number(value)? = question.recommended { return value }
        return nil
    }

    // MARK: Showing recorded answers

    /// What a recorded answer says, in the question's own terms: option labels
    /// for a choice, the number with its unit, the text as written. `own` leads
    /// in an answer in someone's own words.
    static func answerText(_ value: JSONValue, for question: AskFormQuestion, own label: String = String(localized: .Asks.ownWordsAnswer)) -> String {
        switch (Kind(question.kind), value) {
        case let (.single, .string(id)):
            return Self.label(of: id, in: question)
        case (.single, .object):
            if let text = ownText(value) { return "\(label): “\(text)”" }
            return jsonText(value)
        case let (.multi, .array(items)):
            let labels = items.compactMap { item -> String? in
                if case let .string(id) = item { return Self.label(of: id, in: question) }
                return nil
            }
            // The person's own words read as a sentence of their own after the
            // picked options, rather than as one more item in the list.
            let own = items.lazy.compactMap(ownText).first.map { "\(label): “\($0)”" }
            if labels.isEmpty { return own ?? String(localized: .Asks.answerNone) }
            let picked = labels.joined(separator: ", ")
            return own.map { "\(picked). \($0)" } ?? picked
        case let (.text, .string(text)), let (.longText, .string(text)):
            return text.isEmpty ? String(localized: .Asks.answerEmpty) : text
        case let (.number, .number(number)):
            let text = numberText(number, for: question)
            guard let unit = question.unit, !unit.isEmpty else { return text }
            return "\(text) \(unit)"
        default:
            return jsonText(value)
        }
    }

    private static func label(of optionID: String, in question: AskFormQuestion) -> String {
        question.options?.first { $0.id == optionID }?.label ?? optionID
    }

    static func ownText(_ value: JSONValue) -> String? {
        guard case let .object(fields) = value, fields.count == 1,
              case let .string(text)? = fields["own"] else { return nil }
        return text
    }

    /// A value of a kind this build doesn't know, as compact JSON text.
    static func jsonText(_ value: JSONValue) -> String {
        if case let .string(text) = value { return text }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }

    // MARK: Refusals

    /// Why one answer can't be sent: found by the phone's own check before
    /// sending, or named in the computer's refusal of the sent answers.
    enum Problem: Equatable {
        case chooseOne
        case tooLong(limit: Int)
        case notANumber
        case outOfRange(min: Double?, max: Double?)
        case offStep(step: Double, from: Double)
        case notWhole
        /// Prefrontal refused the answer because the question changed or no longer
        /// exists; reading the ask again shows the question as it is now.
        case questionChanged
        case notAnOption
        case ownAnswerEmpty, ownAnswerTooLong, ownAnswerRepeated, ownAnswerUnsupported
        /// A refusal code this version of the app has no sentence for, shown
        /// with the code itself.
        case refused(String)

        /// Prefrontal's reason for refusing one answer (`invalid_answers`), in the
        /// phone's terms. Codes are compared as text, never parsed from prose.
        init(coreReason reason: String, question: AskFormQuestion?) {
            switch reason {
            case "not_an_option": self = .notAnOption
            case "out_of_range": self = .outOfRange(min: question?.min, max: question?.max)
            case "off_step":
                if let question, let step = question.step {
                    self = .offStep(step: step, from: question.min ?? 0)
                } else {
                    self = .notWhole
                }
            case "too_long":
                self = .tooLong(limit: question.map { Kind($0.kind) == .longText } == true
                    ? AskForm.longTextLimit : AskForm.textLimit)
            case "own_answer_empty": self = .ownAnswerEmpty
            case "own_answer_too_long": self = .ownAnswerTooLong
            case "own_answer_repeated": self = .ownAnswerRepeated
            case "wrong_type":
                self = question.map { Kind($0.kind) == .single || Kind($0.kind) == .multi } == true
                    ? .ownAnswerUnsupported : .questionChanged
            case "unknown_question": self = .questionChanged
            default: self = .refused(reason)
            }
        }

        func text(for question: AskFormQuestion?, computer: String? = nil) -> String {
            switch self {
            case .ownAnswerEmpty:
                return String(localized: .Asks.problemOwnEmpty)
            case .ownAnswerTooLong:
                return String(localized: .Asks.problemOwnLength)
            case .ownAnswerRepeated:
                return String(localized: .Asks.problemOwnRepeated)
            case .ownAnswerUnsupported:
                return String(localized: .Asks.problemOwnNotTaken(computer: computer))
            case .chooseOne:
                return String(localized: .Asks.problemChooseOne)
            case let .tooLong(limit):
                return String(localized: .Asks.problemTooLong(limit: limit))
            case .notANumber:
                return String(localized: .Asks.problemNotANumber)
            case let .outOfRange(min, max):
                guard let question else { return String(localized: .Asks.problemOutOfRange) }
                switch (min, max) {
                case let (low?, high?):
                    return String(localized: .Asks.problemBetween(low: AskForm.numberText(low, for: question), high: AskForm.numberText(high, for: question)))
                case let (low?, nil):
                    return String(localized: .Asks.problemAtLeast(low: AskForm.numberText(low, for: question)))
                case let (nil, high?):
                    return String(localized: .Asks.problemAtMost(high: AskForm.numberText(high, for: question)))
                case (nil, nil):
                    return String(localized: .Asks.problemOutOfRange)
                }
            case let .offStep(step, from):
                guard let question else { return String(localized: .Asks.problemAllowedSteps) }
                return String(localized: .Asks.problemOffStep(step: AskForm.numberText(step, for: question), first: AskForm.numberText(from, for: question)))
            case .notWhole:
                return String(localized: .Asks.problemNotWhole)
            case .questionChanged:
                return String(localized: .Asks.problemQuestionChanged)
            case .notAnOption:
                return String(localized: .Asks.problemNotAnOption)
            case let .refused(code):
                return String(localized: .Asks.problemRefusal(code: code))
            }
        }
    }
}

/// What the person has chosen so far on the current round of one form. It
/// starts from the agent's recommended answers, so accepting all of them is a
/// single send, and it is held in memory only, like every ask.
struct AskFormDraft: Equatable, Sendable {
    let requestID: String
    let round: Int
    /// The revision of the form the person is answering, sent back with the
    /// answers so prefrontal can refuse them if the form has changed since.
    let revision: Int
    /// One value per question this build can answer, keyed by question id.
    /// Questions of an unknown kind have no value, so prefrontal applies their
    /// recommended answer.
    var values: [String: Value]
    /// The questions the person has changed. The others still show the
    /// agent's recommendation, and follow it if the agent revises it.
    var touched: Set<String> = []
    /// Keeps typed words when the person temporarily switches back to options.
    var ownTexts: [String: String] = [:]

    enum Value: Equatable, Sendable {
        /// The chosen option's id; nil until the person chooses, when the
        /// recommendation isn't one of the options.
        case choice(String?)
        case choices(Set<String>)
        case own(String)
        case choicesWithOwn(Set<String>, String)
        case text(String)
        /// A number as the person typed it, read when the form is checked or
        /// sent, so a half-typed number is never rewritten under their finger.
        case number(String)
    }

    /// The draft a form starts from: every answerable question set to its
    /// recommended answer. Nil when the record names no current round or
    /// carries no revision, which must go back with the answers; the page then
    /// shows the form as one this version of the app can't read.
    init?(ask: AskRequest) {
        guard AskForm.isForm(ask), let round = AskForm.currentRound(of: ask), let revision = ask.revision else {
            return nil
        }
        self.requestID = ask.requestID
        self.round = round.round
        self.revision = revision
        var values: [String: Value] = [:]
        for question in round.questions {
            if let value = Self.recommendedValue(for: question) {
                values[question.id] = value
            }
        }
        self.values = values
    }

    static func recommendedValue(for question: AskFormQuestion) -> Value? {
        let optionIDs = Set((question.options ?? []).map(\.id))
        switch AskForm.Kind(question.kind) {
        case .single:
            if case let .string(id)? = question.recommended, optionIDs.contains(id) { return .choice(id) }
            return .choice(nil)
        case .multi:
            guard case let .array(items)? = question.recommended else { return .choices([]) }
            let ids = items.compactMap { item -> String? in
                if case let .string(id) = item { return id }
                return nil
            }
            return .choices(Set(ids).intersection(optionIDs))
        case .text, .longText:
            if case let .string(text)? = question.recommended { return .text(text) }
            return .text("")
        case .number:
            guard let number = AskForm.recommendedNumber(question) else { return .number("") }
            return .number(AskForm.numberText(number, for: question))
        case .unknown:
            return nil
        }
    }

    /// This draft moved onto the ask's current round and revision, after the
    /// agent changed the form while the person was answering. An answer the
    /// person changed is kept when its question is still asked in the same
    /// kind, minus any option that was removed; a chosen option that was
    /// removed leaves the question to be chosen again rather than swapped for
    /// another. Every other question starts from its recommended answer, which
    /// may itself be new.
    func carried(onto ask: AskRequest) -> AskFormDraft? {
        guard var next = AskFormDraft(ask: ask), let round = AskForm.currentRound(of: ask) else { return nil }
        for question in round.questions where touched.contains(question.id) {
            guard let old = values[question.id] else { continue }
            let optionIDs = Set((question.options ?? []).map(\.id))
            switch (AskForm.Kind(question.kind), old) {
            case let (.single, .choice(id)):
                next.values[question.id] = .choice(id.flatMap { optionIDs.contains($0) ? $0 : nil })
            case let (.multi, .choices(ids)):
                next.values[question.id] = .choices(ids.intersection(optionIDs))
            case let (.single, .own(text)):
                next.values[question.id] = .own(text)
            case let (.multi, .choicesWithOwn(ids, text)):
                next.values[question.id] = .choicesWithOwn(ids.intersection(optionIDs), text)
            case let (.text, .text(text)), let (.longText, .text(text)):
                next.values[question.id] = .text(text)
            case let (.number, .number(text)):
                next.values[question.id] = .number(text)
            default:
                continue
            }
            next.touched.insert(question.id)
            if AskForm.Kind(question.kind) == .single || AskForm.Kind(question.kind) == .multi {
                next.ownTexts[question.id] = ownTexts[question.id]
            }
        }
        return next
    }

    /// Why this question's answer can't be sent yet, or nil when it can.
    /// Checked on the phone so the person sees the problem before sending; prefrontal
    /// checks again and its refusal is shown the same way.
    func problem(for question: AskFormQuestion) -> AskForm.Problem? {
        guard let value = values[question.id] else { return nil }
        switch (AskForm.Kind(question.kind), value) {
        case let (.single, .own(text)), let (.multi, .choicesWithOwn(_, text)):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return .ownAnswerEmpty }
            return trimmed.unicodeScalars.count > AskForm.textLimit ? .ownAnswerTooLong : nil
        case let (.single, .choice(id)):
            return id == nil ? .chooseOne : nil
        case let (.text, .text(text)):
            return text.unicodeScalars.count > AskForm.textLimit ? .tooLong(limit: AskForm.textLimit) : nil
        case let (.longText, .text(text)):
            return text.unicodeScalars.count > AskForm.longTextLimit ? .tooLong(limit: AskForm.longTextLimit) : nil
        case let (.number, .number(text)):
            guard let number = AskForm.number(from: text) else { return .notANumber }
            if let low = question.min, number < low { return .outOfRange(min: question.min, max: question.max) }
            if let high = question.max, number > high { return .outOfRange(min: question.min, max: question.max) }
            if question.integer == true, number != number.rounded() { return .notWhole }
            if let step = question.step, step > 0 {
                let steps = (number - (question.min ?? 0)) / step
                if abs(steps - steps.rounded()) > 1e-9 { return .offStep(step: step, from: question.min ?? 0) }
            }
            return nil
        default:
            return nil
        }
    }

    /// The answers to send, one per answerable question. Choices keep option
    /// order and put any own answer last; typed words are trimmed on send.
    /// Every question the page shows gets an explicit value, so the
    /// record holds exactly what the person saw and sent. Nil while any answer
    /// still has a problem.
    func wireAnswers(for round: AskFormRound) -> [String: AskFormAnswerValue]? {
        var answers: [String: AskFormAnswerValue] = [:]
        for question in round.questions {
            guard let value = values[question.id] else { continue }
            guard problem(for: question) == nil else { return nil }
            switch value {
            case let .choice(id?):
                answers[question.id] = .string(id)
            case .choice(nil):
                return nil
            case let .choices(ids):
                answers[question.id] = .strings((question.options ?? []).map(\.id).filter { ids.contains($0) })
            case let .own(text):
                answers[question.id] = .own(text.trimmingCharacters(in: .whitespacesAndNewlines))
            case let .choicesWithOwn(ids, text):
                let options = (question.options ?? []).map(\.id).filter { ids.contains($0) }
                answers[question.id] = .choices(options.map { .option($0) }
                    + [.own(text.trimmingCharacters(in: .whitespacesAndNewlines))])
            case let .text(text):
                answers[question.id] = .string(text.trimmingCharacters(in: .whitespacesAndNewlines))
            case let .number(text):
                guard let number = AskForm.number(from: text) else { return nil }
                answers[question.id] = .number(number)
            }
        }
        return answers
    }
}

/// One answer as it goes on the wire.
enum AskFormAnswerValue: Equatable, Sendable {
    case string(String)
    case strings([String])
    case number(Double)
    case own(String)
    case choices([Choice])

    enum Choice: Equatable, Sendable {
        case option(String)
        case own(String)

        var json: JSONValue {
            switch self {
            case let .option(id): .string(id)
            case let .own(text): .object(["own": .string(text)])
            }
        }

        var param: any Sendable {
            switch self {
            case let .option(id): id
            case let .own(text): ["own": text]
            }
        }
    }

    var param: any Sendable {
        switch self {
        case let .string(text): text
        case let .strings(ids): ids
        case let .number(number): number
        case let .own(text): ["own": text]
        case let .choices(items): items.map(\.param)
        }
    }

    /// Whether prefrontal recorded this same value. Used after a send whose reply was
    /// lost, to tell the person's own answers from answers made elsewhere.
    func matches(_ recorded: JSONValue) -> Bool {
        switch (self, recorded) {
        case let (.string(sent), .string(stored)): return sent == stored
        case let (.number(sent), .number(stored)): return sent == stored
        case let (.strings(sent), .array(stored)): return stored == sent.map { JSONValue.string($0) }
        case let (.own(sent), stored): return AskForm.ownText(stored) == sent
        case let (.choices(sent), .array(stored)): return stored == sent.map(\.json)
        default: return false
        }
    }

    /// Whether a round's recorded answers are the ones the phone sent: every
    /// sent answer recorded with the same value, as the person's own.
    static func recorded(_ answers: [String: AskFormAnswer]?, match sent: [String: AskFormAnswerValue]) -> Bool {
        guard let answers else { return false }
        return sent.allSatisfy { id, value in
            guard let stored = answers[id] else { return false }
            return stored.source == "person" && value.matches(stored.value)
        }
    }
}


/// Prefrontal refused some of a form's answers (`invalid_answers`), naming each
/// question and the reason as codes.
struct AskFormAnswersRefused: Error, Equatable {
    struct Entry: Equatable, Sendable {
        let questionID: String
        let reason: String
    }

    let entries: [Entry]

    init(entries: [Entry]) { self.entries = entries }

    init(reply: [String: Any]) {
        let errors = reply["errors"] as? [[String: Any]] ?? []
        entries = errors.compactMap { error in
            guard let id = error["question_id"] as? String, let reason = error["reason"] as? String else { return nil }
            return Entry(questionID: id, reason: reason)
        }
    }
}

/// Prefrontal refused an answer because the ask changed after the phone read it.
/// Its reply carries the current ask, kept as its encoded record because a decoded record
/// can't travel inside an error.
struct AskRevised: Error, Equatable {
    let requestData: Data
}
