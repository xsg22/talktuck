#!/usr/bin/env python3
"""Build a local Mac App Store candidate; never uploads or installs it."""
import argparse, datetime, fcntl, hashlib, json, os, pathlib, plistlib, re, shutil, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
BUNDLE_ID = 'com.talktuck.app'
PROFILE_DIRS = (pathlib.Path.home()/'Library/MobileDevice/Provisioning Profiles',
                pathlib.Path.home()/'Library/Developer/Xcode/UserData/Provisioning Profiles')
MAGIC = {b'\xcf\xfa\xed\xfe', b'\xfe\xed\xfa\xcf', b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca'}
HELPERS = ('Contents/MacOS/talktuck', 'Contents/Resources/Accounts/dws',
           'Contents/Resources/Integrations/lark-cli', 'Contents/Resources/Engine/ASR/paraformer-live',
           'Contents/Resources/Engine/ASR/qwen-asr', 'Contents/Resources/Engine/Gemma/llama-server')

def run(args, **kw):
    return subprocess.run([str(x) for x in args], check=True, **kw)

def read_provisioning_profile(path):
    blob = path.read_bytes()
    decoded = subprocess.check_output(['security','cms','-D','-i',str(path)], stderr=subprocess.DEVNULL)
    profile = plistlib.loads(decoded)
    if not isinstance(profile, dict) or not isinstance(profile.get('Entitlements'), dict):
        raise ValueError('not a provisioning profile plist')
    return blob, profile

def provisioning_profile_problem(profile, team_id, now):
    if 'OSX' not in (profile.get('Platform') or []): return 'not a macOS profile'
    if team_id not in (profile.get('TeamIdentifier') or []): return 'team mismatch'
    ent = profile.get('Entitlements') or {}
    expected = f'{team_id}.{BUNDLE_ID}'
    if ent.get('com.apple.application-identifier') != expected: return 'application identifier mismatch'
    if ent.get('com.apple.developer.team-identifier') not in (None, team_id): return 'entitlement team mismatch'
    if profile.get('ProvisionedDevices') or ent.get('get-task-allow') is True: return 'development or ad hoc profile'
    if 'Store' not in (profile.get('Name') or ''): return 'not a Mac App Store distribution profile'
    expires = profile.get('ExpirationDate')
    if not isinstance(expires, datetime.datetime): return 'missing expiration date'
    if expires.tzinfo is None: expires = expires.replace(tzinfo=datetime.timezone.utc)
    if expires <= now: return 'expired'
    return None

def load_provisioning_profile(explicit, team_id):
    now = datetime.datetime.now(datetime.timezone.utc)
    if explicit:
        candidates = [explicit.expanduser().resolve()]
        if not candidates[0].is_file(): raise ValueError(f'Provisioning profile not found: {candidates[0]}')
    else:
        candidates = sorted({p.resolve() for directory in PROFILE_DIRS if directory.is_dir()
                             for p in directory.iterdir() if p.is_file()})
    valid = []; problems = []
    for path in candidates:
        try:
            blob, profile = read_provisioning_profile(path)
        except (OSError, subprocess.CalledProcessError, ValueError, plistlib.InvalidFileException) as exc:
            if explicit: raise ValueError(f'Cannot read provisioning profile {path}: {exc}')
            continue
        problem = provisioning_profile_problem(profile, team_id, now)
        if problem:
            problems.append(f'{path.name}: {problem}')
            if explicit: raise ValueError(f'Provisioning profile mismatch for {BUNDLE_ID} / team {team_id}: {problem}')
            continue
        expires = profile['ExpirationDate']
        if expires.tzinfo is None: expires = expires.replace(tzinfo=datetime.timezone.utc)
        valid.append((expires, blob, profile))
    if not valid:
        detail = '; '.join(problems[:5]) or 'no provisioning profiles installed'
        raise ValueError(f'No usable Mac App Store provisioning profile for {BUNDLE_ID} / team {team_id}: {detail}; pass --provisioning-profile')
    expires, blob, profile = max(valid, key=lambda item: item[0])
    ent = profile['Entitlements']
    return {'bytes':blob, 'name':profile.get('Name',''), 'uuid':profile.get('UUID',''), 'team_id':team_id,
            'application_identifier':ent['com.apple.application-identifier'],
            'expires':expires.astimezone(datetime.timezone.utc).isoformat().replace('+00:00','Z')}

def verify_embedded_profile(app, profile):
    embedded = app/'Contents/embedded.provisionprofile'
    if not embedded.is_file(): raise ValueError('Missing Contents/embedded.provisionprofile')
    if embedded.read_bytes() != profile['bytes']:
        raise ValueError('Embedded provisioning profile differs from the selected profile')
    entitlements = plistlib.loads(subprocess.check_output(
        ['codesign','-d','--entitlements',':-',str(app)], stderr=subprocess.DEVNULL))
    # Do not remove com.apple.security.network.server: in the sandbox it is required by the
    # MultipeerConnectivity UDP receive path (paired iPhone -> Mac Wi-Fi sync) and by the bundled
    # local Gemma engine listening on 127.0.0.1. Mac App Store 1.0 (5) was flagged by Apple's
    # automated entitlement check; respond as described in Docs/mac-app-store-packaging.md.
    expected = {'com.apple.application-identifier':profile['application_identifier'],
                'com.apple.developer.team-identifier':profile['team_id'],
                'com.apple.security.app-sandbox':True, 'com.apple.security.device.audio-input':True,
                'com.apple.security.network.client':True, 'com.apple.security.network.server':True,
                'com.apple.security.files.user-selected.read-write':True}
    for key, value in expected.items():
        if entitlements.get(key) != value:
            raise ValueError(f'Entitlement mismatch in app signature: {key}')

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--version', required=True, help='App Store version, e.g. 1.0')
    p.add_argument('--build', required=True, help='unique CFBundleVersion, e.g. 3')
    p.add_argument('--output-root', required=True, type=pathlib.Path, help='new task directory below external Codex directory')
    p.add_argument('--app-identity', default=os.environ.get('TALKTUCK_MAS_APP_IDENTITY'), help='Apple Distribution signing identity (or TALKTUCK_MAS_APP_IDENTITY)')
    p.add_argument('--installer-identity', default=os.environ.get('TALKTUCK_MAS_INSTALLER_IDENTITY'), help='Installer identity (or TALKTUCK_MAS_INSTALLER_IDENTITY)')
    p.add_argument('--provisioning-profile', type=pathlib.Path, help='Mac App Store distribution provisioning profile (default: auto-detect installed profile for com.talktuck.app)')
    p.add_argument('--python', default='python3', help='Python 3.12 for source build')
    p.add_argument('--cache-root', type=pathlib.Path, help='dedicated external persistent dependency cache')
    p.add_argument('--from-app', type=pathlib.Path, help='package an existing candidate; provenance is unverified')
    p.add_argument('--keep-build', action='store_true', help='retain this run’s intermediate build and temporary files')
    p.add_argument('--use-committed-head', action='store_true', help='explicitly exclude tracked uncommitted changes')
    a = p.parse_args()
    if not re.fullmatch(r'\d+(?:\.\d+){0,2}', a.version) or not re.fullmatch(r'\d+(?:\.\d+){0,2}', a.build):
        p.error('version and build must contain only numeric dot-separated components')
    if not a.app_identity or not a.installer_identity: p.error('both signing identities are required')
    app_team = re.search(r'^Apple Distribution: .+ \(([A-Z0-9]{10})\)$', a.app_identity)
    installer_team = re.search(r'^3rd Party Mac Developer Installer: .+ \(([A-Z0-9]{10})\)$', a.installer_identity)
    if not app_team or not installer_team or app_team.group(1) != installer_team.group(1):
        p.error('App and installer identities must be distribution identities from the same team')
    try:
        profile = load_provisioning_profile(a.provisioning_profile, app_team.group(1))
    except ValueError as exc:
        p.error(str(exc))
    # Never silently fall back to the system disk or overwrite an earlier run.
    root = a.output_root.expanduser().resolve()
    if root.exists(): raise SystemExit('output-root already exists; choose a new directory')
    mount = next((p for p in (root, *root.parents) if os.path.ismount(p)), None)
    if mount is None or mount == pathlib.Path('/'):
        raise SystemExit('output-root must be below a mounted external volume')
    allowed = (mount/'Codex').resolve()
    if not allowed.is_dir() or not root.is_relative_to(allowed) or root == allowed:
        raise SystemExit('output-root must be below <volume>/Codex on a mounted external volume')
    if shutil.disk_usage(allowed).free < 8 * 1024**3: raise SystemExit('Less than 8 GiB available on external volume')
    if a.cache_root:
        cache = a.cache_root.expanduser().resolve()
        if not cache.is_relative_to(allowed) or cache == allowed:
            raise SystemExit('cache-root must be below <volume>/Codex on the same external volume')
    else: cache = allowed/'talktuck/mas-dependency-cache'
    cache.mkdir(parents=True, exist_ok=True)
    cache_lock = (cache/'.packaging.lock').open('a')
    try: fcntl.flock(cache_lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError: raise SystemExit('Dependency cache is in use by another packaging process')
    root.mkdir(parents=True)
    for name in ('build','tmp','evidence','deliverables'): (root/name).mkdir()
    env = os.environ.copy()
    env.update(TMPDIR=str(root/'tmp')+'/', XDG_CACHE_HOME=str(root/'tmp/cache'),
               PYINSTALLER_CONFIG_DIR=str(root/'tmp/pyinstaller'), PIP_CACHE_DIR=str(cache/'pip'),
               TALKTUCK_SWIFT_SYSTEM_TMP='1', TALKTUCK_APP_ONLY='1')
    logpath = root/'evidence/build.log'
    with logpath.open('w', encoding='utf8') as log:
        def cmd(args, **kw): return run(args, stdout=log, stderr=subprocess.STDOUT, env=env, **kw)
        try:
            if a.from_app:
                source = a.from_app.resolve(strict=True)
                if source.suffix != '.app' or not source.is_dir(): raise ValueError('--from-app must identify an app bundle')
                provenance = {'type':'existing-app', 'source':str(source), 'source_commit':None, 'verified_against_source':False}
            else:
                status = subprocess.check_output(['git','status','--porcelain','--untracked-files=no'], cwd=ROOT, text=True)
                if status and not a.use_committed_head:
                    raise ValueError('Tracked source changes exist; commit, use a clean checkout, or explicitly pass --use-committed-head')
                commit = subprocess.check_output(['git','rev-parse','HEAD'], cwd=ROOT, text=True).strip()
                cache.mkdir(parents=True, exist_ok=True)
                source_root = root/'build/source'; source_root.mkdir()
                # Git archive ensures the built files match the recorded commit.
                archive = root/'tmp/source.tar'
                with archive.open('wb') as f: run(['git','archive','--format=tar',commit], cwd=ROOT, stdout=f, stderr=log)
                cmd(['tar','-xf',archive,'-C',source_root])
                for name in ('.tools','.vendor'):
                    target = cache/name; target.mkdir(exist_ok=True); (source_root/name).symlink_to(target)
                (source_root/'.build').mkdir(exist_ok=True)
                runtime_cache = cache/'qwen-runtime'; runtime_cache.mkdir(exist_ok=True)
                (source_root/'.build/qwen-runtime').symlink_to(runtime_cache)
                py = pathlib.Path(a.python).expanduser()
                if not py.is_absolute():
                    found = shutil.which(str(py))
                    if not found: raise ValueError('Python interpreter not found')
                    py = pathlib.Path(found)
                cmd([py,'-c','import sys; assert sys.version_info[:2] == (3,12)'])
                bin_dir = root/'tmp/python-bin'; bin_dir.mkdir()
                (bin_dir/'python3').symlink_to(py.resolve())
                env['PATH'] = str(bin_dir)+os.pathsep+env['PATH']
                cmd(['/bin/zsh','Scripts/prepare-account-components.zsh'],cwd=source_root)
                cmd(['/bin/zsh','Scripts/build.zsh'],cwd=source_root)
                source = source_root/'.build/release/TalkTuck.app'
                provenance = {'type':'git-archive','source_commit':commit,'verified_against_source':True,
                              'excluded_uncommitted_changes':bool(status)}
            app = root/'build/TalkTuck.app'; cmd(['ditto',source,app])
            info = app/'Contents/Info.plist'
            with info.open('rb') as f: values=plistlib.load(f)
            values.update(CFBundleIdentifier='com.talktuck.app', CFBundleShortVersionString=a.version,
                          CFBundleVersion=a.build, LSApplicationCategoryType='public.app-category.productivity')
            with info.open('wb') as f: plistlib.dump(values,f)
            arch = subprocess.check_output(['lipo','-archs',str(app/'Contents/MacOS/TalkTuckApp')], text=True).strip().split()
            if arch != ['arm64']: raise ValueError('Expected an Apple Silicon arm64 app')
            for resource in ('Contents/Resources/AppIcon.icns', 'Contents/Resources/Assets.car',
                             'Contents/Resources/ASRModels.json', 'Contents/Resources/VoiceprintModels.json', 'Contents/Resources/Engine/ASR/qwen-asr'):
                if not (app/resource).is_file(): raise ValueError('Missing required app resource: '+resource)
            profile_target = app/'Contents/embedded.provisionprofile'
            profile_target.write_bytes(profile['bytes'])
            profile_target.chmod(0o644)
            # Keep network.server; see the note in verify_embedded_profile.
            main_ent = {'com.apple.application-identifier':profile['application_identifier'],
                        'com.apple.developer.team-identifier':profile['team_id'],
                        'com.apple.security.app-sandbox':True,'com.apple.security.device.audio-input':True,
                        'com.apple.security.network.client':True,'com.apple.security.network.server':True,
                        'com.apple.security.files.user-selected.read-write':True}
            inherit = {'com.apple.security.app-sandbox':True,'com.apple.security.inherit':True}
            for name, data in [('main.plist', main_ent), ('inherit.plist', inherit)]:
                with (root/'tmp'/name).open('wb') as f: plistlib.dump(data,f)
            # Sign leaf binaries and enclosing frameworks from inside out; do not use --deep to sign.
            binaries=[]; frameworks=[]
            for f in app.rglob('*'):
                if f.is_symlink(): continue
                if f.is_dir() and f.suffix == '.framework': frameworks.append(f)
                elif f.is_file():
                    with f.open('rb') as stream:
                        if stream.read(4) in MAGIC: binaries.append(f)
            main_bin=app/'Contents/MacOS/TalkTuckApp'
            if main_bin not in binaries or any(not (app/x).is_file() for x in HELPERS): raise ValueError('Missing required app binary or helper')
            for f in sorted((x for x in binaries if x != main_bin), key=lambda x:len(x.parts), reverse=True):
                args=['codesign','--force','--sign',a.app_identity]
                if str(f.relative_to(app)) in HELPERS: args += ['--entitlements',root/'tmp/inherit.plist']
                cmd(args+[f])
            for f in sorted(frameworks,key=lambda x:len(x.parts),reverse=True): cmd(['codesign','--force','--sign',a.app_identity,f])
            cmd(['codesign','--force','--sign',a.app_identity,'--entitlements',root/'tmp/main.plist',app])
            cmd(['codesign','--verify','--deep','--strict','--verbose=2',app])
            verify_embedded_profile(app, profile)
            cmd([sys.executable, ROOT/'Scripts/check-appstore-symbols.py',app])
            pkg=root/'deliverables'/f'TalkTuck-MacAppStore-{a.version}-{a.build}.pkg'
            cmd(['productbuild','--component',app,'/Applications','--sign',a.installer_identity,pkg])
            cmd(['pkgutil','--check-signature',pkg])
            expanded = root/'build/package-check'
            cmd(['pkgutil','--expand-full',pkg,expanded])
            payload_apps = [x for x in expanded.rglob('TalkTuck.app') if x.is_dir() and not x.is_symlink()]
            if len(payload_apps) != 1: raise ValueError('Package must contain exactly one TalkTuck.app')
            packaged = payload_apps[0]
            cmd(['codesign','--verify','--deep','--strict',packaged])
            verify_embedded_profile(packaged, profile)
            with (packaged/'Contents/Info.plist').open('rb') as f: package_info = plistlib.load(f)
            if any(package_info.get(k) != values[k] for k in ('CFBundleIdentifier','CFBundleShortVersionString','CFBundleVersion')):
                raise ValueError('Package metadata does not match the signed app')
            for relative in ('Contents/MacOS/TalkTuckApp', 'Contents/Resources/Engine/ASR/qwen-asr'):
                if hashlib.sha256((app/relative).read_bytes()).digest() != hashlib.sha256((packaged/relative).read_bytes()).digest():
                    raise ValueError('Packaged binary differs from the signed app: '+relative)
            cmd([sys.executable, ROOT/'Scripts/check-appstore-symbols.py',packaged])
            h=hashlib.sha256()
            with pkg.open('rb') as stream:
                for chunk in iter(lambda: stream.read(1024*1024), b''): h.update(chunk)
            sha=h.hexdigest()
            (pkg.parent/(pkg.name+'.sha256')).write_text(f'{sha}  {pkg.name}\n')
            manifest={'version':a.version,'build':a.build,'bundle_id':BUNDLE_ID,'package':str(pkg),'sha256':sha,
                      'provenance':provenance,'profile_embedded':True,'testflight_eligible':True,
                      'provisioning_profile':{'expires':profile['expires'],
                                               'sha256':hashlib.sha256(profile['bytes']).hexdigest()},
                      'upload':'not performed','functional_acceptance':'not performed','created':datetime.datetime.now().astimezone().isoformat()}
            (root/'evidence/manifest.json').write_text(json.dumps(manifest,ensure_ascii=False,indent=2)+'\n')
            if not a.keep_build:
                removed=[]
                for name in ('build','tmp'):
                    path=root/name; shutil.rmtree(path); removed.append(str(path))
                (root/'evidence/cleanup.txt').write_text(datetime.datetime.now().astimezone().isoformat()+'\n'+'\n'.join(removed)+'\n')
            print(f'PASS: {a.version} ({a.build})\nPKG: {pkg}\nSHA256: {sha}\n日志: {logpath}\n未上传；未完成产品功能验收。')
            print('提示：已嵌入 Mac App Store 描述文件，TestFlight 所需描述文件检查通过。')
            if a.from_app: print('提示：输入为已有 App，未验证与源码提交的对应关系。')
            elif provenance['excluded_uncommitted_changes']: print('提示：已排除未提交的已跟踪文件改动。')
        except (subprocess.CalledProcessError, OSError, ValueError) as exc:
            print(f'FAIL: {exc}\n详细日志: {logpath}', file=sys.stderr)
            raise SystemExit(1)

if __name__=='__main__': main()
