import Foundation

// Native, table-driven implementation of the `{% faker 'name' %}` template tag.
//
// Each name stands for one kind of made-up value (a name, an e-mail, a date…), generated with English data. The
// names are the ones collection files already use, so existing requests keep working; the
// values follow the shape faker produces (not the same random words, which do not matter).

/// Random source for template tags. System randomness when sending; a fixed seed for previews, so a live
/// preview shows a stable sample value instead of changing on every keystroke.
final class TemplateRandom {
    private var state: UInt64
    private let seeded: Bool

    init() { state = 0; seeded = false }
    init(seed: UInt64) { state = seed; seeded = true }

    /// Seed derived from a text (FNV-1a), e.g. the tag source plus its occurrence number.
    static func seed(for text: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }

    func next() -> UInt64 {
        guard seeded else { return UInt64.random(in: .min ... .max) }
        // SplitMix64
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    func int(_ range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound) &+ 1
        if span == 0 { return Int(truncatingIfNeeded: next()) }
        return range.lowerBound + Int(next() % span)
    }
    func double() -> Double { Double(next() >> 11) / Double(UInt64(1) << 53) }
    func bool() -> Bool { next() & 1 == 1 }
    func pick<T>(_ a: [T]) -> T { a[int(0...(a.count - 1))] }
    func digits(_ n: Int) -> String { String((0..<n).map { _ in Character(String(int(0...9))) }) }
    func chars(_ n: Int, from set: String) -> String {
        let a = Array(set)
        return String((0..<n).map { _ in pick(a) })
    }
    /// faker's `#` (digit) / `?` (letter) pattern.
    func pattern(_ p: String) -> String {
        String(p.map { c -> Character in
            switch c {
            case "#": return Character(String(int(0...9)))
            case "?": return pick(Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ"))
            default: return c
            }
        })
    }
    /// 16 random bytes shaped as an RFC 4122 version 4 UUID.
    func uuid() -> String {
        var b = (0..<16).map { _ in UInt8(truncatingIfNeeded: next()) }
        b[6] = (b[6] & 0x0F) | 0x40
        b[8] = (b[8] & 0x3F) | 0x80
        let h = b.map { String(format: "%02x", $0) }.joined()
        let s = Array(h)
        return String(s[0..<8]) + "-" + String(s[8..<12]) + "-" + String(s[12..<16]) + "-" + String(s[16..<20]) + "-" + String(s[20..<32])
    }
}

enum Faker {
    private typealias R = TemplateRandom

    /// The faker function names, in the order the autocomplete lists them.
    static let names: [String] = [
        "guid", "timestamp", "isoTimestamp", "randomUUID", "randomAlphaNumeric", "randomBoolean", "randomInt", "randomColor",
        "randomHexColor", "randomAbbreviation", "randomIP", "randomIPV6", "randomMACAddress", "randomPassword", "randomLocale",
        "randomUserAgent", "randomProtocol", "randomSemver", "randomFirstName", "randomLastName", "randomFullName",
        "randomNamePrefix", "randomNameSuffix", "randomJobArea", "randomJobDescriptor", "randomJobTitle", "randomJobType",
        "randomPhoneNumber", "randomPhoneNumberExt", "randomCity", "randomStreetName", "randomStreetAddress", "randomCountry",
        "randomCountryCode", "randomLatitude", "randomLongitude", "randomAvatarImage", "randomImageUrl", "randomAbstractImage",
        "randomAnimalsImage", "randomBusinessImage", "randomCatsImage", "randomCityImage", "randomFoodImage",
        "randomNightlifeImage", "randomFashionImage", "randomPeopleImage", "randomNatureImage", "randomSportsImage",
        "randomTransportImage", "randomImageDataUri", "randomBankAccount", "randomBankAccountName", "randomCreditCardMask",
        "randomBankAccountBic", "randomBankAccountIban", "randomTransactionType", "randomCurrencyCode", "randomCurrencyName",
        "randomCurrencySymbol", "randomBitcoin", "randomCompanyName", "randomCompanySuffix", "randomBs", "randomBsAdjective",
        "randomBsBuzz", "randomBsNoun", "randomCatchPhrase", "randomCatchPhraseAdjective", "randomCatchPhraseDescriptor",
        "randomCatchPhraseNoun", "randomDatabaseColumn", "randomDatabaseType", "randomDatabaseCollation", "randomDatabaseEngine",
        "randomDateFuture", "randomDatePast", "randomDateRecent", "randomWeekday", "randomMonth", "randomDomainName",
        "randomDomainSuffix", "randomDomainWord", "randomEmail", "randomExampleEmail", "randomUserName", "randomUrl",
        "randomFileName", "randomFileType", "randomFileExt", "randomCommonFileName", "randomCommonFileType", "randomCommonFileExt",
        "randomFilePath", "randomDirectoryPath", "randomMimeType", "randomPrice", "randomProduct", "randomProductAdjective",
        "randomProductMaterial", "randomProductName", "randomDepartment", "randomNoun", "randomVerb", "randomIngverb",
        "randomAdjective", "randomWord", "randomWords", "randomPhrase", "randomLoremWord", "randomLoremWords",
        "randomLoremSentence", "randomLoremSentences", "randomLoremParagraph", "randomLoremParagraphs", "randomLoremText",
        "randomLoremSlug", "randomLoremLines",
    ]

