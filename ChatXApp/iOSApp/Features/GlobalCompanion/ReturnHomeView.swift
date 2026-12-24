import SwiftUI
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
        let url = GatewayBaseURL.current.appendingPathComponent("v2/return-path")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        if let header = BackendAuth.authorizationHeader {
            request.setValue(header, forHTTPHeaderField: "Authorization")
        }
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
    let onOpen: () -> Void
    let onCompanions: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(Self.copy.today)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
            Text(person.name)
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.white)
            Text(person.today)
                .font(.system(size: 17))
                .foregroundStyle(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
            Text(Self.relationshipCopy(person.stage))
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                Text(Self.taskTitle(person))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                Text(Self.taskDetail(person))
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.72))
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Button(action: onOpen) {
                Text(person.sharedTask.action == "reply" ? Self.copy.reply : Self.copy.continueChat)
                    .font(.system(size: 16, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(VeloraPalette.primary, in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            Button(Self.copy.companions, action: onCompanions)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.top, 28)
        .padding(.bottom, 72)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.black.ignoresSafeArea())
    }

    private static var zh: Bool {
        Locale.current.language.languageCode?.identifier == "zh"
    }

    private static var copy: (today: String, reply: String, continueChat: String, companions: String) {
        zh ? ("今天", "回她", "继续找她", "换人") : ("Today", "Reply to her", "Continue with her", "Companions")
    }

    private static func relationshipCopy(_ stage: Int) -> String {
        if zh {
            switch stage {
            case 3...: return "她说话的方式，已经像知道你们之间还没做完的事。"
            case 2: return "她记得你说过的话，不用你再提，她会自己带回来。"
            case 1: return "她比第一晚更暖，也在等你靠近。"
            default: return "她还在学你怎么跟她说话。这一段，她让你先开口。"
            }
        }
        switch stage {
        case 3...: return "She talks to you like someone who already knows the unfinished things between you."
        case 2: return "She remembers what you told her and brings it back without being asked."
        case 1: return "She is warmer than the first night, and she waits to see if you come closer."
        default: return "She is still learning how you talk to her. She lets you lead."
        }
    }

    private static func taskTitle(_ person: ReturnPathPerson) -> String {
        if person.sharedTask.action == "reply" {
            return zh ? "\(person.name) 在等你回她刚才那句。" : "\(person.name) is waiting on what she just said."
        }
        return zh ? "接着跟 \(person.name) 说一句。" : "Say one thing to \(person.name)."
    }

    private static func taskDetail(_ person: ReturnPathPerson) -> String {
        if person.sharedTask.action == "reply" { return person.sharedTask.detail }
        return zh ? "一句就够。这句话会留在聊天里。" : "A short reply is enough. It stays in the chat."
    }
}
