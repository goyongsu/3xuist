"""Host-independent tests. All mutating OS operations are MOCKED."""
import importlib.util
import pathlib
import tempfile
import unittest
from unittest.mock import patch
ROOT=pathlib.Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location("worker",ROOT/"ServerSupport/3xuist-swap-worker.py")
worker=importlib.util.module_from_spec(spec)
spec.loader.exec_module(worker)
# Match the reported Ubuntu server: roughly 1.9 GiB RAM, 128 MiB swap.
MEM={"MemTotal":2_000_000,"MemAvailable":1_200_000,"SwapTotal":131068,"SwapFree":16000}
ROWS=[["/swapfile","file","131068","115068","-2"]]
PSI={"some":0.0,"full":0.0}

class GuardTests(unittest.TestCase):
    def test_normal(self):
        worker.check_preflight(MEM,ROWS,PSI,True)
    def test_ram_reserve(self):
        m=dict(MEM,MemAvailable=600000)
        with self.assertRaises(RuntimeError):worker.check_preflight(m,ROWS,PSI,True)
        worker.check_preflight(dict(MEM,MemAvailable=615068),ROWS,PSI,True)
    def test_empty(self):
        with self.assertRaises(RuntimeError):worker.check_preflight(dict(MEM,SwapFree=MEM["SwapTotal"]),ROWS,PSI,True)
    def test_wrong_device(self):
        alternatives=[[],[["/dev/zram0","partition","131068","115068","100"]],ROWS*2,
                      [["/swapfile","file","131068","115068","10"]]]
        for rows in alternatives:
            with self.assertRaises(RuntimeError):worker.check_preflight(MEM,rows,PSI,True)
    def test_pressure(self):
        for psi,quiet in [(PSI,False),({},True),({"some":1.0,"full":0.0},True),({"some":0.0,"full":0.2},True)]:
            with self.assertRaises(RuntimeError):worker.check_preflight(MEM,ROWS,psi,quiet)
    def test_failure_restores_swap(self):
        # No real syscalls: fake marker, fake procfs, fake subprocess.
        import subprocess
        with tempfile.TemporaryDirectory() as d:
            marker=pathlib.Path(d)/"restore"
            with patch.object(worker,"MARKER",marker),patch.object(worker,"verify_file"),patch.object(worker,"counters",return_value=(0,0)),patch.object(worker.time,"sleep"),patch.object(worker,"read_swaps",return_value=ROWS),patch.object(worker,"read_mem",return_value=MEM),patch.object(worker,"pressure",return_value=PSI),patch.object(worker,"restore") as restore,patch.object(worker.subprocess,"run",side_effect=subprocess.CalledProcessError(2,"swapoff")) as run:
                with self.assertRaises(subprocess.CalledProcessError):worker.reset()
                self.assertTrue(marker.exists())
                restore.assert_called_once()
                run.assert_called_once_with([worker.SWAPOFF,"/swapfile"],check=True)
    def test_restore_when_inactive(self):
        with tempfile.TemporaryDirectory() as d:
            marker=pathlib.Path(d)/"restore";marker.touch()
            with patch.object(worker,"MARKER",marker),patch.object(worker,"verify_file"),patch.object(worker,"active",side_effect=[False,True]),patch.object(worker.subprocess,"run") as run:
                worker.restore()
                self.assertFalse(marker.exists())
                run.assert_called_once_with([worker.SWAPON,"/swapfile"],check=True)
    def test_restore_no_marker_never_changes_swap(self):
        with tempfile.TemporaryDirectory() as d:
            with patch.object(worker,"MARKER",pathlib.Path(d)/"restore"),patch.object(worker.subprocess,"run") as run:
                worker.restore()
                run.assert_not_called()
    def test_failed_restore_preserves_marker(self):
        with tempfile.TemporaryDirectory() as d:
            marker=pathlib.Path(d)/"restore";marker.touch()
            with patch.object(worker,"MARKER",marker),patch.object(worker,"verify_file"),patch.object(worker,"active",return_value=False),patch.object(worker.subprocess,"run"):
                with self.assertRaises(RuntimeError):worker.restore()
                self.assertTrue(marker.exists())
    def test_refusal_never_calls_swapoff(self):
        with tempfile.TemporaryDirectory() as d:
            marker=pathlib.Path(d)/"restore"
            with patch.object(worker,"MARKER",marker),patch.object(worker,"verify_file"),patch.object(worker,"counters",return_value=(0,0)),patch.object(worker.time,"sleep"),patch.object(worker,"read_swaps",return_value=ROWS),patch.object(worker,"read_mem",return_value=dict(MEM,MemAvailable=0)),patch.object(worker,"pressure",return_value=PSI),patch.object(worker.subprocess,"run") as run:
                with self.assertRaises(RuntimeError):worker.reset()
                run.assert_not_called()
                self.assertFalse(marker.exists())
if __name__=="__main__":
    unittest.main()