    /// nil = unknown function name.
    static func generate(_ name: String, _ r: TemplateRandom) -> String? {
        functions[name]?(r)
    }

    // MARK: data (English, like faker's default locale)

    private static let firstNames = ["James", "Mary", "Robert", "Patricia", "John", "Jennifer", "Michael", "Linda", "David", "Elizabeth",
        "William", "Barbara", "Richard", "Susan", "Joseph", "Jessica", "Thomas", "Sarah", "Charles", "Karen", "Christopher", "Lisa",
        "Daniel", "Nancy", "Matthew", "Betty", "Anthony", "Sandra", "Mark", "Ashley", "Donald", "Kimberly", "Steven", "Emily",
        "Andrew", "Donna", "Paul", "Michelle", "Joshua", "Carol", "Kenneth", "Amanda", "Kevin", "Melissa", "Brian", "Deborah"]
    private static let lastNames = ["Smith", "Johnson", "Williams", "Brown", "Jones", "Garcia", "Miller", "Davis", "Rodriguez", "Martinez",
        "Hernandez", "Lopez", "Gonzalez", "Wilson", "Anderson", "Thomas", "Taylor", "Moore", "Jackson", "Martin", "Lee", "Perez",
        "Thompson", "White", "Harris", "Sanchez", "Clark", "Ramirez", "Lewis", "Robinson", "Walker", "Young", "Allen", "King",
        "Wright", "Scott", "Torres", "Nguyen", "Hill", "Flores", "Green", "Adams", "Nelson", "Baker", "Hall", "Rivera", "Campbell"]
    private static let prefixes = ["Mr.", "Mrs.", "Ms.", "Miss", "Dr."]
    private static let suffixes = ["Jr.", "Sr.", "I", "II", "III", "IV", "V", "MD", "DDS", "PhD", "DVM"]
    private static let jobDescriptors = ["Lead", "Senior", "Direct", "Corporate", "Dynamic", "Future", "Product", "National", "Regional",
        "District", "Central", "Global", "Customer", "Investor", "International", "Legacy", "Forward", "Internal", "Human", "Chief", "Principal"]
    private static let jobAreas = ["Solutions", "Program", "Brand", "Security", "Research", "Marketing", "Directives", "Implementation",
        "Integration", "Functionality", "Response", "Paradigm", "Tactics", "Identity", "Markets", "Group", "Division", "Applications",
        "Optimization", "Operations", "Infrastructure", "Intranet", "Communications", "Web", "Branding", "Quality", "Assurance",
        "Mobility", "Accounts", "Factors", "Creative", "Configuration", "Accountability", "Interactions", "Usability", "Metrics"]
    private static let jobTypes = ["Supervisor", "Associate", "Executive", "Liaison", "Officer", "Manager", "Engineer", "Specialist",
        "Director", "Coordinator", "Administrator", "Architect", "Analyst", "Designer", "Planner", "Orchestrator", "Technician",
        "Developer", "Producer", "Consultant", "Assistant", "Facilitator", "Agent", "Representative", "Strategist"]
    private static let cityPrefixes = ["North", "East", "West", "South", "New", "Lake", "Port", "Fort", "Saint"]
    private static let citySuffixes = ["town", "ton", "land", "ville", "berg", "burgh", "borough", "bury", "view", "port", "mouth",
        "stad", "furt", "chester", "fort", "haven", "side", "shire", "field", "dale"]
    private static let streetSuffixes = ["Street", "Avenue", "Road", "Lane", "Drive", "Way", "Boulevard", "Court", "Place", "Terrace",
        "Circle", "Parkway", "Square", "Trail", "Highway"]
    private static let countries: [(String, String)] = [("Spain", "ES"), ("France", "FR"), ("Germany", "DE"), ("Italy", "IT"),
        ("Portugal", "PT"), ("United Kingdom", "GB"), ("Ireland", "IE"), ("Netherlands", "NL"), ("Belgium", "BE"), ("Switzerland", "CH"),
        ("Austria", "AT"), ("Denmark", "DK"), ("Sweden", "SE"), ("Norway", "NO"), ("Finland", "FI"), ("Poland", "PL"), ("Greece", "GR"),
        ("United States of America", "US"), ("Canada", "CA"), ("Mexico", "MX"), ("Brazil", "BR"), ("Argentina", "AR"), ("Chile", "CL"),
        ("Colombia", "CO"), ("Peru", "PE"), ("Japan", "JP"), ("China", "CN"), ("India", "IN"), ("South Korea", "KR"),
        ("Australia", "AU"), ("New Zealand", "NZ"), ("South Africa", "ZA"), ("Morocco", "MA"), ("Egypt", "EG"), ("Andorra", "AD"),
        ("Turkey", "TR"), ("Israel", "IL"), ("Singapore", "SG"), ("Thailand", "TH"), ("Vietnam", "VN")]
    private static let colors = ["red", "green", "blue", "yellow", "purple", "mint green", "teal", "white", "black", "orange", "pink",
        "grey", "maroon", "violet", "turquoise", "tan", "sky blue", "salmon", "plum", "orchid", "olive", "magenta", "lime", "ivory",
        "indigo", "gold", "fuchsia", "cyan", "azure", "lavender", "silver"]
    private static let abbreviations = ["ADP", "AGP", "AI", "API", "ASCII", "CLI", "COM", "CSS", "DNS", "EXE", "FTP", "GB", "HDD", "HEX",
        "HTTP", "IB", "IP", "JBOD", "JSON", "OCR", "PCI", "PNG", "RAM", "RSS", "SAS", "SCSI", "SDD", "SMS", "SMTP", "SQL", "SSD", "SSL",
        "TCP", "THX", "TLS", "UDP", "USB", "UTF8", "VGA", "XML", "XSS"]
    private static let hackerAdjectives = ["auxiliary", "primary", "back-end", "digital", "open-source", "virtual", "cross-platform",
        "redundant", "online", "haptic", "multi-byte", "bluetooth", "wireless", "1080p", "neural", "optical", "solid state", "mobile"]
    private static let hackerNouns = ["driver", "protocol", "bandwidth", "panel", "microchip", "program", "port", "card", "array",
        "interface", "system", "sensor", "firewall", "hard drive", "pixel", "alarm", "feed", "monitor", "application", "transmitter",
        "bus", "circuit", "capacitor", "matrix"]
    private static let hackerVerbs = ["back up", "bypass", "hack", "override", "compress", "copy", "navigate", "index", "connect",
        "generate", "quantify", "calculate", "synthesize", "input", "transmit", "program", "reboot", "parse"]
    private static let hackerIngVerbs = ["backing up", "bypassing", "hacking", "overriding", "compressing", "copying", "navigating",
        "indexing", "connecting", "generating", "quantifying", "calculating", "synthesizing", "transmitting", "programming", "parsing"]
    private static let companySuffixes = ["Inc", "and Sons", "LLC", "Group"]
    private static let buzzAdjectives = ["clicks-and-mortar", "value-added", "vertical", "proactive", "robust", "revolutionary",
        "scalable", "leading-edge", "innovative", "intuitive", "strategic", "e-business", "mission-critical", "sticky", "one-to-one",
        "24/7", "end-to-end", "global", "B2B", "B2C", "granular", "frictionless", "virtual", "viral", "dynamic", "best-of-breed",
        "killer", "magnetic", "bleeding-edge", "web-enabled", "interactive", "dot-com", "sexy", "back-end", "real-time", "efficient"]
    private static let buzzVerbs = ["implement", "utilize", "integrate", "streamline", "optimize", "evolve", "transform", "embrace",
        "enable", "orchestrate", "leverage", "reinvent", "aggregate", "architect", "enhance", "incentivize", "morph", "empower",
        "envisioneer", "monetize", "harness", "facilitate", "seize", "disintermediate", "synergize", "strategize", "deploy", "brand",
        "grow", "target", "syndicate", "synthesize", "deliver", "mesh", "incubate", "engage", "maximize", "benchmark", "expedite"]
    private static let buzzNouns = ["synergies", "paradigms", "markets", "partnerships", "infrastructures", "platforms", "initiatives",
        "channels", "eyeballs", "communities", "ROI", "solutions", "action-items", "portals", "niches", "technologies", "content",
        "supply-chains", "convergence", "relationships", "architectures", "interfaces", "e-markets", "e-commerce", "systems",
        "bandwidth", "models", "mindshare", "deliverables", "users", "schemas", "networks", "applications", "metrics", "functionalities"]
    private static let catchAdjectives = ["Adaptive", "Advanced", "Ameliorated", "Assimilated", "Automated", "Balanced",
        "Business-focused", "Centralized", "Cloned", "Compatible", "Configurable", "Cross-group", "Customer-focused", "Customizable",
        "Decentralized", "De-engineered", "Devolved", "Digitized", "Distributed", "Diverse", "Enhanced", "Ergonomic", "Exclusive",
        "Expanded", "Extended", "Face to face", "Focused", "Front-line", "Fully-configurable", "Function-based", "Fundamental",
        "Future-proofed", "Grass-roots", "Horizontal", "Implemented", "Innovative", "Integrated", "Intuitive", "Inverse", "Managed",
        "Mandatory", "Monitored", "Multi-channelled", "Multi-layered", "Networked", "Object-based", "Open-architected", "Optimized",
        "Organic", "Organized", "Persevering", "Persistent", "Polarised", "Pre-emptive", "Proactive", "Profit-focused", "Profound",
        "Programmable", "Progressive", "Public-key", "Quality-focused", "Reactive", "Realigned", "Re-contextualized", "Reduced",
        "Robust", "Seamless", "Secured", "Self-enabling", "Sharable", "Stand-alone", "Streamlined", "Switchable", "Synchronised",
        "Synergistic", "Total", "Triple-buffered", "Universal", "Upgradable", "User-centric", "User-friendly", "Versatile", "Virtual",
        "Visionary"]
    private static let catchDescriptors = ["24 hour", "24/7", "3rd generation", "4th generation", "5th generation", "6th generation",
        "actuating", "analyzing", "asymmetric", "asynchronous", "attitude-oriented", "background", "bandwidth-monitored", "bi-directional",
        "bifurcated", "bottom-line", "clear-thinking", "client-driven", "client-server", "coherent", "cohesive", "composite",
        "context-sensitive", "contextually-based", "content-based", "dedicated", "demand-driven", "didactic", "directional", "discrete",
        "disintermediate", "dynamic", "eco-centric", "empowering", "encompassing", "even-keeled", "executive", "explicit", "exuding",
        "fault-tolerant", "foreground", "fresh-thinking", "full-range", "global", "grid-enabled", "heuristic", "high-level", "holistic",
        "homogeneous", "human-resource", "hybrid", "impactful", "incremental", "intangible", "interactive", "intermediate", "leading edge",
        "local", "logistical", "maximized", "methodical", "mission-critical", "mobile", "modular", "motivating", "multimedia",
        "multi-state", "multi-tasking", "national", "needs-based", "neutral", "next generation", "non-volatile", "object-oriented",
        "optimal", "optimizing", "radical", "real-time", "reciprocal", "regional", "responsive", "scalable", "secondary",
        "solution-oriented", "stable", "static", "systematic", "systemic", "system-worthy", "tangible", "tertiary", "transitional",
        "uniform", "upward-trending", "user-facing", "value-added", "web-enabled", "well-modulated", "zero administration",
        "zero defect", "zero tolerance"]
    private static let catchNouns = ["ability", "access", "adapter", "algorithm", "alliance", "analyzer", "application", "approach",
        "architecture", "archive", "artificial intelligence", "array", "attitude", "benchmark", "budgetary management", "capability",
        "capacity", "challenge", "circuit", "collaboration", "complexity", "concept", "conglomeration", "contingency", "core", "customer loyalty",
        "database", "data-warehouse", "definition", "emulation", "encoding", "encryption", "extranet", "firmware", "flexibility",
        "focus group", "forecast", "frame", "framework", "function", "functionalities", "Graphic Interface", "groupware",
        "Graphical User Interface", "hardware", "help-desk", "hierarchy", "hub", "implementation", "info-mediaries", "infrastructure",
        "initiative", "installation", "instruction set", "interface", "internet solution", "intranet", "knowledge user", "knowledge base",
        "local area network", "leverage", "matrices", "matrix", "methodology", "middleware", "migration", "model", "moderator",
        "monitoring", "moratorium", "neural-net", "open architecture", "open system", "orchestration", "paradigm", "parallelism",
        "policy", "portal", "pricing structure", "process improvement", "product", "productivity", "project", "projection", "protocol",
        "secured line", "service-desk", "software", "solution", "standardization", "strategy", "structure", "success", "superstructure",
        "support", "synergy", "system engine", "task-force", "throughput", "time-frame", "toolset", "utilisation", "website", "workforce"]
    private static let dbColumns = ["id", "title", "name", "email", "phone", "token", "group", "category", "password", "comment",
        "avatar", "status", "createdAt", "updatedAt"]
    private static let dbTypes = ["int", "varchar", "text", "date", "datetime", "tinyint", "time", "timestamp", "smallint",
        "mediumint", "bigint", "decimal", "float", "double", "real", "bit", "boolean", "serial", "blob", "binary", "enum", "set",
        "geometry", "point"]
    private static let dbCollations = ["utf8_unicode_ci", "utf8_general_ci", "utf8_bin", "ascii_bin", "ascii_general_ci",
        "cp1250_bin", "cp1250_general_ci"]
    private static let dbEngines = ["InnoDB", "MyISAM", "MEMORY", "CSV", "BLACKHOLE", "ARCHIVE"]
    private static let weekdays = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
    private static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October",
        "November", "December"]
    private static let domainSuffixes = ["com", "net", "org", "info", "biz", "name", "io"]
    private static let freeEmail = ["gmail.com", "yahoo.com", "hotmail.com"]
    private static let mimeTypes: [(String, String)] = [("application/json", "json"), ("application/pdf", "pdf"),
        ("application/xml", "xml"), ("application/zip", "zip"), ("application/gzip", "gz"), ("application/octet-stream", "bin"),
        ("application/javascript", "js"), ("application/msword", "doc"), ("application/vnd.ms-excel", "xls"),
        ("audio/mpeg", "mp3"), ("audio/wav", "wav"), ("audio/ogg", "oga"), ("image/png", "png"), ("image/jpeg", "jpeg"),
        ("image/gif", "gif"), ("image/svg+xml", "svg"), ("image/webp", "webp"), ("text/plain", "txt"), ("text/html", "html"),
        ("text/css", "css"), ("text/csv", "csv"), ("video/mp4", "mp4"), ("video/mpeg", "mpeg"), ("video/webm", "webm")]
    private static let commonFiles: [(String, String)] = [("application/pdf", "pdf"), ("audio/mpeg", "mpeg"), ("audio/wav", "wav"),
        ("image/png", "png"), ("image/jpeg", "jpeg"), ("image/gif", "gif"), ("video/mp4", "mp4"), ("video/mpeg", "mpg"),
        ("text/html", "html")]
    private static let directories = ["/usr/bin", "/usr/local/bin", "/usr/share", "/usr/lib", "/etc", "/etc/ssh", "/var/log",
        "/var/tmp", "/var/mail", "/var/spool", "/opt/bin", "/opt/share", "/home/user", "/home/user/dir", "/private", "/tmp",
        "/Users", "/Library", "/Applications", "/System", "/boot", "/dev", "/media", "/mnt", "/srv", "/sys"]
    private static let products = ["Chair", "Car", "Computer", "Keyboard", "Mouse", "Bike", "Ball", "Gloves", "Pants", "Shirt",
        "Table", "Shoes", "Hat", "Towels", "Soap", "Tuna", "Chicken", "Fish", "Cheese", "Bacon", "Pizza", "Salad", "Sausages", "Chips"]
    private static let productAdjectives = ["Small", "Ergonomic", "Rustic", "Intelligent", "Gorgeous", "Incredible", "Fantastic",
        "Practical", "Sleek", "Awesome", "Generic", "Handcrafted", "Handmade", "Licensed", "Refined", "Unbranded", "Tasty",
        "Electronic", "Modern", "Elegant", "Recycled", "Luxurious", "Bespoke", "Oriental"]
    private static let productMaterials = ["Steel", "Bronze", "Wooden", "Concrete", "Plastic", "Cotton", "Granite", "Rubber", "Metal",
        "Soft", "Fresh", "Frozen"]
    private static let departments = ["Books", "Movies", "Music", "Games", "Electronics", "Computers", "Home", "Garden", "Tools",
        "Grocery", "Health", "Beauty", "Toys", "Kids", "Baby", "Clothing", "Shoes", "Jewelery", "Sports", "Outdoors", "Automotive",
        "Industrial"]
    private static let accountNames = ["Checking", "Savings", "Money Market", "Investment", "Home Loan", "Credit Card", "Auto Loan",
        "Personal Loan"]
    private static let transactionTypes = ["deposit", "withdrawal", "payment", "invoice"]
    private static let currencies: [(String, String, String)] = [("EUR", "Euro", "€"), ("USD", "US Dollar", "$"),
        ("GBP", "Pound Sterling", "£"), ("JPY", "Yen", "¥"), ("CHF", "Swiss Franc", "CHF"), ("CAD", "Canadian Dollar", "$"),
        ("AUD", "Australian Dollar", "$"), ("CNY", "Yuan Renminbi", "¥"), ("INR", "Indian Rupee", "₹"), ("MXN", "Mexican Peso", "$"),
        ("BRL", "Brazilian Real", "R$"), ("SEK", "Swedish Krona", "kr"), ("NOK", "Norwegian Krone", "kr"),
        ("DKK", "Danish Krone", "kr"), ("PLN", "Zloty", "zł"), ("KRW", "Won", "₩"), ("TRY", "Turkish Lira", "₺"),
        ("RUB", "Russian Ruble", "₽")]
    private static let loremWords = ["lorem", "ipsum", "dolor", "sit", "amet", "consectetur", "adipiscing", "elit", "sed", "do",
        "eiusmod", "tempor", "incididunt", "ut", "labore", "et", "dolore", "magna", "aliqua", "enim", "ad", "minim", "veniam", "quis",
        "nostrud", "exercitation", "ullamco", "laboris", "nisi", "aliquip", "ex", "ea", "commodo", "consequat", "duis", "aute", "irure",
        "in", "reprehenderit", "voluptate", "velit", "esse", "cillum", "fugiat", "nulla", "pariatur", "excepteur", "sint", "occaecat",
        "cupidatat", "non", "proident", "sunt", "culpa", "qui", "officia", "deserunt", "mollit", "anim", "id", "est", "laborum"]
    private static let userAgents = [
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/%d.0 Safari/605.1.15",
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/%d.0.0.0 Safari/537.36",
        "Mozilla/5.0 (X11; Linux x86_64; rv:%d.0) Gecko/20100101 Firefox/%d.0",
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/%d.0 Mobile/15E148 Safari/604.1",
    ]
    private static let imageCategories = ["randomAbstractImage": "abstract", "randomAnimalsImage": "animals",
        "randomBusinessImage": "business", "randomCatsImage": "cats", "randomCityImage": "city", "randomFoodImage": "food",
        "randomNightlifeImage": "nightlife", "randomFashionImage": "fashion", "randomPeopleImage": "people",
        "randomNatureImage": "nature", "randomSportsImage": "sports", "randomTransportImage": "transport"]
    private static let alphanumeric = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"

