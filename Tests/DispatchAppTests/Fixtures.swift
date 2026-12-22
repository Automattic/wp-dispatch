import Foundation

/// Decodes `json` the way the app does, so a test reads like the API response it stands for.
func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
}

/// A notification shaped like WordPress.com's `notifications/` response. `subject` is the
/// headline, with the actor and the post marked by character ranges as the API does.
func noteJSON(id: Int = 1, type: String = "comment", read: Int = 0,
              headline: String, user: String? = nil, post: String? = nil,
              body: String = "[]", meta: String = #"{"ids":{"site":10,"post":20,"comment":30}}"#) -> String {
    var ranges: [String] = []
    let ns = headline as NSString
    if let user {
        let r = ns.range(of: user)
        ranges.append(#"{"type":"user","indices":[\#(r.location),\#(r.location + r.length)]}"#)
    }
    if let post {
        let r = ns.range(of: post)
        ranges.append(#"{"type":"post","indices":[\#(r.location),\#(r.location + r.length)]}"#)
    }
    return """
    {"id":\(id),"type":"\(type)","read":\(read),"timestamp":"2026-12-22T10:00:00+00:00",
     "icon":"https://example.com/a.png","url":"https://example.com/p",
     "subject":[{"text":"\(headline)","ranges":[\(ranges.joined(separator: ","))]},{"text":"  An excerpt.  "}],
     "body":\(body),"meta":\(meta)}
    """
}
