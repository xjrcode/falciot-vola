import FalciotBusinessCentral
import FalciotDates
import Foundation

enum SelfTestResilience {
    static func run(_ check: (Bool, String) -> Void) async {
        let dates = ["2023-02-29", "2024-04-31", "0000-01-01", "2026-01-01T24:00",
                     "2026-01-01T12:60", "2026-01-01T12:00:00.Z", "2026-01-01T12:00+02:", "2026-01-01T12:00-03:60"]
        for date in dates { check(await DateHint.parse(date) == nil, "invalid date \(date)") }
        let fragments = [
            "<EntityType/>", "<EntityType Name='A'/><EntityType Name='A'/>",
            "<EntityType Name='A'><Property Type='Edm.String'/></EntityType>",
            "<EntityType Name='A'><NavigationProperty Name='x' Type='Collection()'/></EntityType>",
            "<EntityContainer Name='C'><EntitySet Name='s'/></EntityContainer>",
            "<Action Name='a'><Parameter Name='p' Type='Collection(Collection(D.Item))'/></Action>",
            "<EntityType Name='A'><Property Name='x' Type='Edm.String'/><Property Name='x' Type='Edm.Int32'/></EntityType>",
            "<EntityType Name='A'>"
        ]
        for (i, body) in fragments.enumerated() {
            let xml = "<Schema Namespace='D'>" + body + "</Schema>"
            check(CSDL.parse(Data(xml.utf8)) == nil, "invalid metadata \(i + 1)")
        }
        let broken = "<Schema Namespace='D'><EntityType Name='A'><Property Name='x' Type='Collection(D.X'/></EntityType></Schema>"
        check(CSDL.parse(Data(broken.utf8)) == nil, "CSDL: unterminated collection is rejected without recursion")
        let fields = (0..<40).map { KeyVal(key: "k\($0)", value: .int($0)) }
        let overlay = fields + [KeyVal(key: "k3", value: .int(88))]
        var expected = fields
        expected[3].value = .int(88)
        check(Renderer.merge([.object(fields), .object(overlay)]) == .object(expected), "Templates: large overlay preserves order and overrides")
        check(ODataCompletion.resource("/api/v2.0/items('a)b')/lines")?.segments == ["items", "lines"], "OData: parentheses inside keys")
        let special = JSONValue.object([KeyVal(key: "a]b", value: .int(1)), KeyVal(key: "*", value: .int(2))])
        check(JSONPath.query(special, "$['a]b']") == [.int(1)] && JSONPath.query(special, "$['*']") == [.int(2)],
              "JSONPath: quoted brackets and literal wildcard")
        let root = JSONValue.object([KeyVal(key: "items", value: .array([.int(7)])), KeyVal(key: "ok", value: .bool(true))])
        for path in ["$[", "$.items[", "$.items[0]junk", "$['ok\"]", "$.items[9]", "$.items[-2]",
                     "$.items[999999999999999999999]", "$.missing", "$.items[0][", "$.items[0].oops"] {
            check(JSONPath.query(root, path).isEmpty, "invalid JSONPath \(path)")
        }
        for path in ["/api/", "/api/one/two", "/no-api/v2.0", "/api/v2.0/items(1"] {
            check(ODataCompletion.resource(path) == nil, "invalid resource \(path)")
        }
    }
}