    // MARK: generators

    private static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }
    private static func date(_ r: R, from: TimeInterval, to: TimeInterval) -> Date {
        Date(timeIntervalSinceNow: from + r.double() * (to - from))
    }
    private static func firstName(_ r: R) -> String { r.pick(firstNames) }
    private static func lastName(_ r: R) -> String { r.pick(lastNames) }
    private static func domainWord(_ r: R) -> String {
        r.bool() ? "\(r.pick(hackerAdjectives))-\(r.pick(hackerNouns))".replacingOccurrences(of: " ", with: "-").lowercased()
            : lastName(r).lowercased()
    }
    private static func domainName(_ r: R) -> String { "\(domainWord(r)).\(r.pick(domainSuffixes))" }
    private static func userName(_ r: R) -> String {
        let f = firstName(r), l = lastName(r)
        switch r.int(0...2) {
        case 0: return "\(f).\(l)\(r.int(1...99))"
        case 1: return "\(f)_\(l)"
        default: return "\(f)\(r.int(1...99))"
        }
    }
    private static func emailLocal(_ r: R) -> String {
        let f = firstName(r), l = lastName(r)
        return r.bool() ? "\(f).\(l)\(r.int(1...99))" : "\(f)_\(l)"
    }
    private static func loremSentence(_ r: R) -> String {
        let words = (0..<r.int(3...10)).map { _ in r.pick(loremWords) }.joined(separator: " ")
        return words.prefix(1).uppercased() + words.dropFirst() + "."
    }
    private static func loremSentences(_ r: R, _ n: Int, _ sep: String = " ") -> String {
        (0..<n).map { _ in loremSentence(r) }.joined(separator: sep)
    }
    private static func streetName(_ r: R) -> String { "\(r.bool() ? firstName(r) : lastName(r)) \(r.pick(streetSuffixes))" }
    private static func city(_ r: R) -> String {
        switch r.int(0...2) {
        case 0: return "\(r.pick(cityPrefixes)) \(firstName(r))"
        case 1: return "\(lastName(r))\(r.pick(citySuffixes))"
        default: return "\(r.pick(cityPrefixes)) \(lastName(r))\(r.pick(citySuffixes))"
        }
    }
    private static func iban(_ r: R) -> String {
        // German layout (22 characters) with a valid ISO 7064 mod-97 check.
        let bban = r.digits(18)
        let moved = bban + "1314" + "00"     // "DE" → D=13, E=14, then "00"
        var rem = 0
        for c in moved { rem = (rem * 10 + Int(String(c))!) % 97 }
        return "DE" + String(format: "%02d", 98 - rem) + bban
    }
    private static func base58(_ r: R, _ n: Int) -> String {
        r.chars(n, from: "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")
    }
    private static func hex(_ r: R, _ n: Int) -> String { r.chars(n, from: "0123456789abcdef") }

    private static let functions: [String: @Sendable (TemplateRandom) -> String] = {
        var f: [String: @Sendable (R) -> String] = [:]
        f["guid"] = { $0.uuid() }
        f["randomUUID"] = { $0.uuid() }
        f["timestamp"] = { r in String(Int64(date(r, from: -20 * 365 * 86400, to: 20 * 365 * 86400).timeIntervalSince1970 * 1000)) }
        f["isoTimestamp"] = { r in iso(date(r, from: -20 * 365 * 86400, to: 20 * 365 * 86400)) }
        f["randomAlphaNumeric"] = { r in r.chars(1, from: "abcdefghijklmnopqrstuvwxyz0123456789") }
        f["randomBoolean"] = { r in r.bool() ? "true" : "false" }
        f["randomInt"] = { r in String(r.int(0...9_007_199_254_740_991)) }
        f["randomColor"] = { r in r.pick(colors) }
        f["randomHexColor"] = { r in "#" + hex(r, 6) }
        f["randomAbbreviation"] = { r in r.pick(abbreviations) }
        f["randomIP"] = { r in (0..<4).map { _ in String(r.int(0...255)) }.joined(separator: ".") }
        f["randomIPV6"] = { r in (0..<8).map { _ in hex(r, 4) }.joined(separator: ":") }
        f["randomMACAddress"] = { r in (0..<6).map { _ in hex(r, 2) }.joined(separator: ":") }
        f["randomPassword"] = { r in r.chars(15, from: alphanumeric) }
        f["randomLocale"] = { r in r.pick(countries).1 }
        f["randomUserAgent"] = { r in let v = r.int(100...140); return String(format: r.pick(userAgents), v, v) }
        f["randomProtocol"] = { r in r.bool() ? "https" : "http" }
        f["randomSemver"] = { r in "\(r.int(0...9)).\(r.int(0...20)).\(r.int(0...30))" }
        f["randomFirstName"] = { firstName($0) }
        f["randomLastName"] = { lastName($0) }
        f["randomFullName"] = { r in "\(firstName(r)) \(lastName(r))" }
        f["randomNamePrefix"] = { r in r.pick(prefixes) }
        f["randomNameSuffix"] = { r in r.pick(suffixes) }
        f["randomJobArea"] = { r in r.pick(jobAreas) }
        f["randomJobDescriptor"] = { r in r.pick(jobDescriptors) }
        f["randomJobType"] = { r in r.pick(jobTypes) }
        f["randomJobTitle"] = { r in "\(r.pick(jobDescriptors)) \(r.pick(jobAreas)) \(r.pick(jobTypes))" }
        f["randomPhoneNumber"] = { r in r.pattern(r.pick(["(###) ###-####", "###-###-####", "###.###.####", "1-###-###-####"])) }
        f["randomPhoneNumberExt"] = { r in r.pattern(r.pick(["###-###-#### x###", "(###) ###-#### x####", "1-###-###-#### x#####"])) }
        f["randomCity"] = { city($0) }
        f["randomStreetName"] = { streetName($0) }
        f["randomStreetAddress"] = { r in "\(r.int(1...9999)) \(streetName(r))" }
        f["randomCountry"] = { r in r.pick(countries).0 }
        f["randomCountryCode"] = { r in r.pick(countries).1 }
        f["randomLatitude"] = { r in String(format: "%.4f", -90 + r.double() * 180) }
        f["randomLongitude"] = { r in String(format: "%.4f", -180 + r.double() * 360) }
        f["randomAvatarImage"] = { r in "https://avatars.githubusercontent.com/u/\(r.int(1...99_999_999))" }
        f["randomImageUrl"] = { r in "https://picsum.photos/seed/\(r.chars(10, from: alphanumeric))/640/480" }
        for (name, category) in imageCategories {
            f[name] = { r in "https://loremflickr.com/640/480/\(category)?lock=\(r.int(1...9_999_999_999))" }
        }
        f["randomImageDataUri"] = { r in
            let color = "#" + hex(r, 6)
            let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" version=\"1.1\" baseProfile=\"full\" width=\"640\" height=\"480\">"
                + "<rect width=\"100%\" height=\"100%\" fill=\"\(color)\"/><text x=\"320\" y=\"240\" font-size=\"20\" "
                + "alignment-baseline=\"middle\" text-anchor=\"middle\" fill=\"white\">640x480</text></svg>"
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            return "data:image/svg+xml;charset=UTF-8," + (svg.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }
        f["randomBankAccount"] = { r in r.digits(8) }
        f["randomBankAccountName"] = { r in r.pick(accountNames) + " Account" }
        f["randomCreditCardMask"] = { r in
            let card = r.pick(["4###-####-####-####", "5###-####-####-####", "6011-####-####-####", "3###-######-#####"])
            let s = Array(r.pattern(card))
            return String(s.enumerated().map { i, c in (i >= 4 && i < s.count - 2) ? "*" : c })
        }
        f["randomBankAccountBic"] = { r in
            r.chars(4, from: "ABCDEFGHIJKLMNOPQRSTUVWXYZ") + r.pick(countries).1 + r.chars(2, from: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
                + (r.bool() ? r.chars(3, from: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789") : "")
        }
        f["randomBankAccountIban"] = { iban($0) }
        f["randomTransactionType"] = { r in r.pick(transactionTypes) }
        f["randomCurrencyCode"] = { r in r.pick(currencies).0 }
        f["randomCurrencyName"] = { r in r.pick(currencies).1 }
        f["randomCurrencySymbol"] = { r in r.pick(currencies).2 }
        f["randomBitcoin"] = { r in (r.bool() ? "1" : "3") + base58(r, r.int(25...33)) }
        let companyName: @Sendable (R) -> String = { r in
            switch r.int(0...2) {
            case 0: return "\(lastName(r)) \(r.pick(companySuffixes))"
            case 1: return "\(lastName(r)) - \(lastName(r))"
            default: return "\(lastName(r)), \(lastName(r)) and \(lastName(r))"
            }
        }
        f["randomCompanyName"] = companyName
        f["randomCompanySuffix"] = companyName     // same value as companyName
        f["randomBs"] = { r in "\(r.pick(buzzVerbs)) \(r.pick(buzzAdjectives)) \(r.pick(buzzNouns))" }
        f["randomBsAdjective"] = { r in r.pick(buzzAdjectives) }
        f["randomBsBuzz"] = { r in r.pick(buzzVerbs) }
        f["randomBsNoun"] = { r in r.pick(buzzNouns) }
        f["randomCatchPhrase"] = { r in "\(r.pick(catchAdjectives)) \(r.pick(catchDescriptors)) \(r.pick(catchNouns))" }
        f["randomCatchPhraseAdjective"] = { r in r.pick(catchAdjectives) }
        f["randomCatchPhraseDescriptor"] = { r in r.pick(catchDescriptors) }
        f["randomCatchPhraseNoun"] = { r in r.pick(catchNouns) }
        f["randomDatabaseColumn"] = { r in r.pick(dbColumns) }
        f["randomDatabaseType"] = { r in r.pick(dbTypes) }
        f["randomDatabaseCollation"] = { r in r.pick(dbCollations) }
        f["randomDatabaseEngine"] = { r in r.pick(dbEngines) }
        f["randomDateFuture"] = { r in iso(date(r, from: 1, to: 365 * 86400)) }
        f["randomDatePast"] = { r in iso(date(r, from: -365 * 86400, to: -1)) }
        f["randomDateRecent"] = { r in iso(date(r, from: -86400, to: -1)) }
        f["randomWeekday"] = { r in r.pick(weekdays) }
        f["randomMonth"] = { r in r.pick(months) }
        f["randomDomainName"] = { domainName($0) }
        f["randomDomainSuffix"] = { r in r.pick(domainSuffixes) }
        f["randomDomainWord"] = { domainWord($0) }
        f["randomEmail"] = { r in "\(emailLocal(r))@\(r.pick(freeEmail))" }
        f["randomExampleEmail"] = { r in "\(emailLocal(r))@example.\(r.pick(["com", "net", "org"]))" }
        f["randomUserName"] = { userName($0) }
        f["randomUrl"] = { r in "https://\(domainName(r))/" }
        let fileStem: @Sendable (R) -> String = { r in (0..<r.int(1...3)).map { _ in r.pick(loremWords) }.joined(separator: "_") }
        f["randomFileName"] = { r in "\(fileStem(r)).\(r.pick(mimeTypes).1)" }
        f["randomFileType"] = { r in String(r.pick(mimeTypes).0.prefix { $0 != "/" }) }
        f["randomFileExt"] = { r in r.pick(mimeTypes).1 }
        f["randomCommonFileName"] = { r in "\(fileStem(r)).\(r.pick(commonFiles).1)" }
        f["randomCommonFileType"] = { r in String(r.pick(commonFiles).0.prefix { $0 != "/" }) }
        f["randomCommonFileExt"] = { r in r.pick(commonFiles).1 }
        f["randomFilePath"] = { r in "\(r.pick(directories))/\(fileStem(r)).\(r.pick(mimeTypes).1)" }
        f["randomDirectoryPath"] = { r in r.pick(directories) }
        f["randomMimeType"] = { r in r.pick(mimeTypes).0 }
        f["randomPrice"] = { r in String(format: "%.2f", Double(r.int(100...100_000)) / 100) }
        f["randomProduct"] = { r in r.pick(products) }
        f["randomProductAdjective"] = { r in r.pick(productAdjectives) }
        f["randomProductMaterial"] = { r in r.pick(productMaterials) }
        f["randomProductName"] = { r in "\(r.pick(productAdjectives)) \(r.pick(productMaterials)) \(r.pick(products))" }
        f["randomDepartment"] = { r in r.pick(departments) }
        f["randomNoun"] = { r in r.pick(hackerNouns) }
        f["randomVerb"] = { r in r.pick(hackerVerbs) }
        f["randomIngverb"] = { r in r.pick(hackerIngVerbs) }
        f["randomAdjective"] = { r in r.pick(hackerAdjectives) }
        f["randomWord"] = { r in r.pick(hackerNouns) }
        f["randomWords"] = { r in (0..<3).map { _ in r.pick(loremWords) }.joined(separator: " ") }
        f["randomPhrase"] = { r in
            switch r.int(0...2) {
            case 0: return "If we \(r.pick(hackerVerbs)) the \(r.pick(hackerNouns)), we can get to the \(r.pick(hackerAdjectives)) \(r.pick(hackerNouns)) through the \(r.pick(hackerAdjectives)) \(r.pick(hackerNouns))!"
            case 1: return "Try to \(r.pick(hackerVerbs)) the \(r.pick(abbreviations)) \(r.pick(hackerNouns)), maybe it will \(r.pick(hackerVerbs)) the \(r.pick(hackerAdjectives)) \(r.pick(hackerNouns))!"
            default: return "The \(r.pick(abbreviations)) \(r.pick(hackerNouns)) is down, \(r.pick(hackerVerbs)) the \(r.pick(hackerAdjectives)) \(r.pick(hackerNouns)) so we can \(r.pick(hackerVerbs)) the \(r.pick(abbreviations)) \(r.pick(hackerNouns))!"
            }
        }
        f["randomLoremWord"] = { r in r.pick(loremWords) }
        f["randomLoremWords"] = { r in (0..<3).map { _ in r.pick(loremWords) }.joined(separator: " ") }
        f["randomLoremSentence"] = { loremSentence($0) }
        f["randomLoremSentences"] = { r in loremSentences(r, r.int(2...6)) }
        f["randomLoremParagraph"] = { r in loremSentences(r, r.int(3...6)) }
        f["randomLoremParagraphs"] = { r in (0..<3).map { _ in loremSentences(r, r.int(3...6)) }.joined(separator: "\n") }
        f["randomLoremText"] = { r in loremSentences(r, r.int(1...4)) }
        f["randomLoremSlug"] = { r in (0..<3).map { _ in r.pick(loremWords) }.joined(separator: "-") }
        f["randomLoremLines"] = { r in loremSentences(r, r.int(1...5), "\n") }
        return f
    }()
}
