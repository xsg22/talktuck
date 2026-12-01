#!/usr/bin/env python3
"""构建Qwen3-ASR隔离运行时。

分发要求：内置Python的Mach-O minos 必须不高于 App 的 LSMinimumSystemVersion（14.0）。
Homebrew 的 python@3.12 按构建机系统打 bottle（2026-12 实测 minos 27.0），并引用
macOS 27 才导出的 `_dup3`，打进App后在27以下系统上 dlopen 失败、worker 以255退出，
用户侧表现为“Qwen 语音定稿失败（代码 255）”。因此这里显式校验底座，越界直接拒绝构建。
"""
import hashlib,os,pathlib,shutil,stat,subprocess,sys
ROOT=pathlib.Path(__file__).resolve().parent.parent
CEILING='14.0'
venv=ROOT/'.tools/asr-venv';python=venv/'bin/python'
lock=ROOT/'Native/QwenRuntime/requirements.lock'
MACHO_MAGICS={b'\xcf\xfa\xed\xfe',b'\xfe\xed\xfa\xcf',b'\xce\xfa\xed\xfe',b'\xfe\xed\xfa\xce',b'\xca\xfe\xba\xbe',b'\xbe\xba\xfe\xca'}

def fail(message):raise SystemExit(message)

def minos_of(path):
    output=subprocess.run(['/usr/bin/vtool','-show-build',str(path)],capture_output=True,text=True).stdout
    for line in output.splitlines():
        line=line.strip()
        if line.startswith('minos '):return line.split()[1]
    return None

def not_newer(version):
    return tuple(int(x) for x in version.split('.')[:2])<=tuple(int(x) for x in CEILING.split('.')[:2])

def base_prefix(interpreter):
    return subprocess.run([str(interpreter),'-c','import sys;print(sys.base_prefix)'],capture_output=True,text=True,check=True).stdout.strip()

def base_runtime(interpreter,prefix):
    major,minor=subprocess.run([str(interpreter),'-c','import sys;print("%d %d"%sys.version_info[:2])'],capture_output=True,text=True,check=True).stdout.split()
    for candidate in (pathlib.Path(prefix)/'Python',pathlib.Path(prefix)/'lib'/f'libpython{major}.{minor}.dylib'):
        if candidate.exists():return candidate,minos_of(candidate)
    return None,None

def check_interpreter(interpreter):
    version=subprocess.run([str(interpreter),'-c','import sys;print("%d.%d"%sys.version_info[:2])'],capture_output=True,text=True).stdout.strip()
    if version!='3.12':fail(f'构建Qwen隔离组件需要Python 3.12，当前是{version}：{interpreter}；最终用户无需安装Python')
    prefix=base_prefix(interpreter)
    if '/opt/homebrew' in prefix or '/Cellar/' in prefix:
        fail('构建底座的Python来自Homebrew：它按构建机系统编译（实测minos 27.0），分发到macOS 27以下会dlopen失败。'
             '请改用python.org或uv安装的独立3.12，例如：\n  uv python install 3.12\n'
             '  ASR_BUILD_PYTHON=$(uv python find 3.12) zsh Scripts/prepare-asr.zsh')
    runtime,minos=base_runtime(interpreter,prefix)
    if runtime is None:fail(f'找不到构建底座的libpython（{prefix}）；无法确认分发兼容性')
    if minos is None:fail(f'读不到{runtime}的构建版本；无法确认分发兼容性')
    if not not_newer(minos):fail(f'构建底座的libpython要求macOS {minos}，高于App声明的最低系统{CEILING}：{runtime}')
    return prefix,minos

def verify_runtime(root):
    offenders,scanned=[],0
    for path in root.rglob('*'):
        if not path.is_file() or path.is_symlink():continue
        with path.open('rb') as handle:head=handle.read(4)
        if head not in MACHO_MAGICS:continue
        minos=minos_of(path)
        if minos is None:continue
        scanned+=1
        if not not_newer(minos):offenders.append(f'{path.relative_to(root)} 需要 macOS {minos}')
    if offenders:fail('内置组件的最低系统版本越界（上限macOS %s）：\n%s'%(CEILING,'\n'.join('  '+item for item in offenders)))
    probe=subprocess.run([str(root/'qwen-asr')],capture_output=True,text=True,timeout=180)
    output=probe.stdout+probe.stderr
    if 'Failed to load Python shared library' in output or 'PYI-' in output or probe.returncode==255:
        fail(f'构建出的运行时无法加载内置Python，不能分发：\n{output[-800:]}')
    print('已校验 %d 个Mach-O组件，全部满足 macOS ≤ %s'%(scanned,CEILING))

