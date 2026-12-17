"""Builds a temporary Vola profile for one website picture: settings, a copy of the demo collections, invented stored
responses and a GraphQL schema. Usage: make_profile.py <scene> <out folder>, with GLASS=1 in the environment for
Liquid Glass on. Scenes: hero, collections, environments, envvars (the base environment with five variables, one of
them secret), graphql, assistant, tabs, quick. Used by shots.sh. Nothing here touches the person's own data."""
import base64, datetime, hashlib, json, os, shutil, sys

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scene, out = sys.argv[1], sys.argv[2]
shutil.rmtree(out, ignore_errors=True)
profile, data = os.path.join(out, "profile"), os.path.join(out, "data")
os.makedirs(os.path.join(profile, "responses")); os.makedirs(os.path.join(profile, "graphql-schemas")); os.makedirs(data)
for f in os.listdir(os.path.join(REPO, "demo")):
    if f.endswith(".yaml"): shutil.copy(os.path.join(REPO, "demo", f), data)

if scene == "envvars":
    w = os.path.join(data, "weather.yaml"); t = open(w).read()
    old = "environments:\n  data:\n    base_url: https://api.open-meteo.com\n"
    assert old in t
    open(w, "w").write(t.replace(old, "environments:\n  data:\n    base_url: https://api.open-meteo.com\n    api_key: demo-key-not-a-real-one\n    units: metric\n    timezone: auto\n    forecast_days: 7\n  confidentialKeys:\n  - api_key\n"))

REF = datetime.datetime(2001, 1, 1, tzinfo=datetime.timezone.utc)
def stamp(h, m):
    local = datetime.datetime(2026, 12, 11, h, m, 0).astimezone()
    return (local - REF).total_seconds()

def stored(req_id, url, body, ms, when, env=None, method="GET", ctype="application/json; charset=utf-8", extra=()):
    raw = body if isinstance(body, bytes) else json.dumps(body, ensure_ascii=False, separators=(",", ":")).encode()
    headers = [("Content-Type", ctype), ("Content-Length", str(len(raw))), ("Date", "Fri, 11 Dec 2026 09:%02d:00 GMT" % when[1])] + list(extra)
    r = {"id": "res_site" + req_id[-4:], "requestID": req_id, "date": stamp(*when), "url": url, "method": method,
         "statusCode": 200, "statusMessage": "OK", "httpVersion": "HTTP/2",
         "headers": [{"name": n, "value": v} for n, v in headers], "body": base64.b64encode(raw).decode(),
         "elapsedMs": ms, "bytesRead": len(raw), "timeline": [], "environmentName": env}
    if env is None: del r["environmentName"]
    with open(os.path.join(profile, "responses", req_id + ".json"), "w") as fh: json.dump(r, fh)

# Invented values in the shape of each public API's answer.
city = {"Barcelona": (41.39, 2.17, "Europe/Madrid", "GMT+1", 3600, 12.0), "Tokyo": (35.68, 139.69, "Asia/Tokyo", "GMT+9", 32400, 40.0)}
def current(name):
    lat, lon, tz, abbr, off, elev = city[name]
    return {"latitude": lat, "longitude": lon, "generationtime_ms": 0.0412, "utc_offset_seconds": off, "timezone": tz,
            "timezone_abbreviation": abbr, "elevation": elev,
            "current_units": {"time": "iso8601", "interval": "seconds", "temperature_2m": "°C", "wind_speed_10m": "km/h", "relative_humidity_2m": "%"},
            "current": {"time": "2026-12-11T10:15", "interval": 900, "temperature_2m": 13.4, "wind_speed_10m": 9.2, "relative_humidity_2m": 68}}
def forecast(name):
    lat, lon, tz, abbr, off, elev = city[name]
    days = ["2026-12-%02d" % d for d in range(11, 18)]
    return {"latitude": lat, "longitude": lon, "generationtime_ms": 0.0538, "utc_offset_seconds": off, "timezone": tz,
            "timezone_abbreviation": abbr, "elevation": elev,
            "daily_units": {"time": "iso8601", "temperature_2m_max": "°C", "temperature_2m_min": "°C", "precipitation_sum": "mm"},
            "daily": {"time": days, "temperature_2m_max": [12.1, 11.4, 13.0, 14.2, 12.8, 10.9, 11.7],
                      "temperature_2m_min": [5.3, 4.8, 6.1, 7.0, 6.4, 3.9, 4.5], "precipitation_sum": [0.0, 1.2, 0.0, 0.0, 3.4, 0.6, 0.0]}}
