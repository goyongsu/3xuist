import Foundation

@main struct SSHSortSmoke {
    static func main() throws {
        var config=SSHConfiguration()
        config.host="example.org";config.user="monitor"
        precondition(config.valid)
        let args=try config.arguments(command:SSHTransport.resetCommand)
        precondition(args.contains("StrictHostKeyChecking=yes"))
        precondition(args.contains("BatchMode=yes"))
        precondition(args.suffix(3)==["--","example.org",SSHTransport.resetCommand])
        config.host="-oProxyCommand=evil";precondition(!config.valid)
        config.host="example.org;whoami";precondition(!config.valid)
        config.host="2001:db8::1";precondition(config.valid)
        config.user="root -o";precondition(!config.valid)
        config.user="monitor";config.port=0;precondition(!config.valid)
        config.port=22;config.identityPath="relative";precondition(!config.valid)
        config.identityPath="/tmp/fixture key";precondition(config.valid)
        precondition(SSHTransport.shellQuote("a'b")=="'a'\"'\"'b'")
        let fixture = """
        {"schema":1,"mem":{"MemTotal":2000000,"MemAvailable":1200000,"SwapTotal":131068,"SwapFree":16000},"swaps":[{"path":"/swapfile","kind":"file","sizeKiB":131068,"usedKiB":115068,"priority":-2}],"swapIn":0,"swapOut":0,"psiSome":0,"psiFull":0,"swappiness":60,"processes":[],"helperReady":true,"unitState":"inactive","unitResult":"success"}
        """
        let report=try SSHReport.decode(Data(fixture.utf8))
        precondition(report.blockReason==nil && report.required==615068)
        for changed in [fixture.replacingOccurrences(of:"1200000",with:"100000"),fixture.replacingOccurrences(of:"16000",with:"131068"),fixture.replacingOccurrences(of:"\"swapIn\":0",with:"\"swapIn\":1000"),fixture.replacingOccurrences(of:"\"helperReady\":true",with:"\"helperReady\":false"),fixture.replacingOccurrences(of:"inactive",with:"activating")] {
            let value=try SSHReport.decode(Data(changed.utf8))
            precondition(value.blockReason != nil)
        }
        func row(_ email:String,_ presence:Int,_ activity:Double,_ traffic:Double?,_ inbound:String?,_ exp:Double?,_ ip:Double?,_ hw:Double?,_ access:Int)->ClientSortRecord {
            ClientSortRecord(email:email,presence:presence,lastActivity:activity,inbound:inbound,traffic:traffic,expiry:ClientSortRecord.expiryValue(exp),ipLimit:ClientSortRecord.limitValue(ip),hwidLimit:ClientSortRecord.limitValue(hw),access:access)
        }
        let rows=[row("b",0,10,20,"B",200,2,4,0),row("a",0,20,5,"A",100,2,1,1),row("c",1,100,100,"C",0,0,1,3),row("d",2,1000,nil,nil,nil,nil,nil,2)]
        func order(_ key:ClientSortKey,_ descending:Bool)->[String] {
            rows.sorted {ClientSortRecord.less($0,$1,key:key,descending:descending)}.map(\.email)
        }
        precondition(order(.presence,true)==["a","b","c","d"])
        precondition(order(.presence,false)==["c","b","a","d"])
        precondition(order(.traffic,true)==["c","b","a","d"])
        precondition(order(.traffic,false)==["a","b","c","d"])
        precondition(order(.name,true)==["d","c","b","a"])
        precondition(order(.inbounds,false)==["a","b","c","d"])
        precondition(order(.expiry,false)==["a","b","c","d"])
        precondition(order(.limits,false)==["a","b","c","d"])
        precondition(order(.access,false)==["b","a","d","c"])
        print("PASS: SSH argument validation, diagnostic guard, seven client sort keys")
    }
}