def runtime_digest(root):
    h=hashlib.sha256()
    for path in sorted(root.rglob('*')):
        rel=str(path.relative_to(root)).encode(); mode=path.lstat().st_mode
        h.update(len(rel).to_bytes(4,'big')+rel+stat.S_IFMT(mode).to_bytes(4,'big')+(mode & 0o111).to_bytes(2,'big'))
        if path.is_symlink():
            target=os.readlink(path).encode(); h.update(len(target).to_bytes(4,'big')+target)
        elif path.is_file():
            with path.open('rb') as f:
                h.update(hashlib.file_digest(f,'sha256').digest())
    return h.hexdigest()

def main():
    if not lock.exists():fail('缺少已经验收的Qwen运行时依赖清单')
    interpreter=pathlib.Path(os.environ.get('ASR_BUILD_PYTHON') or sys.executable).resolve()
    prefix,minos=check_interpreter(interpreter)
    # 底座换了必须重建 venv，否则旧 venv 会继续把 Homebrew 的 libpython 带进产物。
    if not python.exists() or base_prefix(python)!=prefix:
        shutil.rmtree(venv,ignore_errors=True)
        subprocess.run([str(interpreter),'-m','venv',str(venv)],check=True)
    requirements_hash=hashlib.sha256(lock.read_bytes()).hexdigest()
    marker=venv/'.talktuck-lock-sha256'
    if not marker.exists():
        # Preserve a previously verified environment across a marker rename without
        # deleting its cache or downloading its existing dependencies again.
        for previous in venv.glob('.*-lock-sha256'):
            if previous.is_file() and previous.read_text()==requirements_hash:
                marker.write_text(requirements_hash)
                break
    if not marker.exists() or marker.read_text()!=requirements_hash:
        # 让可能在本机编译的组件也用同一门槛，避免引导程序自带更高的minos。
        subprocess.run([str(python),'-m','pip','install','--disable-pip-version-check','-r',str(lock)],
                       check=True,env={**os.environ,'MACOSX_DEPLOYMENT_TARGET':CEILING})
        marker.write_text(requirements_hash)
    runtime_root=ROOT/'.build/qwen-runtime'
    stamp=runtime_root/'.source-sha256'
    integrity=runtime_root/'.runtime-sha256'
    inputs=sorted((ROOT/'Native/QwenRuntime').glob('*.py'))+[lock,ROOT/'Scripts/qwen-runtime.spec',ROOT/'Resources/SentenceRules.json']
    installed=subprocess.check_output([str(python),'-m','pip','freeze','--all'])
    version=hashlib.sha256(b''.join(str(p.relative_to(ROOT)).encode()+p.read_bytes() for p in inputs)
                           +sys.version.encode()+installed+f'{prefix}|{minos}|{CEILING}'.encode()).hexdigest()
    runtime=runtime_root/'qwen-asr'
    if stamp.exists() and integrity.exists() and stamp.read_text()==version and (runtime/'qwen-asr').is_file() and integrity.read_text()==runtime_digest(runtime):
        print('复用已校验的Qwen3-ASR隔离运行时');return
    subprocess.run([str(python),'-m','PyInstaller','--noconfirm','--clean','--distpath',str(runtime_root),
                    '--workpath',str(ROOT/'.build/qwen-freezer'),str(ROOT/'Scripts/qwen-runtime.spec')],check=True,cwd=ROOT)
    if not (runtime/'qwen-asr').is_file():fail('Qwen runtime executable missing')
    verify_runtime(runtime)
    integrity.write_text(runtime_digest(runtime))
    stamp.write_text(version)
    print('Qwen3-ASR隔离运行时已重建：底座%s（minos %s），上限macOS %s'%(prefix,minos,CEILING))

if __name__=='__main__':main()
