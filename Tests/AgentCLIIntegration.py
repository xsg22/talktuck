"""实际CLI和MCP的端到端验收（只读查询、导入排队契约、等待语义）；仅合成数据。"""
import datetime, json, os, subprocess, hashlib, pathlib, sys, time, shutil
cli, root = sys.argv[1:]
root = pathlib.Path(root)
data_root = root / 'AgentData'
id = '11111111-2222-3333-4444-555555555555'
metadata = root / 'Meetings' / id / 'meeting.json'
before = hashlib.sha256(metadata.read_bytes()).hexdigest()
def run(*args):
    return subprocess.check_output([cli, '--root', str(data_root), *args], text=True, timeout=15)
def simulate_app_result(command, payload):
    results = data_root / 'Control/results'; results.mkdir(parents=True, exist_ok=True)
    accepted = any(item.get('status') != 'failed' for item in payload.get('items', []))
    (results / (command['id'] + '.json')).write_text(json.dumps(dict(dict(status='accepted' if accepted else 'rejected', result='导入请求已处理'), **payload)))
rows = json.loads(run('list')); assert rows[0]['id'] == id and rows[0]['ready'] and rows[0]['stage'] == 'completed'
record = json.loads(run('read', id)); assert record['finalText'] == '你好，世界！' and 'livePreview' not in record
# Legacy schemaVersion=1 snapshot derives job fields instead of failing.
assert record['schemaVersion'] == 1 and record['processing']['stage'] == 'completed'
assert record['readiness'] == {'transcript': True, 'speakers': 'completed', 'usable': True}
assert record['speakers'] == []
assert '旧笔记' not in run('read', id) and '旧总结' not in run('read', id)
assert json.loads(run('read', id, '--include-preview'))['previewIsFinal'] is False
assert run('read', id, '--format', 'txt') == record['finalText']
assert '转录正文' in run('read', id, '--format', 'md')
audio = json.loads(run('audio', id)); assert audio[0]['available'] and pathlib.Path(audio[0]['path']).is_file()
assert json.loads(run('changes', '--since', '0'))['events']
assert json.loads(run('wait', id, '--timeout', '1'))['processing']['stage'] == 'completed'
requests = [
 {'jsonrpc':'2.0','id':1,'method':'initialize','params':{'protocolVersion':'2025-03-26'}},
 {'jsonrpc':'2.0','method':'notifications/initialized'},
 {'jsonrpc':'2.0','id':2,'method':'tools/list'},
 {'jsonrpc':'2.0','id':3,'method':'tools/call','params':{'name':'get_recording','arguments':{'id':id}}},
 {'jsonrpc':'2.0','id':4,'method':'tools/call','params':{'name':'get_transcript','arguments':{'id':id,'includePreview':True}}},
 {'jsonrpc':'2.0','id':5,'method':'resources/read','params':{'uri':f'talktuck://recordings/{id}'}},
 {'jsonrpc':'2.0','id':6,'method':'tools/call','params':{'name':'get_recording','arguments':{'id':'../../private'}}},
 {'jsonrpc':'2.0','id':7,'method':'tools/call','params':{'name':'get_changes','arguments':{'since':999}}},
 {'jsonrpc':'2.0','id':8,'method':'delete_recording'},
 {'jsonrpc':'2.0','id':9,'method':'tools/call','params':{'name':'wait_for_recording','arguments':{'id':id,'timeoutSeconds':5}}},
 {'jsonrpc':'2.0','id':10,'method':'tools/call','params':{'name':'import_media','arguments':{'paths':'not-an-array'}}},
]
p = subprocess.run([cli, '--root', str(data_root), 'mcp'],input='\n'.join(map(json.dumps, requests))+'\n',text=True,capture_output=True,check=True,timeout=25)
responses = {x['id']:x for x in map(json.loads,p.stdout.splitlines())}
assert len(responses)==10 and not p.stderr
assert responses[1]['result']['protocolVersion']=='2025-03-26'
tools = responses[2]['result']['tools']
assert all(x['annotations']['readOnlyHint'] == (x['name'] not in ('control_recording','import_media')) for x in tools)
assert {'import_media','wait_for_recording'}.issubset({x['name'] for x in tools})
assert json.loads(responses[5]['result']['contents'][0]['text'])['finalText'] == record['finalText']
assert 'livePreview' not in json.loads(responses[3]['result']['content'][0]['text'])
assert json.loads(responses[4]['result']['content'][0]['text'])['previewIsFinal'] is False
assert responses[6]['result']['isError'] is True
assert json.loads(responses[7]['result']['content'][0]['text'])['resyncRequired'] is True
assert responses[8]['error']['code']==-32601
waited = json.loads(responses[9]['result']['content'][0]['text']); assert waited['timedOut'] is False and waited['processing']['stage'] == 'completed'
assert responses[10]['result']['isError'] is True