slideshow = {"slideshow": {"author": "Sample Author", "date": "date of publication", "title": "Sample Slide Show",
             "slides": [{"title": "Getting started", "type": "all"},
                        {"title": "Overview", "type": "all", "items": ["Why <em>samples</em> help", "Who <em>reads</em> them"]}]}}
eu = [("AD", "Andorra", "Andorra la Vella", "🇦🇩", "EUR", ["Catalan"]), ("AT", "Austria", "Vienna", "🇦🇹", "EUR", ["German"]),
      ("BE", "Belgium", "Brussels", "🇧🇪", "EUR", ["Dutch", "French", "German"]), ("CH", "Switzerland", "Bern", "🇨🇭", "CHF", ["German", "French", "Italian"]),
      ("DK", "Denmark", "Copenhagen", "🇩🇰", "DKK", ["Danish"]), ("ES", "Spain", "Madrid", "🇪🇸", "EUR", ["Spanish", "Basque", "Catalan", "Galician", "Occitan"]),
      ("FI", "Finland", "Helsinki", "🇫🇮", "EUR", ["Finnish", "Swedish"]), ("FR", "France", "Paris", "🇫🇷", "EUR", ["French"])]
continent = {"data": {"continent": {"name": "Europe", "countries": [
    {"code": c, "name": n, "capital": cap, "emoji": e, "currency": cur, "languages": [{"name": l} for l in langs]} for c, n, cap, e, cur, langs in eu]}}}

# GraphQL schema of the Countries API, as an introspection answer.
def ref(t):
    if t.endswith("!"): return {"kind": "NON_NULL", "name": None, "ofType": ref(t[:-1])}
    if t.startswith("["): return {"kind": "LIST", "name": None, "ofType": ref(t[1:-1])}
    kind = "SCALAR" if t in ("ID", "String", "Boolean", "Int", "Float") else ("INPUT_OBJECT" if t.endswith("Input") else "OBJECT")
    return {"kind": kind, "name": t, "ofType": None}
def args(spec): return [{"name": n, "description": None, "type": ref(t), "defaultValue": d} for n, t, d in spec]
def obj(name, fields):
    return {"kind": "OBJECT", "name": name, "description": None, "interfaces": [], "enumValues": None, "inputFields": None, "possibleTypes": None,
            "fields": [{"name": n, "description": None, "args": args(a), "type": ref(t), "isDeprecated": False, "deprecationReason": None} for n, t, a in fields]}
def inp(name, fields):
    return {"kind": "INPUT_OBJECT", "name": name, "description": None, "fields": None, "interfaces": None, "enumValues": None, "possibleTypes": None,
            "inputFields": args([(n, t, None) for n, t in fields])}
S = "StringQueryOperatorInput"
types = [
    obj("Query", [("continent", "Continent", [("code", "ID!", None)]), ("continents", "[Continent!]!", [("filter", "ContinentFilterInput", "{}")]),
                  ("countries", "[Country!]!", [("filter", "CountryFilterInput", "{}")]), ("country", "Country", [("code", "ID!", None)]),
                  ("language", "Language", [("code", "ID!", None)]), ("languages", "[Language!]!", [("filter", "LanguageFilterInput", "{}")])]),
    obj("Continent", [("code", "ID!", []), ("countries", "[Country!]!", []), ("name", "String!", [])]),
    obj("Country", [("awsRegion", "String!", []), ("capital", "String", []), ("code", "ID!", []), ("continent", "Continent!", []),
                    ("currencies", "[String!]!", []), ("currency", "String", []), ("emoji", "String!", []), ("emojiU", "String!", []),
                    ("languages", "[Language!]!", []), ("name", "String!", [("lang", "String", None)]), ("native", "String!", []),
                    ("phone", "String!", []), ("phones", "[String!]!", []), ("states", "[State!]!", []), ("subdivisions", "[Subdivision!]!", [])]),
    obj("Language", [("code", "ID!", []), ("countries", "[Country!]!", []), ("name", "String!", []), ("native", "String!", []), ("rtl", "Boolean!", [])]),
    obj("State", [("code", "String", []), ("country", "Country!", []), ("name", "String!", [])]),
    obj("Subdivision", [("code", "ID!", []), ("emoji", "String", []), ("name", "String!", [])]),
    inp("ContinentFilterInput", [("code", S)]), inp("CountryFilterInput", [("code", S), ("continent", S), ("currency", S), ("name", S)]),
    inp("LanguageFilterInput", [("code", S)]), inp(S, [("eq", "String"), ("in", "[String!]"), ("ne", "String"), ("nin", "[String!]"), ("regex", "String")]),
] + [{"kind": "SCALAR", "name": s, "description": None, "fields": None, "inputFields": None, "interfaces": None, "enumValues": None, "possibleTypes": None}
     for s in ("ID", "String", "Boolean")]
