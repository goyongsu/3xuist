import Foundation

enum ClientSortKey: String {
    case presence, name, inbounds, traffic, expiry, limits, access
    var initialDescending: Bool { self == .presence || self == .traffic }
}

/// Pure precomputed keys; unknown fields sort last in both directions.
/// Equal keys retain the original online/last-seen/email ordering.
struct ClientSortRecord {
    let email:String
    let presence:Int // 0 online, 1 offline, 2 unknown
    let lastActivity:Double
    let inbound:String?
    let traffic:Double?
    let expiry:Double?
    let ipLimit:Double?
    let hwidLimit:Double?
    let access:Int

    static func expiryValue(_ value:Double?)->Double? {
        guard let value, value.isFinite else{return nil}
        if value>0 {return value}
        if value<0 {return Double.greatestFiniteMagnitude/2}
        return Double.greatestFiniteMagnitude
    }
    static func limitValue(_ value:Double?)->Double? {
        guard let value,value.isFinite,value>=0 else{return nil}
        return value==0 ? Double.greatestFiniteMagnitude:value
    }
    private static func optional<T:Comparable>(_ a:T?,_ b:T?,descending:Bool)->ComparisonResult {
        switch (a,b) {
        case (nil,nil):return .orderedSame
        case (nil,_):return .orderedDescending
        case (_,nil):return .orderedAscending
        case let (a?,b?):
            if a==b {return .orderedSame}
            return (descending ? a>b : a<b) ? .orderedAscending:.orderedDescending
        }
    }
    private static func natural(_ a:String?,_ b:String?,descending:Bool)->ComparisonResult {
        guard let a,let b else{return optional(a,b,descending:descending)}
        let order=a.localizedStandardCompare(b)
        if !descending || order == .orderedSame {return order}
        return order == .orderedAscending ? .orderedDescending:.orderedAscending
    }
    private static func original(_ a:Self,_ b:Self)->Bool {
        if a.presence != b.presence {return a.presence<b.presence}
        if a.lastActivity != b.lastActivity {return a.lastActivity>b.lastActivity}
        return a.email<b.email
    }
    static func less(_ a:Self,_ b:Self,key:ClientSortKey,descending:Bool)->Bool {
        var order:ComparisonResult = .orderedSame
        switch key {
        case .presence:
            if a.presence != b.presence {
                if a.presence==2 {return false}
                if b.presence==2 {return true}
                return descending ? a.presence<b.presence:a.presence>b.presence
            }
            order=optional(a.lastActivity,b.lastActivity,descending:descending)
        case .name:order=natural(a.email,b.email,descending:descending)
        case .inbounds:order=natural(a.inbound,b.inbound,descending:descending)
        case .traffic:order=optional(a.traffic,b.traffic,descending:descending)
        case .expiry:order=optional(a.expiry,b.expiry,descending:descending)
        case .limits:
            order=optional(a.ipLimit,b.ipLimit,descending:descending)
            if order == .orderedSame {order=optional(a.hwidLimit,b.hwidLimit,descending:descending)}
        case .access:order=optional(a.access,b.access,descending:descending)
        }
        if order != .orderedSame {return order == .orderedAscending}
        return original(a,b)
    }
}
