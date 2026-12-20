import Foundation

@main struct LinuxMonitorSmoke {
    static func main() throws {
        // Old saved 1.0.1-beta JSON lacked the optional kind key.
        let oldData=Data("""
        {"id":"01234567-89AB-CDEF-0123-456789ABCDEF","name":"Panel","address":"https://example.com/path","username":"","auth":"token","rememberPassword":false}
        """.utf8)
        let old=try JSONDecoder().decode(ServerProfile.self,from:oldData)
        precondition(old.isPanel && old.kind==nil && old.bindingAddress==old.baseURL?.absoluteString)
        let encoded=try JSONEncoder().encode(old)
        let restored=try JSONDecoder().decode(ServerProfile.self,from:encoded)
        precondition(restored.sameLogin(as:old))
        var ssh=ServerProfile(name:"Proxy",address:"example.com")
        ssh.kind = .telegram
        try ssh.validateAddress()
        precondition(!ssh.isPanel && ssh.baseURL==nil && ssh.bindingAddress=="ssh:example.com")
        precondition(!ssh.sameLogin(as:old))
        let sshRoundtrip=try JSONDecoder().decode(ServerProfile.self,from:JSONEncoder().encode(ssh))
        precondition(sshRoundtrip.serverKind == .telegram && sshRoundtrip.sameLogin(as:ssh))
        let snapshot=try LinuxSnapshot.decode(Data("""
        {"schema":1,"time":1000,"uptime":500,"cores":4,"cpu":5,"memoryUsed":512,"memoryTotal":1024,"swapUsed":0,"swapTotal":128,"diskUsed":200,"diskTotal":400,"diskAvailable":100,"netUp":21,"netDown":45,"services":[{"id":"mtproxy.service","state":"active","substate":"running","cpuNanoseconds":2000000000,"started":"Mon","mainPID":10}],"statsState":"unavailable","stats":{}}
        """.utf8))
        precondition(snapshot.memoryPercent==50 && snapshot.swapPercent==0)
        let previous=try JSONDecoder().decode(LinuxService.self,from:Data("""
        {"id":"mtproxy.service","state":"active","substate":"running","cpuNanoseconds":1000000000,"started":"Mon","mainPID":10}
        """.utf8))
        precondition(snapshot.services[0].cpuRate(previous:previous,elapsed:2)==50)
        precondition(previous.cpuRate(previous:snapshot.services[0],elapsed:2)==nil)
        let arc=try LinuxArchive.decode(Data("""
        {"schema":1,"state":"available","points":[{"time":1000,"cpu":2,"swap":89.2},{"time":900,"memory":50}]}
        """.utf8))
        precondition(arc.points.first?.time==900 && arc.points.last?.swap==89.2)
        let report=LinuxDiagnosticReport(applicationVersion:"1.1.0-beta",createdAt:Date(),current:snapshot,recent:[],archive:arc)
        let output=String(data:try JSONEncoder().encode(report),encoding:.utf8)!
        precondition(!output.contains("example.com") && !output.contains("identityPath") && output.contains("1.1.0-beta"))
        print("Linux monitor model, profile migration and safe report tests passed.")
    }
}
