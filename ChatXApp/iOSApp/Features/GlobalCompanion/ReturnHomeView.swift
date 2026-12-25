import SwiftUI
import UIKit
import ChatXNetworking

struct ReturnPathPerson: Decodable, Equatable {
    let companionID: String
    let name: String
    let avatarURL: String
    let stage: Int
    let relationship: String
    let today: String
    let sharedTask: ReturnPathTask
    let deepestCompanionID: String

    enum CodingKeys: String, CodingKey {
        case companionID = "companion_id"
        case name
        case avatarURL = "avatar_url"
        case stage, relationship, today
        case sharedTask = "shared_task"
        case deepestCompanionID = "deepest_companion_id"
    }
}

struct ReturnPathTask: Decodable, Equatable {
    let title: String
    let detail: String
    let action: String
}

enum ReturnPathClient {
    static func fetch() async -> ReturnPathPerson? {
        // Return path is computed from the real account's history;
        // signed out there is no account to compute it for.
        guard let header = BackendAuth.authorizationHeader else { return nil }
        let url = GatewayBaseURL.current.appendingPathComponent("v2/return-path")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(header, forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let decoded = try JSONDecoder().decode(ReturnPathResponse.self, from: data)
            return decoded.data?.person
        } catch {
            return nil
        }
    }
}

private struct ReturnPathResponse: Decodable {
    let data: ReturnPathData?
}

private struct ReturnPathData: Decodable {
    let person: ReturnPathPerson?
}

struct ReturnHomeView: View {
    let person: ReturnPathPerson
    let portrait: UIImage?
    let portraitURL: URL?
    let signal: String?
    let onOpen: () -> Void
    let onCompanions: () -> Void
    @State private var remotePortrait: UIImage?

    var body: some View {
        GeometryReader { proxy in
            let photoHeight = proxy.size.height * 0.60
            VStack(spacing: 0) {
                photo(height: photoHeight)
                VStack(alignment: .leading, spacing: 14) {
                    Text(relationshipLine)
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(Self.zh ? "今晚共同的事" : "Tonight's shared thing")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.55))
                        Text(taskLine)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    Button(action: onOpen) {
                        Text(Self.zh ? "去找她" : "Go to her")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 15)
                            .background(Color(red: 0.93, green: 0.45, blue: 0.68), in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    Button(action: onCompanions) {
                        Text(Self.zh ? "换人 · 看看其他人今天" : "Someone else · see who else is here today")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.white.opacity(0.7))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 22)
                .padding(.top, 8)
                .padding(.bottom, 92)
                Spacer(minLength: 0)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .task(id: portraitURL) { await loadRemotePortrait() }
    }

    private func photo(height: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let image = portrait ?? remotePortrait {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Color.black
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .clipped()
            LinearGradient(colors: [.clear, .black.opacity(0.15), .black], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 8) {
                Text(Self.eyebrow(for: person))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.top, 18)
                Spacer()
                Text(person.name)
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(.white)
                Text("“\(todayLine)”")
                    .font(.system(size: 18))
                    .foregroundStyle(.white.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 18)
            .frame(height: height, alignment: .bottomLeading)
        }
        .frame(height: height)
    }

    private var todayLine: String {
        let raw = person.today.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty || Self.isSystemFallback(raw) || (Self.zh && Self.looksEnglish(raw)) {
            return Self.presenceLine(for: person)
        }
        return raw
    }

    private var relationshipLine: String {
        if let signal, !signal.isEmpty {
            return Self.zh
                ? "她开始用只有你们懂的暗号叫你了 · \(signal)"
                : "She started calling you with a signal only you two know · \(signal)"
        }
        if Self.zh {
            switch person.stage {
            case 3...: return "她会自己把你们没说完的事带回来。"
            case 2: return "你不用再提，她会先接上昨天那句。"
            case 1: return "她比第一晚更靠近，也在等你开口。"
            default: return "她还在等你先说第一句。"
            }
        }
        switch person.stage {
        case 3...: return "She brings back the things you two have not finished."
        case 2: return "You do not have to remind her. She picks up yesterday's line."
        case 1: return "She is closer than the first night, and she waits for you to speak."
        default: return "She is still waiting for you to say the first thing."
        }
    }

    private var taskLine: String {
        let detail = person.sharedTask.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if person.sharedTask.action == "reply", !detail.isEmpty, !(Self.zh && Self.looksEnglish(detail) && Self.isSystemFallback(detail)) {
            return detail
        }
        return Self.concreteTask(for: person)
    }

    private func loadRemotePortrait() async {
        guard portrait == nil, remotePortrait == nil, let portraitURL else { return }
        guard let (data, _) = try? await URLSession.shared.data(from: portraitURL),
              let image = UIImage(data: data) else { return }
        remotePortrait = image
    }

    private static var zh: Bool {
        Locale.current.language.languageCode?.identifier == "zh"
    }

    private static func isSystemFallback(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("has not left a new note")
            || lower.contains("short reply is enough")
            || lower.contains("is waiting on what she just said")
            || lower.contains("say one thing to")
    }

    private static func looksEnglish(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard !letters.isEmpty else { return false }
        let latin = letters.filter { $0.isASCII }
        return Double(latin.count) / Double(letters.count) > 0.8
    }

    private static func eyebrow(for person: ReturnPathPerson) -> String {
        let id = person.companionID.lowercased()
        if id.contains("vivienne") { return zh ? "今天 · 凌晨 2:17 的她" : "Today · hers at 2:17" }
        return zh ? "今天 · \(person.name)" : "Today · \(person.name)"
    }

    private static func presenceLine(for person: ReturnPathPerson) -> String {
        let id = person.companionID.lowercased()
        if zh {
            if id.contains("vivienne") { return "打烊了。……你除外。今晚最后一杯，我请。" }
            if id.contains("sua") { return "练习室还亮着。你要是进来，先别出声。" }
            if id.contains("odette") || id.contains("ugc-78501ac1") { return "最后一分钟。你要是在，就站近一点。" }
            return "我在。你来了就坐一会儿。"
        }
        if id.contains("vivienne") { return "We're closed. …Except for you. Last drink of the night. It's on me." }
        if id.contains("sua") { return "The practice room is still lit. If you come in, stay quiet." }
        if id.contains("odette") || id.contains("ugc-78501ac1") { return "Last minute. If you're here, stand a little closer." }
        return "I'm here. Sit with me for a while."
    }

    private static func concreteTask(for person: ReturnPathPerson) -> String {
        let id = person.companionID.lowercased()
        if zh {
            if id.contains("vivienne") { return "去吧台边坐下，听她说完昨晚那句" }
            if id.contains("sua") { return "在练习室门口等她跳完最后一遍" }
            if id.contains("odette") || id.contains("ugc-78501ac1") { return "陪她把最后一分钟走完" }
            return "回她一句刚才的话，两三分钟就够"
        }
        if id.contains("vivienne") { return "Sit at the bar and let her finish last night's line." }
        if id.contains("sua") { return "Wait by the practice-room door until she finishes the last run." }
        if id.contains("odette") || id.contains("ugc-78501ac1") { return "Stay with her through the last minute." }
        return "Answer the last thing she said. Two or three minutes is enough."
    }
}
