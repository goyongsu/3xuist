"""Portable tests of the exact fixed read-only collector and sysstat adapter."""
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import patch, Mock

ROOT=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location("monitor",ROOT/"ServerSupport/linux-monitor.py")
monitor=importlib.util.module_from_spec(spec)
spec.loader.exec_module(monitor)

class LinuxMonitorTest(unittest.TestCase):
    def test_archive_shape_and_privacy(self):
        raw={"sysstat":{"hosts":[{"nodename":"SECRET_HOST","statistics":[{
            "timestamp":{"date":"2026-12-20","time":"09:30:21","utc":1,"interval":600},
            "cpu-load":[{"cpu":"all","idle":98.0,"iowait":.5,"steal":.25}],
            "memory":{"memused-percent":56.3,"swpused-percent":89.2},
            "network":{"net-dev":[{"iface":"ens3","rxkB":10.25,"txkB":5},{"iface":"lo","rxkB":500,"txkB":500}]}
        },{"timestamp":{"date":"2026-12-20","time":"09:40:00","utc":0},"memory":{"memused-percent":90}}]}]}}
        rows=list(monitor.archive_rows(raw))
        self.assertEqual(len(rows),1)
        self.assertAlmostEqual(rows[0]["cpu"],1.25)
        self.assertEqual(rows[0]["swap"],89.2)
        self.assertEqual(rows[0]["memory"],56.3)
        self.assertEqual(rows[0]["netDown"],10496)
        self.assertEqual(rows[0]["netUp"],5120)
        self.assertNotIn("SECRET_HOST",json.dumps(rows))
        self.assertNotIn("ens3",json.dumps(rows))

    def test_units_allowlist_and_missing_values(self):
        stdout="""Id=mtproxy.service
LoadState=loaded
ActiveState=active
SubState=running
MemoryCurrent=12230656
CPUUsageNSec=1474668100000
TasksCurrent=50
NRestarts=0
MainPID=442517
ActiveEnterTimestamp=Sun 2026-12-20 02:11:31 UTC

Id=tproxy-server.service
LoadState=loaded
ActiveState=active
SubState=running
MemoryCurrent=18446744073709551615
CPUUsageNSec=[not set]
TasksCurrent=12

Id=private.service
LoadState=loaded
ExecStart=SECRET_ARGS

Id=caddy.service
LoadState=not-found
ActiveState=inactive
"""
        with patch.object(monitor.subprocess,"run",return_value=Mock(stdout=stdout,returncode=1)) as call:
            rows=monitor.units()
        self.assertEqual(len(rows),2)
        self.assertEqual(rows[0]["memoryBytes"],12230656)
        self.assertIsNone(rows[1]["memoryBytes"])
        self.assertIsNone(rows[1]["cpuNanoseconds"])
        self.assertNotIn("SECRET_ARGS",json.dumps(rows))
        args=call.call_args.args[0]
        self.assertEqual(args[:2],["/usr/bin/systemctl","show"])
        self.assertNotIn("sudo",args)

    def test_network_reset(self):
        self.assertEqual(monitor.net_delta({"eth0":(5,10)},{"eth0":(20,30)},2),(7.5,10))
        self.assertEqual(monitor.net_delta({"eth0":(5,10)},{"eth0":(4,11)},2),(None,None))
        self.assertEqual(monitor.net_delta({"eth0":(5,10)},{"eth1":(30,40)},2),(None,None))

    def test_missing_stats(self):
        with patch.object(monitor.http.client,"HTTPConnection") as conn:
            conn.return_value.getresponse.side_effect=TimeoutError()
            self.assertEqual(monitor.stats(),("unavailable",{}))
            conn.assert_called_once_with("127.0.0.1",2398,timeout=1)

    def test_stats_filters_response(self):
        with patch.object(monitor.http.client,"HTTPConnection") as conn:
            response=conn.return_value.getresponse.return_value
            response.status=200
            response.read.return_value=b"active_connections\t19\nsecret\t1234\n"
            self.assertEqual(monitor.stats(),("available",{"active_connections":19.0}))

    def test_embedded_exact(self):
        swift=(ROOT/"Sources/LinuxMonitor.swift").read_text()
        embedded=swift.split('static let linuxMonitorScript = #"""\n',1)[1].split('"""#',1)[0]
        self.assertEqual(embedded,(ROOT/"ServerSupport/linux-monitor.py").read_text())

    @unittest.skipUnless(sys.platform.startswith("linux"),"Linux live snapshot")
    def test_live_snapshot(self):
        data=json.loads(subprocess.check_output([sys.executable,str(ROOT/"ServerSupport/linux-monitor.py"),"linux"],timeout=12))
        self.assertEqual(data["schema"],1)
        self.assertGreater(data["memoryTotal"],0)
        self.assertIn(data["statsState"],["notRequested"])
        self.assertNotIn("host",data)

if __name__=="__main__":
    unittest.main()