schema = {"data": {"__schema": {"queryType": {"name": "Query"}, "mutationType": None, "subscriptionType": None, "types": types, "directives": []}}}
key = "wrk_demo0019|{{ _.graphql_url }}"
with open(os.path.join(profile, "graphql-schemas", hashlib.sha256(key.encode()).hexdigest()[:32] + ".json"), "w") as fh: json.dump(schema, fh)

# Responses for every request a picture shows.
om = "https://api.open-meteo.com/v1/forecast"
stored("req_demo0021", om + "?latitude=41.39&longitude=2.17&current=temperature_2m,wind_speed_10m,relative_humidity_2m&timezone=auto",
       current("Barcelona"), 184, (10, 15), env="Barcelona")
fenv = "Tokyo" if scene.startswith("tabs") else "Barcelona"
stored("req_demo0022", om + "?daily=temperature_2m_max,temperature_2m_min,precipitation_sum&timezone=auto",
       forecast(fenv), 203, (10, 21), env=fenv)
stored("req_demo0015", "https://countries.trevorblades.com/", continent, 296, (10, 9), method="POST")
# Quick Request: httpbin's echo of a search with three query parameters and two headers (invented values; the origin is a
# documentation address, the ids are made up).
quick_url = "https://httpbin.org/get?search=swift&page=2&limit=10"
echo = {"args": {"limit": "10", "page": "2", "search": "swift"},
        "headers": {"Accept": "application/json", "Accept-Encoding": "gzip, deflate, br", "Accept-Language": "en",
                    "Host": "httpbin.org", "User-Agent": "vola/1.2.0",
                    "X-Amzn-Trace-Id": "Root=1-675a3c1e-0a1b2c3d4e5f60718293a4b5",
                    "X-Request-Id": "3f6c2a1e-8b4d-4f7a-9c2e-5d1b7a0e4c93"},
        "origin": "203.0.113.7", "url": quick_url}
stored("quick-site1", quick_url, echo, 287, (10, 27),
       extra=(("Server", "gunicorn/19.9.0"), ("Access-Control-Allow-Origin", "*"), ("Access-Control-Allow-Credentials", "true")))

tabs_top = ["i:req_demo0015", "i:req_demo0021", "i:req_demo0001", "i:req_demo0004", "i:req_demo0022", "q:site1"]
active = {"hero": "i:req_demo0021", "tabs": "i:req_demo0022", "quick": "q:site1", "environments": "i:req_demo0021", "envvars": "i:req_demo0021",
          "collections": "i:req_demo0021", "graphql": "i:req_demo0015", "assistant": "i:req_demo0015", "settings": "i:req_demo0021"}[scene.split("-")[0]]
settings = {"dataFolder": data, "openTabs": tabs_top, "activeTab": active, "lastSelectedRequest": active[2:] if active.startswith("i:") else None,
            "activeEnvironment": {"wrk_demo0028": "env_demo0027" if scene.startswith("tabs") else "env_demo0025"},
            "expandedFolders": ["fld_demo0005", "fld_demo0008"], "verticalTabs": scene.startswith("tabs"), "separateSecrets": True, "liquidGlass": os.environ.get("GLASS") == "1"}
settings = {k: v for k, v in settings.items() if v is not None}
with open(os.path.join(profile, "settings.json"), "w") as fh: json.dump(settings, fh, indent=1)
with open(os.path.join(profile, "quick-requests.json"), "w") as fh:
    json.dump({"site1": {"url": "https://httpbin.org/get", "name": "", "meta": {"id": "quick-site1"}, "method": "GET",
                         "parameters": [{"name": "search", "value": "swift"}, {"name": "page", "value": "2"},
                                        {"name": "limit", "value": "10"}, {"name": "debug", "value": "true", "disabled": True}],
                         "headers": [{"name": "Accept", "value": "application/json"},
                                     {"name": "X-Request-Id", "value": "{% uuid 'v4' %}"}]}}, fh)
print(profile)
