import Foundation

@main struct SystemUpdatesSmoke {
    static func main() throws {
        let fixture = """
        {"schema":1,"aptSupported":true,"aptMetadataPresent":true,"aptUpdateStamp":null,"upgradableCount":1,"packages":[{"name":"cloudflare-warp","installed":"2026.9.3927.0","candidate":"2026.10.2792.1"}],"services":[{"id":"warp","unit":"warp-svc.service","state":"active","package":"cloudflare-warp","installed":"2026.9.3927.0","candidate":"2026.10.2792.1","updateState":"available"},{"id":"adguard","unit":"AdGuardHome.service","state":"active","package":null,"installed":null,"candidate":null,"updateState":"unknown"}]}
        """
        let result = try SystemUpdateSnapshot.decode(Data(fixture.utf8))
        precondition(result.services.count == 2 && result.services[0].title == "Cloudflare WARP")
        precondition(result.services[1].installed == nil && result.services[1].candidate == nil)
        precondition(result.upgradableCount == 1 && result.packages[0].name == "cloudflare-warp")
        for invalid in [fixture.replacingOccurrences(of: "warp-svc.service", with: "private.service"),
                        fixture.replacingOccurrences(of: "\"aptMetadataPresent\":true", with: "\"aptMetadataPresent\":false"),
                        fixture.replacingOccurrences(of: "\"id\":\"warp\"", with: "\"id\":\"unknown\"")] {
            do { _ = try SystemUpdateSnapshot.decode(Data(invalid.utf8)); fatalError("Invalid snapshot accepted") }
            catch { }
        }
        let noCache = """
        {"schema":1,"aptSupported":true,"aptMetadataPresent":false,"aptUpdateStamp":null,"upgradableCount":null,"packages":[],"services":[]}
        """
        let empty = try SystemUpdateSnapshot.decode(Data(noCache.utf8))
        precondition(empty.upgradableCount == nil)
        print("PASS: system service allowlist, APT cache semantics and invalid data rejection")
    }
}
