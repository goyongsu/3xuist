"""Static checks, not a substitute for Xcode compilation or live API testing.
Usage: python3 Tests/check_project.py [path-to-openapi.json]
"""
import json,re,struct,sys,xml.etree.ElementTree as ET
from pathlib import Path
root=Path(__file__).resolve().parents[1]
pbx=(root/'3xuist.xcodeproj/project.pbxproj').read_text()
# Project reference graph: every object has a definition, and each Swift file is included.
ids=set(re.findall(r'^\s*([A-F0-9]{24}) = \{',pbx,re.M))
refs=set(re.findall(r'\b[A-F0-9]{24}\b',pbx))
assert len(ids)>20 and refs<=ids,(len(ids),refs-ids)
for f in (root/'Sources').glob('*.swift'):
    assert f'path = "{f.name}"' in pbx,f.name
    assert f.stat().st_size>100
    file_ref=re.search(r'([A-F0-9]{24}) = \{ isa = PBXFileReference;[^\n]*path = "'+re.escape(f.name)+r'"',pbx).group(1)
    build_ref=re.search(r'([A-F0-9]{24}) = \{ isa = PBXBuildFile; fileRef = '+file_ref,pbx).group(1)
    phase=next(line for line in pbx.splitlines() if "isa = PBXSourcesBuildPhase" in line)
    assert build_ref in phase,f.name
assert 'PRODUCT_BUNDLE_IDENTIFIER = ru.koensu.3xuist' in pbx
assert not any("store.demo" in f.read_text() or "loadDemo(" in f.read_text() for f in (root/'Sources').glob('*.swift'))
scheme=ET.parse(root/'3xuist.xcodeproj/xcshareddata/xcschemes/3xuist.xcscheme')
for ref in scheme.findall('.//BuildableReference'):
    assert ref.attrib['BlueprintIdentifier'] in ids
assets=root/'Assets.xcassets/AppIcon.appiconset'
data=json.loads((assets/'Contents.json').read_text())
for icon in data['images']:
    d=(assets/icon['filename']).read_bytes()
    assert d.startswith(b'\x89PNG\r\n\x1a\n')
    w,h=struct.unpack('>II',d[16:24])
    assert w==h==int(icon['size'].split('x')[0])*int(icon['scale'][0]),icon
required={
    '/login':'post','/csrf-token':'get','/panel/api/server/status':'get',
    '/panel/api/clients/list/paged':'get','/panel/api/clients/onlines':'post',
    '/panel/api/server/overviewHistory/{bucket}':'get','/panel/api/clients/add':'post',
    '/panel/api/clients/update/{email}':'post','/panel/api/clients/resetTraffic/{email}':'post',
    '/panel/api/clients/del/{email}':'post','/panel/api/clients/links/{email}':'get',
    '/panel/api/inbounds/list':'get','/panel/api/inbounds/setEnable/{id}':'post',
    '/panel/api/clients/groups':'get','/panel/api/nodes/list':'get',
    '/panel/api/server/logs/{count}':'post','/panel/api/server/stopXrayService':'post',
    '/panel/api/server/restartXrayService':'post','/panel/api/server/getDb':'get',
    '/panel/api/clients/lastOnline':'post','/panel/api/server/getXrayVersion':'get',
    '/panel/api/server/getPanelUpdateInfo':'get','/panel/api/server/installXray/{version}':'post',
    '/panel/api/server/updatePanel':'post','/panel/api/server/getUpdateStatus':'get'
}
if len(sys.argv)>1:
    spec=json.loads(Path(sys.argv[1]).read_text())
    for path,method in required.items():assert method in spec['paths'].get(path,{}),(path,method)
    print(f'API contract: {len(required)} route/method pairs match supplied spec.')
version=(root/'VERSION').read_text().strip() if (root/'VERSION').exists() else None
if version:
    short=version.split('-')[0]
    assert re.fullmatch(r'\d+\.\d+\.\d+(?:-[a-zA-Z0-9.-]+)?',version)
    assert set(re.findall(r'MARKETING_VERSION = ([^;]+);',pbx))=={short}
    assert (root/'Scripts/build-release.sh').exists()
    assert (root/'.github/workflows/build-macos.yml').exists()
    assert f'3xuist/{short}' in (root/'Sources/PanelAPI.swift').read_text()
    channel = version.partition("-")[2]
    assert f'static let releaseChannel = "{channel}"' in (root/"Sources/Updates.swift").read_text()
    assert (root/"Scripts/test-app-update.sh").exists()
    assert "Scripts/test-app-update.sh" in (root/".github/workflows/build-macos.yml").read_text()
    print(f'Release version {version} matches project, API User-Agent and updater channel.')
# Read-only SSH script is the exact fixed literal used by OpenSSH.
ssh=(root/"Sources/SSHDiagnostics.swift").read_text()
embedded=ssh.split('static let diagnosticScript = #"""\n',1)[1].split('"""#',1)[0]
assert embedded==(root/"ServerSupport/diagnostics.py").read_text()
assert 'StrictHostKeyChecking=yes' in ssh and 'BatchMode=yes' in ssh
assert 'StrictHostKeyChecking=no' not in ssh
for option in ('UseKeychain=yes','UseKeychain=no','BatchMode=no','AddKeysToAgent=no',
               'PasswordAuthentication=no','KbdInteractiveAuthentication=no',
               'IdentitiesOnly=yes','SSH_ASKPASS_REQUIRE','/usr/bin/false'):
    assert option in ssh,option
assert 'PasswordAuthentication=yes' not in ssh and 'KbdInteractiveAuthentication=yes' not in ssh
assert 'connectionCheckCommand = "/usr/bin/true"' in ssh
assert 'Scripts/test-ssh-sort.sh' in (root/".github/workflows/build-macos.yml").read_text()
assert 'lipo "$BIN" -verify_arch arm64 x86_64' in (root/"Scripts/build-release.sh").read_text()
print(f'Project and assets: {len(ids)} PBX objects, {len(list((root/"Sources").glob("*.swift")))} Swift files, {len(data["images"])} icon renditions.')
print('Static checks passed. Compile and runtime behavior require macOS/Xcode.')

linux=(root/"Sources/LinuxMonitor.swift").read_text()
assert linux.split('static let linuxMonitorScript = #"""\n',1)[1].split('"""#',1)[0]==(root/"ServerSupport/linux-monitor.py").read_text()
assert 'var kind: ServerKind? = nil' in (root/"Sources/Models.swift").read_text()
assert "Tests/LinuxMonitorSmoke.swift" in (root/"Scripts/test-ssh-sort.sh").read_text()
print("Linux monitor: fixed collector and migration smoke test included.")
updates=(root/"Sources/SystemUpdates.swift").read_text()
assert updates.split('static let systemUpdatesScript = #"""\n',1)[1].split('"""#',1)[0]==(root/"ServerSupport/system-updates.py").read_text()
assert 'Tests/SystemUpdatesSmoke.swift' in (root/"Scripts/test-ssh-sort.sh").read_text()
assert 'Tests/test_system_updates.py' in (root/"Scripts/test-ssh-sort.sh").read_text()
print("System updates: fixed read-only collector and fixture tests included.")
