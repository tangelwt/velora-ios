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

    enum CodingKeys: String, CodingKey {
        case companionID = "companion_id"
        case name
        case avatarURL = "avatar_url"
        case stage, relationship, today
        case sharedTask = "shared_task"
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
            Text("Today")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
            Text(person.name)
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.white)
            Text(person.today)
                .font(.system(size: 17))
                .foregroundStyle(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
            Text(person.relationship)
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                Text(person.sharedTask.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                Text(person.sharedTask.detail)
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.72))
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Button(action: onOpen) {
                Text(person.sharedTask.action == "reply" ? "Reply to her" : "Continue with her")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(VeloraPalette.primary, in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            Button("Companions", action: onCompanions)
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
}
