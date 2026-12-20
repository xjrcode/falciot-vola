import FalciotBusinessCentral
import AppKit
import Yams

/// Business Central modules (BusinessCentral.swift): URLs per family, key formatting, the company key, `$metadata`
/// (the APIs' entity sets, the web services' company containment, actions, aliases, read-only properties), the
/// variables kept in sync (and read back after an older build dropped the settings), the assistant's request for each
/// operation, the file (round trip, a 1.4.1 reader's view and the URLs it sends), moves, creating a module, discovery
/// through a stand-in for the network, the exporters and MCP. No network at all: discovery answers come from
/// `BCStore.fetcher`. Every id, name and host is invented (a "Bookshop Ltd" company, an `acme/books/v1.0` route,
/// zero GUIDs, example.com); files only in `<folder>/bc-<uuid>`, removed afterwards.
enum SelfTestBusinessCentral {
    struct Result: Sendable { let ok: Bool; let what: String }

    static let tenant = "00000000-0000-0000-0000-000000000000"
    static let companyID = "11111111-1111-1111-1111-111111111111"
    static let outletID = "22222222-2222-2222-2222-222222222222"
    static let saasRoot = "https://api.businesscentral.dynamics.com/v2.0/00000000-0000-0000-0000-000000000000/production"

    /// An invented API `$metadata`: an alias, an enum, a complex type, computed and read-only properties, containment,
    /// actions bound to one entity and to a collection.
    static let apiMetadata = """
    <?xml version="1.0" encoding="utf-8"?>
    <edmx:Edmx Version="4.0" xmlns:edmx="http://docs.oasis-open.org/odata/ns/edmx">
      <edmx:DataServices>
        <Schema Namespace="Example.Books" Alias="EB" xmlns="http://docs.oasis-open.org/odata/ns/edm">
          <EnumType Name="contactType"><Member Name="Company" Value="0"/><Member Name="Person" Value="1"/></EnumType>
          <ComplexType Name="postalAddress"><Property Name="city" Type="Edm.String"/></ComplexType>
          <EntityType Name="company">
            <Key><PropertyRef Name="id"/></Key>
            <Property Name="id" Type="Edm.Guid" Nullable="false"/>
            <Property Name="name" Type="Edm.String"/>
            <Property Name="displayName" Type="Edm.String"/>
            <NavigationProperty Name="customers" Type="Collection(EB.customer)" ContainsTarget="true"/>
          </EntityType>
          <EntityType Name="customer">
            <Key><PropertyRef Name="id"/></Key>
            <Property Name="id" Type="Edm.Guid" Nullable="false"/>
            <Property Name="number" Type="Edm.String" MaxLength="20"/>
            <Property Name="displayName" Type="Edm.String"/>
            <Property Name="type" Type="EB.contactType"/>
            <Property Name="email" Type="Edm.String"/>
            <Property Name="creditLimit" Type="Edm.Decimal" Scale="Variable"/>
            <Property Name="blocked" Type="Edm.Boolean"/>
            <Property Name="address" Type="EB.postalAddress"/>
            <Property Name="lastModifiedDateTime" Type="Edm.DateTimeOffset"><Annotation Term="Org.OData.Core.V1.Computed" Bool="true"/></Property>
            <NavigationProperty Name="paymentTerm" Type="EB.paymentTerm"/>
            <NavigationProperty Name="salesOrders" Type="Collection(EB.salesOrder)"/>
          </EntityType>
          <EntityType Name="paymentTerm">
            <Key><PropertyRef Name="code"/></Key>
            <Property Name="code" Type="Edm.String" Nullable="false"/>
            <Property Name="dueDays" Type="Edm.Int32"/>
          </EntityType>
          <EntityType Name="salesOrder">
            <Key><PropertyRef Name="id"/></Key>
            <Property Name="id" Type="Edm.Guid" Nullable="false"/>
            <Property Name="number" Type="Edm.String"/>
            <Property Name="orderDate" Type="Edm.Date"/>
            <Property Name="status" Type="Edm.String">
              <Annotation Term="Org.OData.Core.V1.Permissions"><EnumMember>Org.OData.Core.V1.Permission/Read</EnumMember></Annotation>
            </Property>
          </EntityType>
          <Action Name="ship" IsBound="true"><Parameter Name="bindingParameter" Type="EB.salesOrder"/></Action>
          <Action Name="shipAll" IsBound="true"><Parameter Name="bindingParameter" Type="Collection(EB.salesOrder)"/><Parameter Name="onDate" Type="Edm.Date"/></Action>
          <EntityContainer Name="default">
            <EntitySet Name="companies" EntityType="EB.company"/>
            <EntitySet Name="customers" EntityType="EB.customer"/>
            <EntitySet Name="salesOrders" EntityType="EB.salesOrder"/>
            <EntitySet Name="paymentTerms" EntityType="EB.paymentTerm"/>
          </EntityContainer>
        </Schema>
      </edmx:DataServices>
    </edmx:Edmx>
    """

    /// An invented web services `$metadata`: the only entity set is `Company`, the published pages are its
    /// containment navigation properties; an unbound action published as an action import; a composite key.
    static let webMetadata = """
    <?xml version="1.0" encoding="utf-8"?>
    <edmx:Edmx Version="4.0" xmlns:edmx="http://docs.oasis-open.org/odata/ns/edmx">
      <edmx:DataServices>
        <Schema Namespace="BOOKS" xmlns="http://docs.oasis-open.org/odata/ns/edm">
          <EntityType Name="Company">
            <Key><PropertyRef Name="Name"/></Key>
            <Property Name="Name" Type="Edm.String" Nullable="false"/>
            <NavigationProperty Name="Book_List" Type="Collection(BOOKS.Book_List)" ContainsTarget="true"/>
            <NavigationProperty Name="Loans" Type="Collection(BOOKS.Loans)" ContainsTarget="true"/>
          </EntityType>
          <EntityType Name="Book_List">
            <Key><PropertyRef Name="No"/></Key>
            <Property Name="No" Type="Edm.String" Nullable="false"/>
            <Property Name="Title" Type="Edm.String"/>
            <Property Name="Pages" Type="Edm.Int32"/>
          </EntityType>
          <EntityType Name="Loans">
            <Key><PropertyRef Name="Book_No"/><PropertyRef Name="Line_No"/></Key>
            <Property Name="Book_No" Type="Edm.String" Nullable="false"/>
            <Property Name="Line_No" Type="Edm.Int32" Nullable="false"/>
            <Property Name="Due" Type="Edm.Date"/>
          </EntityType>
          <Action Name="Circulation_Renew"><Parameter Name="loanNo" Type="Edm.String"/><Parameter Name="days" Type="Edm.Int32"/><ReturnType Type="Edm.String"/></Action>
          <EntityContainer Name="BOOKS">
            <EntitySet Name="Company" EntityType="BOOKS.Company"/>
            <ActionImport Name="Circulation_Renew" Action="BOOKS.Circulation_Renew"/>
          </EntityContainer>
        </Schema>
      </edmx:DataServices>
    </edmx:Edmx>
    """

    static let companiesAnswer = #"{"@odata.context":"x","value":[{"id":"11111111-1111-1111-1111-111111111111","name":"Bookshop Ltd","displayName":"Bookshop Ltd"},{"id":"22222222-2222-2222-2222-222222222222","name":"Bookshop Outlet","displayName":"Bookshop Outlet (test)"}]}"#
    static let routesAnswer = #"{"value":[{"route":"v2.0"},{"route":"beta"},{"route":"acme/books/v1.0"},{"publisher":"acme","group":"loans","version":"v2.0"}]}"#

    // MARK: building blocks

