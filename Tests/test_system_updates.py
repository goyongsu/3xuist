import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('updates', ROOT/'ServerSupport/system-updates.py')
u = importlib.util.module_from_spec(spec)
spec.loader.exec_module(u)

class SystemUpdatesTests(unittest.TestCase):
    def test_packages_and_policy(self):
        installed = 'ii \tcloudflare-warp\t2026.9.3927.0\nhi \tnginx:amd64\t1.2-1\nrc \tfail2ban\t1.0\nii \tprivate-name\t1.0\n'
        with patch.object(u, 'run', return_value=(1, installed)):
            self.assertEqual(u.installed_packages(['cloudflare-warp','nginx','fail2ban']), {'cloudflare-warp':'2026.9.3927.0','nginx':'1.2-1'})
        policy = 'cloudflare-warp:\n  Installed: 2026.9.3927.0\n  Candidate: 2026.10.2792.1\n  Version table:\nnginx:\n  Candidate: (none)\nprivate-name:\n  Candidate: 2.0\n'
        with patch.object(u, 'run', return_value=(0, policy)):
            self.assertEqual(u.candidates(['cloudflare-warp','nginx']), {'cloudflare-warp':'2026.10.2792.1'})
        with patch.object(u, 'run', return_value=(0,'')):
            self.assertEqual(u.update_state('1:1.0-1','1:1.0-2'), 'available')
        with patch.object(u, 'run', return_value=(1,'')):
            self.assertEqual(u.update_state('1:1.0-2','1:1.0-1'), 'unknown')
        self.assertEqual(u.update_state('1','1'),'current')
        self.assertEqual(u.update_state('1',None),'unknown')

    def test_units_and_proc(self):
        output = 'Id=warp-svc.service\nLoadState=loaded\nActiveState=active\n\nId=nginx.service\nLoadState=not-found\nActiveState=inactive\n\nId=private.service\nLoadState=loaded\nActiveState=active\n'
        with patch.object(u, 'run', return_value=(1, output)):
            self.assertEqual(u.unit_states(['warp-svc.service','nginx.service']), {'warp-svc.service':'active'})
        with tempfile.TemporaryDirectory() as d:
            for i, name in enumerate(('warp-svc','AdGuardHome','private-name','uvicorn'),1):
                path=Path(d)/str(i);path.mkdir();(path/'comm').write_text(name+'\n')
            self.assertEqual(u.known_processes(Path(d)), {'warp-svc','adguardhome','uvicorn'})

    def test_apt_list(self):
        output='Listing...\nnginx/stable 1.2-2 amd64 [upgradable from: 1.2-1]\ncloudflare-warp/main 2026.10.1 amd64 [upgradable from: 2026.9.1]\n'
        with patch.object(u, 'run', return_value=(0,output)):
            count, rows = u.apt_updates()
            self.assertEqual(count,2);self.assertEqual(rows[0]['name'],'cloudflare-warp')
        with patch.object(u, 'run', return_value=(0,'Listing...\n')):
            self.assertEqual(u.apt_updates(),(0,[]))
        with patch.object(u, 'run', return_value=(1,'')):
            self.assertEqual(u.apt_updates(),(None,[]))
        with patch.object(u, 'run', return_value=(0,'broken [upgradable from: 1]\n')):
            self.assertEqual(u.apt_updates(),(None,[]))

    def test_inventory(self):
        with patch.object(u,'installed_packages',return_value={'cloudflare-warp':'2026.9.1'}), \
             patch.object(u,'candidates',return_value={'cloudflare-warp':'2026.10.1'}), \
             patch.object(u,'unit_states',return_value={'warp-svc.service':'active'}), \
             patch.object(u,'known_processes',return_value={'adguardhome','uvicorn'}), \
             patch.object(u,'apt_metadata_present',return_value=True), \
             patch.object(u,'apt_updates',return_value=(0,[])), \
             patch.object(u,'apt_stamp',return_value=None), \
             patch.object(u.os.path,'isfile',return_value=True), \
             patch.object(u,'run',return_value=(0,'')):
            result = u.inventory()
            self.assertEqual([x['id'] for x in result['services']], ['warp','adguard','uvicorn'])
            self.assertEqual(result['services'][0]['updateState'],'available')
            self.assertIsNone(result['services'][1]['installed'])
            self.assertIsNone(result['services'][2]['package'])
        with patch.object(u,'installed_packages',return_value={'cloudflare-warp':'2026.9.1'}), \
             patch.object(u,'unit_states',return_value={}), \
             patch.object(u,'known_processes',return_value=set()), \
             patch.object(u,'apt_metadata_present',return_value=False), \
             patch.object(u,'apt_stamp',return_value=None), \
             patch.object(u.os.path,'isfile',return_value=True), \
             patch.object(u,'apt_updates',side_effect=AssertionError('no metadata')):
            result=u.inventory()
            self.assertIsNone(result['upgradableCount'])
            self.assertIsNone(result['services'][0]['candidate'])
            self.assertEqual(result['services'][0]['updateState'],'unknown')

if __name__ == '__main__':
    unittest.main()