# Import refuses to queue when the App is not running (stale runtime), without creating a Control directory.
stale = subprocess.run([cli, '--root', str(data_root), 'import', str(audio[0]['path'])], text=True, capture_output=True, timeout=15)
assert stale.returncode != 0 and '未运行' in stale.stderr and not (data_root / 'Control').exists()
invalid = subprocess.run([cli, '--root', str(data_root), 'import', str(audio[0]['path']), '--language', 'xx'], text=True, capture_output=True, timeout=15)
assert invalid.returncode != 0 and 'language' in invalid.stderr and not (data_root / 'Control').exists()

# Mark the fixture App as running so the CLI/MCP queue paths can be exercised against a simulated result file.
now = datetime.datetime.now(datetime.timezone.utc).isoformat().replace('+00:00', 'Z')
(data_root / 'runtime.json').write_text(json.dumps(dict(schemaVersion=1, observedAt=now, processID=os.getpid(), recording=False, paused=False, preparing=False, busy=False, status='空闲', available=True)))

def wait_for_command():
    for _ in range(80):
        commands = list((data_root / 'Control/commands').glob('*.json'))
        if commands: return commands[0]
        time.sleep(0.1)
    raise AssertionError('import command was not queued')

proc = subprocess.Popen([cli, '--root', str(data_root), 'import', str(audio[0]['path']), '--language', 'en', '--hotwords', '阿尔法,贝塔', '--context', '产品评审', '--wait', '--timeout', '15'], text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
command_file = wait_for_command()
command = json.loads(command_file.read_text())
assert command['action'] == 'import_media'
assert command['importRequest'] == {'paths': [str(audio[0]['path'])], 'language': 'en', 'hotwords': ['阿尔法', '贝塔'], 'context': '产品评审', 'force': False}
command_file.unlink()  # App claims the command before processing asynchronously.
simulate_app_result(command, {'items': [{'path': str(audio[0]['path']), 'status': 'queued', 'recordingId': id}]})
out, err = proc.communicate(timeout=20)
assert proc.returncode == 0 and not err, (proc.returncode, err)
payload = json.loads(out)
assert payload['accepted'] is True and payload['commandId'] == command['id']
assert payload['items'][0]['recordingId'] == id and payload['recordings'][0]['processing']['stage'] == 'completed'

# MCP import_media and wait_for_recording over stdio with a simulated App result.
mcp = subprocess.Popen([cli, '--root', str(data_root), 'mcp'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
def send(obj):
    mcp.stdin.write(json.dumps(obj) + '\n'); mcp.stdin.flush()
def receive():
    line = mcp.stdout.readline(); assert line, 'MCP stream closed'; return json.loads(line)
send({'jsonrpc':'2.0','id':1,'method':'initialize','params':{'protocolVersion':'2025-03-26'}}); assert receive()['result']['serverInfo']['name'] == 'talktuck'
send({'jsonrpc':'2.0','id':2,'method':'tools/call','params':{'name':'import_media','arguments':{'paths':[str(audio[0]['path'])],'force':True,'timeoutSeconds':15}}})
command_file = wait_for_command(); command = json.loads(command_file.read_text())
assert command['action'] == 'import_media' and command['importRequest']['force'] is True
command_file.unlink()
simulate_app_result(command, {'items': [{'path': str(audio[0]['path']), 'status': 'failed', 'errorCode': 'unsupported_format', 'message': 'x'}]})
reply = receive(); imported = json.loads(reply['result']['content'][0]['text'])
assert imported['accepted'] is False and imported['items'][0]['errorCode'] == 'unsupported_format'
send({'jsonrpc':'2.0','id':3,'method':'tools/call','params':{'name':'wait_for_recording','arguments':{'id':id,'timeoutSeconds':5}}})
reply = receive(); waited = json.loads(reply['result']['content'][0]['text']); assert waited['processing']['stage'] == 'completed' and waited['timedOut'] is False
mcp.stdin.close(); mcp.wait(timeout=10); assert mcp.returncode == 0
shutil.rmtree(data_root / 'Control', ignore_errors=True)  # Leave the shared fixture as callers expect it.
assert hashlib.sha256(metadata.read_bytes()).hexdigest()==before
print('PASS: CLI各格式/音频/游标/等待、schema v1派生processing与readiness、MCP初始化/工具注解/资源/草稿选择/非法UUID/未支持写操作、import排队与等待契约、未运行拒绝且不建目录、原始会议哈希不变')