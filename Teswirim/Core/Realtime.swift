import Foundation

/// Centrifugo client protocol (JSON over WebSocket), the realtime server behind Makalam's chat
/// (`wss://makalam.com/connection/websocket`). Only what the "typing…" line needs: connect with the chat
/// realtime token, subscribe to `typing:{conversation}` with its token, publish `{t: 1}`, read publications,
/// answer pings. Pure encoding/decoding so it is unit-tested; the socket lives in the app.
/// Tokens for one conversation's typing channel and the id the server uses for me in publications.
public struct TypingCredentials: Sendable, Equatable {
    public var connectionToken: String
    public var channel: String
    public var channelToken: String
    public var myUserID: String
    public init(connectionToken: String, channel: String, channelToken: String, myUserID: String) {
        self.connectionToken = connectionToken; self.channel = channel; self.channelToken = channelToken
        self.myUserID = myUserID
    }
}

public enum Centrifugo {
    public static let endpoint = URL(string: "wss://makalam.com/connection/websocket")!

    public static func connect(id: Int, token: String) -> String {
        #"{"id":\#(id),"connect":{"token":\#(quote(token)),"name":"teswirim-ios"}}"#
    }

    public static func subscribe(id: Int, channel: String, token: String) -> String {
        #"{"id":\#(id),"subscribe":{"channel":\#(quote(channel)),"token":\#(quote(token))}}"#
    }

    /// Personal channel `chat:user#{id}` (the `#` limits it to that user; no channel token needed).
    public static func subscribe(id: Int, channel: String) -> String {
        #"{"id":\#(id),"subscribe":{"channel":\#(quote(channel))}}"#
    }

    public static func userChannel(_ userID: String) -> String { "chat:user#\(userID)" }

    public static func publishTyping(id: Int, channel: String) -> String {
        #"{"id":\#(id),"publish":{"channel":\#(quote(channel)),"data":{"t":1}}}"#
    }

    /// Reply to a server ping (an empty command).
    public static let pong = "{}"

    public enum Event: Equatable {
        case ping
        case reply(id: Int, error: String?)
        /// Someone published `{t: 1}` on a typing channel; `user` is the publisher's id when the server sends it.
        case typing(channel: String, user: String?)
        /// Any other publication (new message, read, reaction… on my personal channel).
        case publication(channel: String)
        case other
    }

    /// A frame may carry several newline-separated replies.
    public static func events(in frame: String) -> [Event] {
        frame.split(separator: "\n", omittingEmptySubsequences: true).map { line in
            let text = line.trimmingCharacters(in: .whitespaces)
            if text == "{}" { return .ping }
            guard let json = try? JSONValue(data: Data(text.utf8)) else { return .other }
            if let push = json["push"], let channel = push["channel"]?.text, let pub = push["pub"] {
                if channel.hasPrefix("typing:") {
                    return pub["data"]?["t"]?.int == 1 ? .typing(channel: channel, user: pub["info"]?["user"]?.text) : .other
                }
                return .publication(channel: channel)
            }
            if let id = json["id"]?.int {
                return .reply(id: id, error: json["error"]?["message"]?.text ?? json["error"]?["code"]?.text)
            }
            return .other
        }
    }

    /// JSON string literal (ids stay integers: the server rejects `1.0`).
    static func quote(_ text: String) -> String {
        String(decoding: JSONValue.string(text).serialized(), as: UTF8.self)
    }
}