    /// A Bookshop collection with a Business Central module (company chosen, a sub-folder, a request in each), a
    /// plain folder, a GraphQL module and a request at the root.
    static func collection() -> CollectionFile {
        var m = BusinessCentral.newModule()
        m.meta = Meta(id: "fld_bcmodule01", description: nil, sortKey: Num(1))
        m.name = "Bookshop BC"
        m.module?.tenant = tenant
        m.module?.companyId = companyID
        m.module?.companyName = "Bookshop Ltd"
        m.environment = .object([KeyVal(key: "page_size", value: .string("20"))])
        var list = Request(); list.meta = Meta(id: "req_bclist001", description: nil, sortKey: Num(1)); list.name = "List customers"
        list.url = "{{ _.bc_root }}/api/v2.0/companies({{ _.bc_company_id }})/customers"
        list.parameters = [KV(name: "$top", value: "{{ _.page_size }}")]
        list.authentication = .object([])
        var books = Request(); books.meta = Meta(id: "req_bcbooks01", description: nil, sortKey: Num(1)); books.name = "Books"
        books.url = "{{ _.bc_root }}/ODataV4/Company('{{ _.bc_company_key }}')/Book_List"
        books.authentication = .object([])
        var sub = Folder(); sub.meta = Meta(id: "fld_bcsub0001", description: nil, sortKey: Num(2)); sub.name = "Web services"
        sub.children = [.request(books)]
        m.children = [.request(list), .folder(sub)]
        var plain = Folder(); plain.meta = Meta(id: "fld_plain0001", description: nil, sortKey: Num(2)); plain.name = "Misc"
        var health = Request(); health.meta = Meta(id: "req_health001", description: nil, sortKey: Num(3)); health.name = "Health"
        health.url = "https://shop.example.com/health"; health.authentication = .object([])
        let gql = SelfTestModules.gql("req_bcgql0001", "Books", url: "https://shop.example.com/graphql", query: "{ books { id } }", sort: 1)
        var gm = Folder(); gm.meta = Meta(id: "fld_gqlmod001", description: nil, sortKey: Num(4)); gm.name = "Shop GraphQL"
        gm.module = FolderModule(kind: FolderModule.graphQL, url: "https://shop.example.com/graphql")
        gm.children = [.request(gql)]
        var c = CollectionFile()
        c.name = "Bookshop"
        c.meta = Meta(id: "wrk_bc0000001", description: nil, sortKey: nil)
        c.collection = [.folder(m), .folder(plain), .request(health), .folder(gm)]
        return BusinessCentral.synced(c)
    }

    static func moduleOf(_ c: CollectionFile) -> Folder? { BusinessCentral.all(c.collection ?? []).first }

