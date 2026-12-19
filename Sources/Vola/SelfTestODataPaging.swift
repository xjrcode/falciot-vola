import Foundation

/// Following `@odata.nextLink` (ODataPaging.swift): which answers have a next page, where the rows are, and the one
/// answer every page is joined into. Invented data, no network.
enum SelfTestODataPaging {
    typealias Result = SelfTestSidebar.Result

    @MainActor static func run() -> [Result] {
        var results: [Result] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: what)) }
        func answer(_ json: String, status: Int = 200, url: String = "https://api.example.test/v2.0/x/api/v2.0/items") -> StoredResponse {
            var r = StoredResponse(requestID: "req")
            r.statusCode = status
            r.url = url
            r.body = Data(json.utf8)
            return r
        }

        let page1 = #"{"@odata.context":"https://api.example.test/$metadata#items","value":[{"no":"A-1","price":12.10,"note":"a ] and } inside"},{"no":"A-2","price":1e3}],"@odata.nextLink":"items?$skiptoken=A-2"}"#
        let page2 = #"{"value":[ {"no":"A-3","price":0.30,"tags":["x","y"]} ],"@odata.context":"ignored"}"#
        let page3 = #"{"value":[]}"#

        let next = ODataPaging.nextLink(answer(page1))
        check(next?.absoluteString == "https://api.example.test/v2.0/x/api/v2.0/items?$skiptoken=A-2",
              "odata paging: the next link is read and resolved against the answer's URL")
        check(ODataPaging.nextLink(answer(page2)) == nil && ODataPaging.nextLink(answer(page1, status: 500)) == nil
              && ODataPaging.nextLink(answer("not json @odata.nextLink")) == nil,
              "odata paging: no next page without a link, on an error status or when the body is not JSON")
        var failed = answer(page1); failed.error = "lost"
        check(ODataPaging.nextLink(failed) == nil, "odata paging: no next page from an answer that failed")

        let range = ODataPaging.valueRange(Data(page1.utf8))
        check(range.map { String(decoding: Data(page1.utf8).subdata(in: $0), as: UTF8.self) }
              == #"{"no":"A-1","price":12.10,"note":"a ] and } inside"},{"no":"A-2","price":1e3}"#,
              "odata paging: the rows are found as written, brackets inside strings included")
        check(ODataPaging.valueRange(Data(#"{"other":{"value":[1]}}"#.utf8)) == nil
              && ODataPaging.valueRange(Data("[1,2]".utf8)) == nil,
              "odata paging: only a top-level value array counts")

        let merged = ODataPaging.merged([Data(page1.utf8), Data(page2.utf8), Data(page3.utf8)]).map { String(decoding: $0, as: UTF8.self) }
        check(merged == #"{"@odata.context":"https://api.example.test/$metadata#items","value":[{"no":"A-1","price":12.10,"note":"a ] and } inside"},{"no":"A-2","price":1e3}, {"no":"A-3","price":0.30,"tags":["x","y"]} ]}"#,
              "odata paging: every page joined into one answer, numbers byte for byte, empty pages left out")
        check(merged.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
                .flatMap { $0["value"] as? [Any] }?.count == 3,
              "odata paging: the joined answer is valid JSON with every row")
        check(ODataPaging.merged([Data(page1.utf8), Data("<html>".utf8)]) == nil,
              "odata paging: a page without rows is not joined")
        return results
    }
}