    @MainActor
    static func run(folder: URL) async -> (results: [Result], info: [String]) {
        var results: [Result] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: what)) }
        let dir = folder.appendingPathComponent("bc-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let saved = SettingsStore.load()

        urlChecks(check)
        metadataChecks(check)
        variableChecks(check)
        await assistantChecks(check)
        await completionChecks(check)
        filterChecks(check)
        syntaxChecks(check)
        caretChecks(check)
        await inheritedParameterChecks(check)
        await fileChecks(dir, check)
        moveChecks(check)
        await discoveryChecks(dir, check)
        await exportChecks(check)
        localizationChecks(check)

        SettingsStore.save(saved)
        return (results, ["INFO business central: \(results.filter(\.ok).count) of \(results.count) checks passed"])
    }

    // MARK: URLs and keys

    static func urlChecks(_ check: (Bool, String) -> Void) {
        typealias F = BusinessCentral.Family
        let bases = [F.standard("v2.0").base, F.custom("acme/books/v1.0").base, F.webServices.base]
        check(bases == ["{{ _.bc_root }}/api/v2.0", "{{ _.bc_root }}/api/acme/books/v1.0", "{{ _.bc_root }}/ODataV4"],
              "business central: the three URL families from the root (\(bases))")
        var m = FolderModule(kind: FolderModule.businessCentral, url: "")
        m.tenant = " " + tenant + " "; m.environment = ""
        let saas = BusinessCentral.root(m)
        m.url = "https://bc.example.com:7048/BC/"
        let custom = BusinessCentral.root(m)
        check(saas == saasRoot && custom == "https://bc.example.com:7048/BC",
              "business central: the root online (tenant and environment, production by default) and a custom root without its slash")
        let fams = BusinessCentral.families(routes: ["beta", "acme/books/v1.0", "v2.0"])
        check(fams == [.standard("beta"), .standard("v2.0"), .custom("acme/books/v1.0"), .webServices]
              && BusinessCentral.families(routes: nil) == [.standard("v2.0"), .webServices],
              "business central: routes without a slash are the standard API's versions, the others extensions; the web services last")
        let r1 = BusinessCentral.route(.object([KeyVal(key: "route", value: .string("acme/books/v1.0"))]))
        let r2 = BusinessCentral.route(.object([KeyVal(key: "publisher", value: .string("acme")), KeyVal(key: "group", value: .string("loans")), KeyVal(key: "version", value: .string("v2.0"))]))
        check(r1 == "acme/books/v1.0" && r2 == "acme/loans/v2.0", "business central: a route read from `route`, or from publisher, group and version")
        check(BusinessCentral.companySegment(.standard("v2.0")) == "companies({{ _.bc_company_id }})"
              && BusinessCentral.companySegment(.webServices) == "Company('{{ _.bc_company_key }}')"
              && BusinessCentral.companyParameter(.webServices) == "{{ _.bc_company_name }}",
              "business central: company scoping, by id in the APIs and by name in the web services")
        let keys = [BusinessCentral.formatKey(companyID, type: "Edm.Guid"), BusinessCentral.formatKey("42", type: "Edm.Int32"),
                    BusinessCentral.formatKey("O'Neil", type: "Edm.String"), BusinessCentral.formatKey("{{ _.no }}", type: "Edm.String")]
        check(keys == [companyID, "42", "'O''Neil'", "'{{ _.no }}'"], "business central: keys: GUIDs and numbers bare, text quoted with ' doubled (\(keys))")
        let composite = BusinessCentral.keySegment([("Book_No", "Edm.String", "B-1"), ("Line_No", "Edm.Int32", "10000")])
        check(composite == "(Book_No='B-1',Line_No=10000)" && BusinessCentral.keySegment([("id", "Edm.Guid", companyID)]) == "(" + companyID + ")",
              "business central: one key in parentheses, several as name=value (\(composite))")
        let key = BusinessCentral.companyKey("O'Neil & Sons / 100% #1?")
        check(key == "O''Neil & Sons %2F 100%25 %231%3F", "business central: the company key doubles quotes and encodes what would break a path (\(key))")
    }

    // MARK: $metadata

    static func metadataChecks(_ check: (Bool, String) -> Void) {
        guard let api = CSDL.parse(Data(apiMetadata.utf8)), let web = CSDL.parse(Data(webMetadata.utf8)) else {
            check(false, "business central: both $metadata documents are read"); return
        }
        let targets = api.targets(webServices: false)
        check(targets.map(\.name) == ["companies", "customers", "salesOrders", "paymentTerms"]
              && targets.first?.scoped == false && targets.dropFirst().allSatisfy(\.scoped),
              "business central $metadata: the APIs' entity sets, all under the company but companies (\(targets.map(\.name)))")
        let customer = api.entityType("Example.Books.customer")
        check(customer?.key == ["id"] && customer?.properties.first { $0.name == "type" }?.type == "Example.Books.contactType"
              && customer?.navigation.first { $0.name == "salesOrders" }?.type == "Collection(Example.Books.salesOrder)",
              "business central $metadata: keys, properties and navigation, the schema's alias resolved")
        let computed = customer?.properties.filter(\.computed).map(\.name) ?? []
        let readOnly = api.entityType("Example.Books.salesOrder")?.properties.filter(\.computed).map(\.name) ?? []
        check(computed == ["lastModifiedDateTime"] && readOnly == ["status"], "business central $metadata: computed and read-only properties are marked")
        let writable = customer.map { api.writable($0).map(\.name) } ?? []
        check(writable == ["number", "displayName", "type", "email", "creditLimit", "blocked", "address"],
              "business central $metadata: a body leaves out the GUID key and what is computed (\(writable))")
        check(api.placeholder("Example.Books.contactType") == .string("Company") && api.placeholder("Example.Books.postalAddress") == .object([])
              && api.placeholder("Edm.Decimal") == .int(0) && api.placeholder("Edm.Date") == .string("0001-01-01")
              && api.placeholder("Collection(Edm.String)") == .array([]),
              "business central $metadata: typed placeholders (enums by their first member, complex types, numbers, dates, collections)")
        let bound = api.boundActions("Example.Books.salesOrder")
        check(bound.map(\.qualifiedName) == ["Example.Books.ship", "Example.Books.shipAll"] && !CSDL.bindsCollection(bound[0]) && CSDL.bindsCollection(bound[1]),
              "business central $metadata: actions bound to an entity and to a collection")
        let pages = web.targets(webServices: true)
        check(pages.map(\.name) == ["Book_List", "Loans"] && pages.allSatisfy(\.scoped) && web.entityType("BOOKS.Loans")?.key == ["Book_No", "Line_No"],
              "business central $metadata: in the web services the pages are the Company's containment navigation properties (\(pages.map(\.name)))")
        check(web.actionImports.first?.name == "Circulation_Renew" && web.action("BOOKS.Circulation_Renew")?.parameters.count == 2,
              "business central $metadata: an unbound action from its action import")
        check(CSDL.parse(Data("<html><body>no</body></html>".utf8)) == nil && CSDL.parse(Data("not xml <".utf8)) == nil,
              "business central $metadata: what is not CSDL is refused")
        let entity = #"<?xml version="1.0"?><!DOCTYPE x [<!ENTITY e SYSTEM "file:///etc/hosts">]><Schema Namespace="X"><EntityType Name="&e;"/></Schema>"#
        let parsedEntity = CSDL.parse(Data(entity.utf8))
        check(parsedEntity.map { !$0.entityTypes.keys.contains { $0.contains("localhost") } } ?? true,
              "business central $metadata: external entities are never read")
    }

    // MARK: variables

    static func variableChecks(_ check: (Bool, String) -> Void) {
        let fresh = BusinessCentral.newModule()
        let names = fresh.environment?.objectPairs.map(\.key) ?? []
        check(names == BusinessCentral.Var.all && fresh.environment?["bc_environment"]?.string == "production"
              && fresh.authentication?["accessTokenUrl"]?.string == "https://login.microsoftonline.com/{{ _.bc_tenant }}/oauth2/v2.0/token"
              && fresh.authentication?["scope"]?.string == "https://api.businesscentral.dynamics.com/.default"
              && fresh.authentication?["grantType"]?.string == "client_credentials" && fresh.authentication?["clientId"]?.string == "",
              "business central variables: a new module has its six variables and OAuth 2.0 client credentials against Microsoft Entra, client id empty")
        let c = collection()
        let m = moduleOf(c)
        let env = m?.environment
        check(env?["bc_root"]?.string == saasRoot && env?["bc_company_id"]?.string == companyID && env?["bc_company_key"]?.string == "Bookshop Ltd"
              && env?.objectPairs.first?.key == "page_size",
              "business central variables: written from the settings; the person's own variables stay where they are")
        var items = c.collection ?? []
        items.mutate("fld_bcmodule01") { it in if case .folder(var f) = it { f.module?.environment = "sandbox"; f.module?.companyName = "O'Neil"; it = .folder(f) } }
        let changed = BusinessCentral.sync(&items)
        let after = BusinessCentral.all(items).first?.environment
        let again = BusinessCentral.sync(&items)
        check(changed && !again && after?["bc_root"]?.string == saasRoot.replacingOccurrences(of: "production", with: "sandbox")
              && after?["bc_company_key"]?.string == "O''Neil",
              "business central variables: a new environment or company reaches the variables; a second run changes nothing")
        // An older build dropped the settings: they come back from the variables.
        var dropped = m?.module
        dropped?.tenant = nil; dropped?.environment = nil; dropped?.companyId = nil; dropped?.companyName = nil
        let back = dropped.map { BusinessCentral.recovered($0, from: env) }
        check(back == m?.module, "business central variables: settings an older build dropped are read back from the variables")
        // The person's edit of a variable the module owns is put back.
        var edited = c.collection ?? []
        edited.mutate("fld_bcmodule01") { it in if case .folder(var f) = it { f.environment?["bc_company_id"] = .string("x"); it = .folder(f) } }
        BusinessCentral.sync(&edited)
        check(BusinessCentral.all(edited).first?.environment?["bc_company_id"]?.string == companyID,
              "business central variables: a variable the module owns follows its settings")
    }

    // MARK: the assistant

    @MainActor
    static func assistantChecks(_ check: (Bool, String) -> Void) async {
        guard let api = CSDL.parse(Data(apiMetadata.utf8)), let web = CSDL.parse(Data(webMetadata.utf8)) else { check(false, "business central assistant: metadata"); return }
        let customers = api.targets(webServices: false).first { $0.name == "customers" }
        let orders = api.targets(webServices: false).first { $0.name == "salesOrders" }
        var s = BusinessCentral.Spec()
        s.target = customers
        s.select = ["number", "displayName"]; s.filter = "displayName eq 'Bookshop'"; s.orderby = "number desc"; s.top = " 50 "
        s.expand = ["paymentTerm"]; s.schemaVersion1 = true; s.readOnlyIntent = true
        let list = BusinessCentral.request(s, metadata: api)
        let listParams = (list.parameters ?? []).map { $0.name + "=" + $0.value }
        check(list.method == "GET" && list.url == "{{ _.bc_root }}/api/v2.0/companies({{ _.bc_company_id }})/customers"
              && listParams == ["$select=number,displayName", "$expand=paymentTerm", "$filter=displayName eq 'Bookshop'", "$orderby=number desc", "$top=50", "$schemaversion=1.0"]
              && list.headers?.map(\.name) == ["Data-Access-Intent"] && list.body == nil && list.name == String(format: L("Listar %@"), "customers")
              && list.authentication == .object([]),
              "business central assistant: List — GET, the query options as query parameters, the read-only header, inherits the module's auth (\(listParams))")
        s.operation = .get; s.keys = [("id", "Edm.Guid", companyID)]
        let get = BusinessCentral.request(s, metadata: api)
        check(get.url.hasSuffix("/customers(" + companyID + ")") && (get.parameters ?? []).map(\.name) == ["$select", "$expand", "$schemaversion"] && get.name == String(format: L("Obtener %@"), "customer"),
              "business central assistant: Get one — the key in the URL, $select and $expand only")
        // An expand with options of its own: its fields, a filter, and what is expanded inside it.
        check(BCExpandOptions.text("salesOrders", select: [], filter: " ", nested: []) == "salesOrders"
              && BCExpandOptions.text("salesOrders", select: ["number", "id"], filter: "number ne ''", nested: ["customer($select=email)"])
                 == "salesOrders($select=number,id;$filter=number ne '';$expand=customer($select=email))",
              "business central assistant: an expand's options go in its parentheses, separated by semicolons")
        if let customer = api.targets(webServices: false).first(where: { $0.name == "customers" }).flatMap({ api.entityType($0.type) }) {
            var o: [String: BCExpandOptions] = ["salesOrders": BCExpandOptions(), "paymentTerm": BCExpandOptions()]
            let plain = BCExpandOptions.texts(type: customer, path: "", options: o, metadata: api)
            o["salesOrders"]?.filter = "number ne ''"
            o["orphan/inside"] = BCExpandOptions()
            let withFilter = BCExpandOptions.texts(type: customer, path: "", options: o, metadata: api)
            check(plain == ["paymentTerm", "salesOrders"] && withFilter == ["paymentTerm", "salesOrders($filter=number ne '')"],
                  "business central assistant: ticked expands come in alphabetical order, each with its own options")
        } else { check(false, "business central assistant: the test $metadata has the customer type") }
        s.operation = .create; s.select = []; s.schemaVersion1 = false; s.readOnlyIntent = false
        s.body = customers.flatMap { api.entityType($0.type) }.map { api.writable($0) } ?? []
        let create = BusinessCentral.request(s, metadata: api)
        let body = try? OrderedJSON.parse(create.body?.text ?? "")
        check(create.method == "POST" && create.url.hasSuffix("/customers") && create.body?.mimeType == "application/json"
              && body?.objectPairs.map(\.key) == ["number", "displayName", "type", "email", "creditLimit", "blocked", "address"]
              && body?["blocked"] == .bool(false) && body?["type"]?.string == "Company" && create.headers?.map(\.name) == ["Content-Type"] && create.parameters == nil,
              "business central assistant: Create — POST with a JSON skeleton of the writable properties, typed placeholders")
        s.operation = .update; s.body = [CSDL.Property(name: "email", type: "Edm.String")]
        let update = BusinessCentral.request(s, metadata: api)
        check(update.method == "PATCH" && update.url.hasSuffix("(" + companyID + ")") && update.headers?.map { $0.name + ":" + $0.value } == ["Content-Type:application/json", "If-Match:*"]
              && update.body?.text?.contains("\"email\"") == true,
              "business central assistant: Update — PATCH to the key with If-Match: * and the chosen properties")
        s.operation = .delete
        let delete = BusinessCentral.request(s, metadata: api)
        check(delete.method == "DELETE" && delete.body == nil && delete.headers?.map(\.name) == ["If-Match"], "business central assistant: Delete — DELETE with If-Match: *, no body")
        var a = BusinessCentral.Spec()
        a.target = orders; a.operation = .action; a.keys = [("id", "Edm.Guid", companyID)]
        a.action = api.action("Example.Books.ship")
        let ship = BusinessCentral.request(a, metadata: api)
        a.action = api.action("Example.Books.shipAll")
        let shipAll = BusinessCentral.request(a, metadata: api)
        check(ship.method == "POST" && ship.url.hasSuffix("/salesOrders(" + companyID + ")/Example.Books.ship") && ship.body?.text == "{}"
              && shipAll.url.hasSuffix("/salesOrders/Example.Books.shipAll") && (try? OrderedJSON.parse(shipAll.body?.text ?? ""))?["onDate"]?.string == "0001-01-01",
              "business central assistant: a bound action — on one entity by its key, on the collection without one; its parameters in the body")
        var w = BusinessCentral.Spec()
        w.family = .webServices
        w.target = web.targets(webServices: true).first { $0.name == "Loans" }
        w.operation = .get; w.keys = [("Book_No", "Edm.String", "B-1"), ("Line_No", "Edm.Int32", "10000")]
        let loan = BusinessCentral.request(w, metadata: web)
        var imp = BusinessCentral.Spec()
        imp.family = .webServices; imp.operation = .action; imp.actionImport = "Circulation_Renew"; imp.name = "Renew a loan"
        let renew = BusinessCentral.request(imp, metadata: web)
        let renewBody = try? OrderedJSON.parse(renew.body?.text ?? "")
        check(loan.url == "{{ _.bc_root }}/ODataV4/Company('{{ _.bc_company_key }}')/Loans(Book_No='B-1',Line_No=10000)"
              && renew.url == "{{ _.bc_root }}/ODataV4/Circulation_Renew" && renew.parameters?.first.map { $0.name + "=" + $0.value } == "company={{ _.bc_company_name }}"
              && renewBody?.objectPairs.map(\.key) == ["loanNo", "days"] && renew.name == "Renew a loan",
              "business central assistant: web services — Company('…') and a composite key; an unbound action with ?company= and its parameters")
        var ext = BusinessCentral.Spec()
        ext.family = .custom("acme/books/v1.0"); ext.target = customers
        check(BusinessCentral.request(ext, metadata: api).url == "{{ _.bc_root }}/api/acme/books/v1.0/companies({{ _.bc_company_id }})/customers",
              "business central assistant: an extension's API under its route")
        // What is sent: the module's variables resolved (a request made by the assistant, inside the module).
        let model = AppModel(readOnly: true)
        let d = CollectionDoc(file: collection(), url: URL(fileURLWithPath: "/dev/null"))
        model.docs = [d]
        var made = BusinessCentral.request(s, metadata: api)
        s.operation = .list; s.select = ["number"]; s.top = ""; s.filter = ""; s.orderby = ""; s.expand = []
        made = BusinessCentral.request(s, metadata: api)
        model.insertBusinessCentralRequest(made, parent: "fld_bcsub0001")
        let sent = try? await model.builder(for: made.id)?.resolvedURL().absoluteString
        check(sent == saasRoot + "/api/v2.0/companies(" + companyID + ")/customers?%24select=number" && model.selection == .item(made.id)
              && BusinessCentral.module(holding: made.id, in: d.file.collection ?? [])?.id == "fld_bcmodule01",
              "business central assistant: the request goes into the folder it was opened from and resolves to the module's root and company (\(sent ?? "-"))")
    }

    // MARK: the file

    @MainActor
    static func fileChecks(_ dir: URL, _ check: (Bool, String) -> Void) async {
        let c = collection()
        let text = YAMLIO.encode2(c)
        let back = try? YAMLIO.decode(text)
        check(back == c && back.map(YAMLIO.encode2) == text, "business central file: read back the same and written back byte for byte")
        let block = "  module:\n    kind: businesscentral\n    tenant: \(tenant)\n    environment: production\n    companyId: \(companyID)\n    companyName: Bookshop Ltd\n"
        check(text.contains(block) && !text.contains("kind: businesscentral\n    url:"), "business central file: `module:` with kind and its settings, no empty url")
        // A key a later version adds is kept.
        let future = text.replacingOccurrences(of: "    companyName: Bookshop Ltd\n", with: "    companyName: Bookshop Ltd\n    region: north\n")
        check(future != text && (try? YAMLIO.decode(future)).map(YAMLIO.encode2) == future, "business central file: a module key this version does not know is kept as written")
        // What 1.4.1 does with it: a module of a kind it does not know is a plain folder; it keeps kind and url only.
        let old = text.components(separatedBy: "\n").filter { line in
            !["    tenant:", "    environment:", "    companyId:", "    companyName:"].contains { line.hasPrefix($0) }
        }.joined(separator: "\n")
        let oldFile = try? YAMLIO.decode(old)
        // 1.4.1 sends with the folder's variables, and knows nothing of the module: the same as a plain folder here.
        var plainFile = oldFile
        if var items = plainFile?.collection {
            items.mutate("fld_bcmodule01") { it in if case .folder(var f) = it { f.module = nil; it = .folder(f) } }
            plainFile?.collection = items
        }
        let mNew = AppModel(readOnly: true), mOld = AppModel(readOnly: true)
        mNew.docs = [CollectionDoc(file: c, url: dir.appendingPathComponent("new.yaml"))]
        if let p = plainFile { mOld.docs = [CollectionDoc(file: p, url: dir.appendingPathComponent("old.yaml"))] }
        var same = 0
        let ids = ["req_bclist001", "req_bcbooks01", "req_health001"]
        for id in ids {
            let u0 = try? await mNew.builder(for: id)?.resolvedURL()
            let u1 = try? await mOld.builder(for: id)?.resolvedURL()
            if let u0, u0 == u1 { same += 1 }
        }
        let books = try? await mNew.builder(for: "req_bcbooks01")?.resolvedURL().absoluteString
        check(old.contains("kind: businesscentral") && !old.contains("    tenant:") && oldFile != nil && Modules.all(oldFile?.collection ?? []).count == 1 && same == ids.count
              && books == saasRoot + "/ODataV4/Company('Bookshop%20Ltd')/Book_List",
              "business central file: a 1.4.1 reader sees a plain folder whose requests resolve to the same URLs (\(same) of \(ids.count); \(books ?? "-"))")
        let reopened = oldFile.map(BusinessCentral.synced)
        check(reopened.flatMap(moduleOf)?.module == moduleOf(c)?.module && reopened.flatMap(moduleOf)?.environment == moduleOf(c)?.environment,
              "business central file: opened again here, the settings 1.4.1 dropped come back from the variables")
        // On load: written by this build, read by FolderStore, nothing lost.
        let data = dir.appendingPathComponent("load", isDirectory: true)
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try? old.write(to: data.appendingPathComponent("bookshop.yaml"), atomically: true, encoding: .utf8)
        let loaded = FolderStore.load(folder: data).docs.first?.file
        check(loaded.flatMap(moduleOf)?.module?.companyName == "Bookshop Ltd", "business central file: loading a file 1.4.1 saved gives the module its settings back")
    }

    // MARK: moving and creating

    @MainActor
    static func moveChecks(_ check: (Bool, String) -> Void) {
        let items = collection().collection ?? []
        let canMove = { (id: String, to: String?) -> Bool in Modules.canMove(id, into: to, in: items) }
        check(canMove("req_bclist001", nil) && canMove("req_health001", "fld_bcmodule01") && canMove("req_health001", "fld_bcsub0001")
              && canMove("fld_plain0001", "fld_bcmodule01") && canMove("fld_bcsub0001", nil),
              "business central moves: plain requests and folders come into and leave the module freely, sub-folders included")
        check(!canMove("fld_bcmodule01", "fld_gqlmod001") && !canMove("fld_gqlmod001", "fld_bcmodule01") && !canMove("fld_gqlmod001", "fld_bcsub0001")
              && !canMove("req_bcgql0001", "fld_bcmodule01") && canMove("fld_bcmodule01", "fld_plain0001"),
              "business central moves: no module inside another, a GraphQL operation stays in GraphQL modules; a module may go into a plain folder")
        var nested = items
        var other = BusinessCentral.newModule(); other.meta = Meta(id: "fld_bcmodule02", description: nil, sortKey: Num(9))
        var holder = Folder(); holder.meta = Meta(id: "fld_holder001", description: nil, sortKey: Num(8)); holder.children = [.folder(other)]
        nested.append(.folder(holder))
        check(!Modules.canMove("fld_bcmodule02", into: "fld_bcmodule01", in: nested) && !Modules.canMove("fld_holder001", into: "fld_bcsub0001", in: nested),
              "business central moves: neither another module nor a folder holding one goes into a module")
        check(AppModel.moveRefusal("fld_bcmodule02", nested) == L("Un módulo no puede ir dentro de otro módulo.")
              && AppModel.moveRefusal("fld_holder001", nested) == L("Una carpeta con módulos no puede ir dentro de otro módulo."),
              "business central moves: the refusal says why")
        // Creating: beside the outermost module when asked from inside one; opened on its page; a new request inside
        // starts at the root.
        let m = AppModel(readOnly: true)
        let d = CollectionDoc(file: collection(), url: URL(fileURLWithPath: "/dev/null"))
        m.docs = [d]
        let made = m.addBusinessCentralModule(in: d.id, parent: "fld_bcsub0001")
        let root = d.file.collection ?? []
        check(made != nil && root.contains { $0.id == made } && m.selection == .item(made ?? "") && m.viewState(for: .item(made ?? "")).folderTab == 2,
              "business central: a module asked for inside another goes beside it, at the collection's root, opened on its authentication")
        m.addRequest(in: d.id, parent: "fld_bcsub0001")
        let r = m.selectedRequestID.flatMap { m.request($0) }
        check(r?.url == "{{ _.bc_root }}/" && r?.method == "GET", "business central: a new request inside a module starts at its root")
        // The magic wand of a GraphQL module: what the assistant builds becomes a new operation of the module, named after it.
        let gql = m.addGraphQLModule(in: d.id, parent: nil) ?? ""
        m.updateFolder(gql) { $0.module?.url = "https://example.test/graphql" }
        let made2 = m.addGraphQLOperation(module: gql, GQLBuilder.Output(query: "query { shop { name } }", variables: .object([])))
        let op = made2.flatMap { m.request($0) }
        let body = op?.body?.text.flatMap { try? OrderedJSON.parse($0) }
        check(op?.name == "shop" && op?.method == "POST" && op?.url == "https://example.test/graphql"
              && body?["query"]?.string == "query { shop { name } }" && m.selection == .item(made2 ?? "")
              && (d.file.collection ?? []).ancestors(of: made2 ?? "")?.last?.id == gql,
              "graphql module wand: the assistant's operation is added to the module, named after it, and opened")
        check(m.addGraphQLOperation(module: gql, GQLBuilder.Output(query: "", variables: .object([]))) == nil
              && m.addGraphQLOperation(module: "fld_bcmodule01", GQLBuilder.Output(query: "{ a }", variables: .object([]))) == nil,
              "graphql module wand: nothing ticked, or a module that is not GraphQL, adds nothing")
        // Deleting the request just made (its tab is active) keeps the sidebar on this collection, on the folder it was
        // in, even with a tab of another collection beside it (that tab used to take over, collection and all).
        let otherDoc = CollectionDoc(file: CollectionFile(), url: URL(fileURLWithPath: "/dev/null"))
        m.docs.append(otherDoc)
        let elsewhere = m.addRequest(in: otherDoc.id, parent: nil) ?? ""
        let fresh = m.addRequest(in: d.id, parent: "fld_bcmodule01") ?? ""
        m.delete(fresh)
        check(otherDoc.id != d.id && m.selectedCollectionID == d.id && m.selection == .item("fld_bcmodule01")
              && !m.openTabs.contains(.item(fresh)) && m.openTabs.contains(.item(elsewhere)),
              "delete: removing the active request stays in its collection, on its folder, and leaves other tabs open")
        let inner = m.addRequest(in: d.id, parent: "fld_bcsub0001") ?? ""
        m.delete("fld_bcsub0001")
        check(m.selectedCollectionID == d.id && m.selection == .item("fld_bcmodule01")
              && !m.openTabs.contains(.item(inner)) && m.request(inner) == nil,
              "delete: removing a folder closes the tabs of what it held and shows the folder above")
        check(GQLOperationName.of("query Orders($n: Int) { orders(first: $n) { id } }") == "Orders"
              && GQLOperationName.of("mutation { productUpdate(input: {}) { product { id } } }") == "productUpdate"
              && GQLOperationName.of("{ a: orders { id } }") == "a" && GQLOperationName.of("  ") == nil,
              "graphql module wand: the operation's name, else its first field")
        // A setting changed on the module reaches what its requests send.
        m.updateFolder("fld_bcmodule01") { $0.module?.companyId = outletID }
        check(m.folder("fld_bcmodule01")?.environment?["bc_company_id"]?.string == outletID,
              "business central: a company chosen on the module is in its variables at once")
    }

    // MARK: discovery

    @MainActor
    static func discoveryChecks(_ dir: URL, _ check: (Bool, String) -> Void) async {
        let data = dir.appendingPathComponent("discovery", isDirectory: true)
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let m = AppModel(readOnly: false)
        m.settings.dataFolder = data.path
        let d = CollectionDoc(file: collection(), url: data.appendingPathComponent("bookshop.yaml"))
        m.docs = [d]
        var asked: [String] = []
        var answers: [String: BCFetch] = [:]
        answers["companies"] = BCFetch(status: 200, body: Data(companiesAnswer.utf8))
        answers["apiRoutes"] = BCFetch(status: 200, body: Data(routesAnswer.utf8))
        answers["v2.0/$metadata"] = BCFetch(status: 200, body: Data(apiMetadata.utf8))
        answers["ODataV4/$metadata"] = BCFetch(status: 401, body: Data(#"{"error":{"code":"Unauthorized","message":"The credentials are invalid."}}"#.utf8))
        m.bcStore.fetcher = { (url: URL) async -> BCFetch in
            asked.append(url.absoluteString)
            let hit = answers.keys.sorted { $0.count > $1.count }.first { url.absoluteString.hasSuffix($0) }
            return hit.flatMap { answers[$0] } ?? BCFetch(status: 404)
        }
        await m.refreshBusinessCentralOnOpen("req_bclist001")?.value
        let key = m.bcStateKey("fld_bcmodule01") ?? ""
        let s = m.bcStore.state(key)
        let again = m.refreshBusinessCentralOnOpen("fld_bcmodule01")
        check(asked == [saasRoot + "/api/v2.0/companies", saasRoot + "/api/microsoft/runtime/beta/companies(" + companyID + ")/apiRoutes"] && again == nil
              && s.companies?.map(\.name) == ["Bookshop Ltd", "Bookshop Outlet"] && s.companies?.last?.displayName == "Bookshop Outlet (test)"
              && s.routes == ["v2.0", "beta", "acme/books/v1.0", "acme/loans/v2.0"] && m.history("req_bclist001").isEmpty,
              "business central discovery: opening a request finds the companies, then the routes, once per run; nothing in the history (\(asked))")
        let meta = await m.loadBusinessCentralMetadata("fld_bcmodule01", .standard("v2.0"))
        let calls = m.bcStore.calls
        let cached = await m.loadBusinessCentralMetadata("fld_bcmodule01", .standard("v2.0"))
        check(meta?.entitySets.count == 4 && cached == meta && m.bcStore.calls == calls && asked.last == saasRoot + "/api/v2.0/$metadata",
              "business central discovery: $metadata asked for once, read and kept in memory")
        let listURL = "{{ _.bc_root }}/api/v2.0/companies({{ _.bc_company_id }})/customers"
        let target = m.odataTarget(requestID: "req_bclist001", url: listURL)
        let offered = m.odataWords(target, parameter: "$filter")?.find("num", 3)?.items.map(\.label) ?? []
        let beta = m.odataTarget(requestID: "req_bclist001", url: "{{ _.bc_root }}/api/beta/companies({{ _.bc_company_id }})/customers")
        check(target?.family == .standard("v2.0") && target?.segments == ["companies", "customers"] && offered.contains("number") && offered.contains("eq")
              && m.odataWords(target, parameter: "$top") == nil && m.odataWords(target, parameter: " $Select ") != nil
              && m.odataStatus(target!) == nil && beta != nil && m.odataStatus(beta!) == L("Leyendo los campos ($metadata)…")
              && m.odataTarget(requestID: "req_health001", url: listURL) == nil
              && m.odataTarget(requestID: "req_bclist001", url: "https://shop.example.com/health") == nil,
              "business central completion: a module's request offers the fields of what its URL addresses once the family's $metadata is in memory; another family, another parameter or a request outside the module, nothing")
        let before = m.bcStore.calls
        if let target { await m.loadODataMetadata(target) }
        check(m.bcStore.calls == before, "business central completion: metadata already in memory is not asked for again")
        // A field drawn before the metadata arrived offers it once it is there; a family that cannot be read says so.
        let late = AppModel(readOnly: false)
        late.settings.dataFolder = data.path
        late.docs = [CollectionDoc(file: collection(), url: data.appendingPathComponent("late.yaml"))]
        late.bcStore.fetcher = m.bcStore.fetcher
        let lateTarget = late.odataTarget(requestID: "req_bclist001", url: listURL)
        let early = late.odataWords(lateTarget, parameter: "$filter")
        let nothingYet = early?.find("num", 3) == nil
        if let lateTarget { await late.loadODataMetadata(lateTarget) }
        let then = early?.find("num", 3)?.items.map(\.label) ?? []
        if let beta { await m.loadODataMetadata(beta) }
        let betaStatus = beta.flatMap { m.odataStatus($0) } ?? ""
        check(nothingYet && then.contains("number") && early?.status?() == nil && betaStatus.hasPrefix(String(format: L("No se han podido leer los campos ($metadata): %@"), "")) && betaStatus.contains("404"),
              "business central completion: a field drawn before the $metadata arrived offers the fields once it is there; a family that cannot be read says why (\(betaStatus))")
        let failed = await m.loadBusinessCentralMetadata("fld_bcmodule01", .webServices)
        let mkey = await m.bcMetadataKey("fld_bcmodule01", .webServices) ?? ""
        let problem = m.bcStore.metadataErrors[mkey] ?? ""
        check(failed == nil && problem.contains("401") && problem.contains("The credentials are invalid."),
              "business central discovery: a failure is said in plain words, with the server's message (\(problem))")
        // A new environment: another key, found out again at the next opening.
        m.updateFolder("fld_bcmodule01") { $0.module?.environment = "sandbox" }
        answers["companies"] = BCFetch(error: "offline")
        await m.refreshBusinessCentralOnOpen("fld_bcmodule01")?.value
        let s2 = m.bcStore.state(m.bcStateKey("fld_bcmodule01") ?? "")
        check(asked.contains(saasRoot.replacingOccurrences(of: "production", with: "sandbox") + "/api/v2.0/companies")
              && s2.companies == nil && (s2.companiesError ?? "").contains("offline"),
              "business central discovery: another environment is found out again; a failed call keeps nothing and says why")
        // Never in a read-only model, and nothing to ask without a tenant.
        let ro = AppModel(readOnly: true)
        ro.docs = [CollectionDoc(file: collection(), url: data.appendingPathComponent("ro.yaml"))]
        var empty = CollectionFile(); empty.collection = [.folder(BusinessCentral.newModule())]
        let blank = AppModel(readOnly: false)
        blank.settings.dataFolder = data.path
        blank.docs = [CollectionDoc(file: empty, url: data.appendingPathComponent("blank.yaml"))]
        let blankID = BusinessCentral.all(empty.collection ?? []).first?.id ?? ""
        check(ro.refreshBusinessCentralOnOpen("fld_bcmodule01") == nil && blank.refreshBusinessCentralOnOpen(blankID) == nil,
              "business central discovery: never in a read-only model; nothing asked before a tenant or a root is set")
        m.flushSaves(); blank.flushSaves()
    }

    // MARK: exports and MCP

    @MainActor
    static func exportChecks(_ check: (Bool, String) -> Void) async {
        let c = collection()
        let insomnia = (try? InsomniaFormat.yaml(Modules.flattened(c).compactedValues())) ?? ""
        check(!insomnia.isEmpty && !insomnia.contains("kind: businesscentral") && !insomnia.contains("companyId") && insomnia.contains("bc_company_id") && insomnia.contains("{{ _.bc_root }}"),
              "business central export: Insomnia gets a plain folder with its variables, the requests as written")
        let inlined = BusinessCentral.inlined(c)
        let e = Postman.export(inlined.compactedValues())
        let postman = e.collection.prettyJSON()
        let plainEnv = moduleOf(inlined)?.environment?.objectPairs.map(\.key)
        check(postman.contains(saasRoot + "/api/v2.0/companies(" + companyID + ")/customers") && !postman.contains("bc_root")
              && postman.contains("login.microsoftonline.com/" + tenant + "/oauth2") && plainEnv == ["page_size"],
              "business central export: Postman gets the module's variables written into its requests and authentication; the person's own variables stay")
        let vola = YAMLIO.encode2(c)
        check(vola.contains("kind: businesscentral"), "business central export: Vola's own format keeps the module")
        // MCP
        let m = AppModel(readOnly: true)
        let d = CollectionDoc(file: c, url: URL(fileURLWithPath: "/dev/null"))
        m.docs = [d]
        let tools = MCPTools(model: m)
        let listed = (try? await tools.call("list_requests", ["collection_id": d.id])) as? [String: Any]
        let rows = listed?["items"] as? [[String: Any]] ?? []
        let mod = rows.first { $0["id"] as? String == "fld_bcmodule01" }
        let req = rows.first { $0["id"] as? String == "req_bcbooks01" }
        check(mod?["module"] as? String == "businesscentral" && mod?["url"] as? String == saasRoot && req?["module_id"] as? String == "fld_bcmodule01",
              "business central MCP: the module's row has its kind and root, its requests the module's id")
    }

    // MARK: translations

    /// Every text of the Business Central files (and the menu items elsewhere) has an English and a Catalan translation.
    // MARK: field names in the query options

    @MainActor
    static func completionChecks(_ check: (Bool, String) -> Void) async {
        guard let api = CSDL.parse(Data(apiMetadata.utf8)), let web = CSDL.parse(Data(webMetadata.utf8)),
              let customer = api.entityType("Example.Books.customer") else { check(false, "business central completion: metadata"); return }
        let standard = ODataCompletion.resource("{{ _.bc_root }}/api/v2.0/companies({{ _.bc_company_id }})/customers?$top=1")
        let custom = ODataCompletion.resource("https://bc.example.com/x/api/acme/books/v1.0/companies(1)/loans('a/b')/lines")
        let services = ODataCompletion.resource("{{ _.bc_root }}/ODataV4/Company('{{ _.bc_company_key }}')/Book_List")
        check(standard?.family == .standard("v2.0") && standard?.segments == ["companies", "customers"]
              && custom?.family == .custom("acme/books/v1.0") && custom?.segments == ["companies", "loans", "lines"]
              && services?.family == .webServices && services?.segments == ["Company", "Book_List"]
              && ODataCompletion.resource("https://shop.example.com/health") == nil && ODataCompletion.resource("{{ _.bc_root }}/api/acme") == nil,
              "business central completion: a URL gives its family and its segments without keys (a slash inside a key is not a segment)")
        // Dates by name and operators by their plain words, on a type made here.
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(secondsFromGMT: 7200) ?? .current
        let at = Date(timeIntervalSince1970: 1_773_135_000)        // 2026-03-10 09:30:00 UTC, 11:30 there
        let doc = CSDL.EntityType(name: "doc", namespace: "Example", properties: [
            CSDL.Property(name: "createdAt", type: "Edm.DateTimeOffset"), CSDL.Property(name: "dueDate", type: "Edm.Date"), CSDL.Property(name: "title", type: "Edm.String"),
            CSDL.Property(name: "locked", type: "Edm.Boolean")])
        func offered(_ text: String) -> [TemplateCompletionItem] {
            guard let f = ODataCompletion.suggestions(option: "$filter", text: text, caret: (text as NSString).length, type: doc, csdl: api, now: at, calendar: cal, { $0 }) else { return [] }
            return TemplateCompletionCatalog.filter(f.items, query: (text as NSString).substring(with: f.range))
        }
        let stamp = offered("createdAt ge tod"), day = offered("title eq 'a' and dueDate lt "), none = offered("title eq tod")
        check(stamp.map { $0.label + "=" + $0.insertion.text } == ["today=2026-03-09T22:00:00Z"] && offered("createdAt le no").contains { $0.insertion.text == "2026-03-10T09:30:00Z" }
              && day.filter { $0.mark == .date }.map { $0.label + "=" + $0.body } == ["today=2026-03-10", "yesterday=2026-03-09", "tomorrow=2026-03-11"] && none.isEmpty,
              "business central completion: after a date field and its comparison, today, yesterday, tomorrow and now write the date (\(stamp.map(\.body)) \(day.map(\.label)))")
        let yesNo = offered("locked eq "), signs = offered("title ").filter { $0.mark == .word }.map(\.sign)
        check(yesNo.prefix(2).map(\.label) == ["true", "false"] && !yesNo.contains { $0.mark == .word || $0.mark == .date } && offered("locked eq to").allSatisfy { $0.mark == .function }
              && signs == ["=", "≠", ">", "≥", "<", "≤", "&", "|", "!", "∈"],
              "business central completion: a yes/no field is compared with true or false, no operator follows a comparison, and each operator has its own sign (\(yesNo.map(\.label)) \(signs))")
        let equal = offered("title equal").map(\.label), greater = offered("title great").map(\.label)
        check(equal.first == "eq" && greater == ["gt", "ge"] && offered("title e").first?.mark == .word && offered("ti").first?.mark == .field,
              "business central completion: an operator is found by its plain words too; fields, operators and functions are told apart (\(equal) \(greater))")
        check(ODataCompletion.entityType(["companies", "customers"], in: api)?.name == "customer"
              && ODataCompletion.entityType(["customers", "salesOrders", "$count"], in: api)?.name == "salesOrder"
              && ODataCompletion.entityType(["Company", "Book_List"], in: web)?.name == "Book_List"
              && ODataCompletion.entityType(["companies", "customers", "Example.Books.ship"], in: api) == nil
              && ODataCompletion.entityType([], in: api) == nil,
              "business central completion: the segments lead to an entity type through entity sets and navigation properties; an action or an unknown name to none")
        func offer(_ option: String, _ text: String) -> (range: NSRange, labels: [String])? {
            ODataCompletion.suggestions(option: option, text: text, caret: (text as NSString).length, type: customer, csdl: api) { $0 }
                .map { ($0.range, $0.items.map(\.label)) }
        }
        let filter = offer("$filter", "blocked eq true and dis")
        let best = ODataCompletion.suggestions(option: "$filter", text: "dis", caret: 3, type: customer, csdl: api).map { TemplateCompletionCatalog.filter($0.items, query: "dis") }
        check(filter?.range == NSRange(location: 20, length: 3) && filter?.labels.prefix(3) == ["address", "blocked", "creditLimit"]
              && filter?.labels.contains("paymentTerm/") == true && filter?.labels.contains("salesOrders/") == false
              && filter?.labels.contains("eq") == true && filter?.labels.contains("contains") == true && best?.first?.label == "displayName",
              "business central completion: $filter offers the entity's fields in order, the single-valued relations to follow, the operators and the functions")
        let nested = offer("$filter", "paymentTerm/du")
        check(nested?.range == NSRange(location: 12, length: 2) && nested?.labels == ["code", "dueDays"] && offer("$filter", "salesOrder/x") == nil,
              "business central completion: after `relation/` the fields are those of the related entity")
        check(offer("$filter", "displayName eq 'Boo") == nil && offer("$filter", "creditLimit gt 20") == nil
              && offer("$filter", "lastModifiedDateTime ge 2026-01-02T10") == nil && offer("$filter", "displayName eq 'a' and nu") != nil,
              "business central completion: nothing is offered inside a text or a number, and it is again after the text closes")
        let expand = offer("$expand", ""), select = offer("$select", "number,di"), order = offer("$orderby", "number d")
        check(expand?.labels == ["paymentTerm", "salesOrders"] && select?.range == NSRange(location: 7, length: 2) && select?.labels.contains("eq") == false
              && select?.labels.contains("paymentTerm/") == false && order?.labels.contains("desc") == true && order?.labels.contains("eq") == false
              && offer("$top", "5") == nil && offer("filter", "nu") == nil,
              "business central completion: $expand offers the relations, $select the fields alone, $orderby the fields and the directions; other parameters nothing")
        // The real controller on a text view in a window that is never shown: typing opens the list, a complete word hides it.
        let flow: [String] = {
            var seen: [String] = []
            let (storage, container) = PillTextView.textKit1Stack(containerSize: NSSize(width: 400, height: 1000), widthTracksTextView: true)
            let tv = PillTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 40), textContainer: container)
            tv.ownedStorage = storage
            tv.configurePlainCode(font: .monospacedSystemFont(ofSize: 12, weight: .regular))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 40), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = tv
            tv.enableTemplateCompletion { nil }
            let words = ODataCompletion.words(option: "$filter", type: customer, csdl: api)
            tv.setWordCompletion { text, caret in words?.find(text, caret) }
            guard let c = tv.completion else { return ["no controller"] }
            func type(_ s: String) { for ch in s { tv.insertText(String(ch), replacementRange: tv.selectedRange()) } }
            type("nu")
            seen.append(c.openLabels.joined(separator: "|"))                 // not asked for: nothing by itself
            c.wordsWhileTyping = true
            type("m")
            seen.append(c.openLabels.joined(separator: "|"))
            seen.append(c.pick(label: "number") ? tv.string : "not offered")
            type(" e")
            seen.append(c.openLabels.prefix(2).joined(separator: "|") + (c.openLabels.contains("eq") ? "|eq" : ""))
            type("q")
            seen.append(c.openLabels.isEmpty ? "closed" : "open")
            type(" 'nu")
            seen.append(c.openLabels.isEmpty ? "closed" : "open")
            type("' and paymentTerm/")
            c.openManually()
            // Asked for: the language's choices first, then what any field offers (the tags).
            seen.append(c.openLabels.prefix(2).joined(separator: "|") + (c.openLabels.contains("uuid") ? "|+tags" : ""))
            c.pick(label: "dueDays")
            seen.append(tv.string)
            type(" zz")
            seen.append(c.openLabels.isEmpty ? "closed" : "open")
            c.openManually()
            // No field is called that: asked for, the list still finds what any field offers (a faker here).
            seen.append(c.openLabels.joined(separator: "|"))
            c.close()
            window.close()
            return seen
        }()
        let expected = ["", "number", "number", "email|address|eq", "closed", "closed", "code|dueDays|+tags", "number eq 'nu' and paymentTerm/dueDays", "closed", "faker · randomBsBuzz"]
        check(flow == expected, "business central completion: the list opens while a field is typed, hides when the word is complete or nothing matches, and follows a relation (\(flow))")
    }

    /// The response filter's own names (jq and JSONPath), from an invented body.
    static func filterChecks(_ check: (Bool, String) -> Void) {
        let body = #"{"count": 2, "value": [{"id": 1, "name": "Ada", "api_token": "s3cret", "address": {"city": "Vic"}}, {"id": 2}], "odd key": true}"#
        guard let json = try? OrderedJSON.parse(body) else { check(false, "filter completion: the body"); return }
        let jq = TemplateCompletionCatalog.jqItems(json) { $0 }, path = TemplateCompletionCatalog.jsonPathItems(json)
        let labels = jq.map(\.label)
        check(labels.prefix(7) == [".count", ".value", ".id", ".name", ".api_token", ".address", ".city"] && labels.contains(".[\"odd key\"]")
              && labels.contains(".value[]") && labels.contains(".value[].address.city") && labels.contains("select")
              && jq.first { $0.label == ".api_token" }?.detail == "••••••" && jq.first { $0.label == "select" }?.insertion.text == "select()"
              && jq.first { $0.label == "select" }?.insertion.selection == NSRange(location: 7, length: 0),
              "filter completion: jq is offered each field as a step, the paths with arrays iterated and its functions; a credential's value is hidden")
        func at(_ text: String) -> (range: NSRange, first: String?)? {
            TemplateCompletionCatalog.filterSuggestions(text: text, caret: (text as NSString).length, jq: jq, jsonPath: path)
                .map { ($0.range, TemplateCompletionCatalog.filter($0.items, query: (text as NSString).substring(with: $0.range)).first?.label) }
        }
        let step = at(".value[] | .na"), whole = at(".value[].add"), jsonPath = at("$.value[0].na"), call = at(".value[] | sel")
        let every = TemplateCompletionCatalog.filterSuggestions(text: "$.value[*].", caret: 11, jq: jq, jsonPath: path)
            .map { TemplateCompletionCatalog.filter($0.items, query: "$.value[*].").map(\.label) } ?? []
        check(path.map(\.label).prefix(3) == ["$.count", "$.value", "$.value[*]"] && every.prefix(2) == ["$.value[*].id", "$.value[*].name"]
              && every.contains("$.value[*].address.city") && at("$.value[1].addr")?.first == "$.value[1].address" && at(".value[0].na")?.first == ".value[0].name"
              && path.first { $0.label == "$.value[*].api_token" }?.detail == "••••••" && path.contains { $0.label == "$['odd key']" },
              "filter completion: the paths cover every element of an array, and an index already typed keeps being offered its fields (\(every.prefix(3)))")
        check(step?.range == NSRange(location: 11, length: 3) && step?.first == ".name" && whole?.range == NSRange(location: 0, length: 12)
              && whole?.first == ".value[].address" && jsonPath?.range == NSRange(location: 0, length: 13) && jsonPath?.first == "$.value[0].name"
              && call?.first == "select" && at(".value[] | select(.name == \"Ad") == nil,
              "filter completion: the token before the caret is completed (a step after a pipe, a whole path, a function), a JSONPath as a whole, nothing inside a string")
    }

    /// A field that loses the focus keeps no caret of its own. In a window off screen that only says it is key.
    @MainActor
    static func caretChecks(_ check: (Bool, String) -> Void) {
        final class KeyWindow: NSWindow { override var isKeyWindow: Bool { true }; override var canBecomeKey: Bool { true } }
        let w = KeyWindow(contentRect: NSRect(x: -5000, y: -5000, width: 300, height: 80), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        let a = TemplateFieldView(frame: NSRect(x: 0, y: 40, width: 300, height: 24)), b = TemplateFieldView(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        for v in [a, b] { v.textView.string = "number eq"; w.contentView?.addSubview(v) }
        func carets(_ v: NSView) -> Int { v.subviews.reduce(0) { $0 + ((($1 as? NSTextInsertionIndicator).map { !$0.isHidden && $0.displayMode != .hidden } ?? false) ? 1 : 0) + carets($1) } }
        w.orderBack(nil)
        w.makeFirstResponder(a.textView)
        a.textView.setSelectedRange(NSRange(location: 9, length: 0))
        RunLoop.main.run(until: Date() + 0.2)
        let focused = carets(a)
        w.makeFirstResponder(b.textView)
        RunLoop.main.run(until: Date() + 0.2)
        let left = carets(a)
        check(focused == 1 && left == 0 && a.textView.selectedRange() == NSRange(location: 0, length: 0), "template field: the caret goes with the focus (\(focused) → \(left))")
        w.close()
    }

    /// The colours of a filter's text.
    static func syntaxChecks(_ check: (Bool, String) -> Void) {
        func kinds(_ spans: [FilterSyntax.Span], _ text: String) -> String {
            spans.map { s in
                let name = s.color === CodeTheme.key ? "k" : s.color === CodeTheme.string ? "s" : s.color === CodeTheme.number ? "n"
                    : s.color === CodeTheme.keyword ? "w" : s.color === CodeTheme.attribute ? "f" : s.color === CodeTheme.meta ? "m" : "?"
                return name + ":" + (text as NSString).substring(with: s.range)
            }.joined(separator: " ")
        }
        let odata = "name eq 'a b' and startswith(code,'x') and total gt 10.5 and id eq 01234567-89ab-cdef-0123-456789abcdef and at ge 2024-01-15T10:00:00Z"
        let o = kinds(FilterSyntax.odata(odata), odata)
        check(o == "k:name w:eq s:'a b' w:and f:startswith k:code s:'x' w:and k:total w:gt n:10.5 w:and k:id w:eq n:01234567-89ab-cdef-0123-456789abcdef w:and k:at w:ge n:2024-01-15T10:00:00Z",
              "filter colours: OData's fields, words, functions, strings, numbers, ids and dates (\(o))")
        let jq = #".value[0] | select(.name == "A\"d" and .n > 2) | keys"#, path = "$.value[*].name"
        let j = kinds(FilterSyntax.jq(jq), jq), p = kinds(FilterSyntax.jq(path), path)
        check(j == #"k:value n:0 f:select k:name s:"A\"d" w:and k:n n:2 f:keys"# && p == "m:$ k:value k:name" && FilterSyntax.jq("\"open").count == 1,
              "filter colours: jq's fields, functions, words, strings and numbers; a JSONPath's root and steps; an open string to the end (\(j) · \(p))")
    }

    /// Query parameters given by the folders above a request (a module is a folder).
    @MainActor
    static func inheritedParameterChecks(_ check: (Bool, String) -> Void) async {
        func off(_ n: String, _ v: String) -> KV { var k = KV(name: n, value: v); k.disabled = true; return k }
        var outer = Folder(); outer.name = "Outer"
        outer.parameters = [KV(name: "$schemaversion", value: "1.0"), KV(name: "tenant", value: "a"), off("off", "x")]
        var inner = Folder(); inner.name = "Inner"
        inner.parameters = [KV(name: " tenant ", value: "b"), KV(name: "$top", value: "{{ _.n }}")]
        var r = Request(); r.url = "https://shop.example.com/api/v2.0/things"
        r.parameters = [KV(name: "$top", value: "5"), off("$schemaversion", "2.0"), KV(name: "page", value: "1")]
        let given = RequestBuilder.inheritedParameters(request: r, ancestors: [outer, inner])
        check(given.map { $0.parameter.name + "=" + $0.parameter.value + "@" + $0.folder + ($0.replaced ? "!" : "") }
                == ["$schemaversion=1.0@Outer!", " tenant =b@Inner", "$top={{ _.n }}@Inner!"],
              "inherited parameters: the folders' ticked ones, the inner folder's over the outer's, replaced by the request's own of the same name even when unticked")
        var file = CollectionFile()
        file.environments?.data = .object([KeyVal(key: "n", value: .string("9"))])
        let b = RequestBuilder(file: file, request: r, ancestors: [outer, inner], subEnvironment: nil, settings: AppSettings(), provider: nil)
        let sent = (try? await b.renderURLAndQuery(b.makeRenderer(sideEffects: false)))?.query.map { $0.0 + "=" + $0.1 } ?? []
        var plain = r; plain.parameters = nil
        let pb = RequestBuilder(file: file, request: plain, ancestors: [outer, inner], subEnvironment: nil, settings: AppSettings(), provider: nil)
        let all = (try? await pb.renderURLAndQuery(pb.makeRenderer(sideEffects: false)))?.query.map { $0.0 + "=" + $0.1 } ?? []
        check(sent == [" tenant =b", "$top=5", "page=1"] && all == ["$schemaversion=1.0", " tenant =b", "$top=9"],
              "inherited parameters: sent before the request's own, with templates rendered; an unticked own one of the same name leaves the inherited one out (\(sent) \(all))")
        var c = CollectionFile(); c.collection = [.folder(outer)]
        let text = (try? YAMLEncoder().encode(c)) ?? ""
        let back = (try? YAMLDecoder().decode(CollectionFile.self, from: text))?.collection?.first
        var bare = Folder(); bare.name = "Bare"
        var c2 = CollectionFile(); c2.collection = [.folder(bare)]
        if case .folder(let f)? = back {
            check(f.parameters == outer.parameters && !((try? YAMLEncoder().encode(c2)) ?? "parameters").contains("parameters"),
                  "inherited parameters: kept in the file with the folder; a folder without them is written as before")
        } else { check(false, "inherited parameters: the file round trip") }
        var kept = Request(); kept.name = "Kept"; kept.url = "https://shop.example.com/things"; kept.parameters = [off("tenant", "")]
        var takes = Request(); takes.name = "Takes"; takes.url = kept.url
        var mod = outer; mod.children = [.request(kept), .request(takes)]
        var c3 = CollectionFile(); c3.collection = [.folder(mod)]
        if case .folder(let f)? = Modules.flattened(c3).collection?.first, case .request(let k)? = f.children?.first, case .request(let t)? = f.children?.last {
            check(f.parameters == nil && (k.parameters ?? []).map(\.name) == ["$schemaversion", "tenant"] && k.parameters?.last?.enabled == false
                  && (t.parameters ?? []).map { $0.name + "=" + $0.value } == ["$schemaversion=1.0", "tenant=a"],
                  "inherited parameters: an export to a format without them puts them into each request, but for the ones it leaves out")
        } else { check(false, "inherited parameters: the flattened export") }
    }

    static func localizationChecks(_ check: (Bool, String) -> Void) {
        guard let root = SelfTest.sourceRoot else { check(false, "business central idiomas: the source tree"); return }
        let en = SelfTest.localizationTable("en"), ca = SelfTest.localizationTable("ca")
        var keys: Set<String> = ["Nuevo módulo Business Central", "Nuevo módulo Business Central aquí", "Asistente Business Central…",
                                 "Recargar empresas y rutas", "Módulo Business Central", "Un módulo no puede ir dentro de otro módulo.",
                                 "Campos", "Relaciones", "Operadores y funciones", "Rutas", "Funciones", "Fechas", "Valores", "igual a", "distinto de", "mayor que", "mayor o igual que", "menor que", "menor o igual que",
                                 "Una carpeta con módulos no puede ir dentro de otro módulo.",
                                 "bc_root, bc_tenant, bc_environment, bc_company_id, bc_company_name y bc_company_key las escribe el módulo a partir de sus ajustes: cámbialas arriba."]
        let pattern = #"(?:\bL|Text|Button|Toggle|Label|TextField|Picker|DisclosureGroup|\.help)\("((?:[^"\\]|\\.)*)""#
        let re = try! NSRegularExpression(pattern: pattern)
        for file in ["BusinessCentral.swift", "BusinessCentralDiscovery.swift", "BusinessCentralViews.swift"] {
            guard let text = try? String(contentsOf: root.appendingPathComponent("Sources/Vola/" + file), encoding: .utf8) else { check(false, "business central idiomas: read \(file)"); continue }
            let ns = text as NSString
            for match in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let k = ns.substring(with: match.range(at: 1))
                if k.isEmpty || k.contains("\\(") { continue }
                keys.insert(k)
            }
        }
        let missing = keys.filter { en[$0] == nil || ca[$0] == nil }.sorted()
        check(missing.isEmpty && keys.count > 40, "business central idiomas: every text translated to English and Catalan (\(keys.count) texts; missing \(missing.prefix(8)))")
    }
}

/// Test aid for the pictures (`--ui-demo open:bc-module | open:bc-assistant`, a read-only run that never sends):
/// invented findings for the module shown — two companies, a few routes, the API's `$metadata`.
enum BCDemo {
    @MainActor
    static func seed(_ model: AppModel, moduleID: String) async {
        guard let key = model.bcStateKey(moduleID) else { return }
        let company = model.folder(moduleID)?.module?.companyId
        let companies = [BCStore.Company(id: SelfTestBusinessCentral.companyID, name: "Bookshop Ltd", displayName: "Bookshop Ltd"),
                         BCStore.Company(id: SelfTestBusinessCentral.outletID, name: "Bookshop Outlet", displayName: "Bookshop Outlet")]
        model.bcStore.update(key) { s in
            s.companies = companies; s.companiesAt = Date(); s.routes = ["v2.0", "beta", "acme/books/v1.0"]; s.routesAt = Date(); s.routesCompany = company
        }
        if let mk = await model.bcMetadataKey(moduleID, .standard("v2.0")), let c = CSDL.parse(Data(SelfTestBusinessCentral.apiMetadata.utf8)) {
            model.bcStore.setMetadata(mk, c)
        }
    }
}
