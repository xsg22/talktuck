"""实际CLI和MCP的端到端验收（只读查询、搜索/目录/分页、任务队列、导入与整理/热词/片段/交付队列契约）；仅合成数据。"""
import datetime, json, os, subprocess, hashlib, pathlib, sys, time, shutil
cli, root = sys.argv[1:]
root = pathlib.Path(root)
data_root = root / 'AgentData'
id = '11111111-2222-3333-4444-555555555555'
id2 = '22222222-3333-4444-5555-666666666666'
group_id = '33333333-4444-5555-6666-777777777777'
p0, p1, p2, p3 = ('44444444-5555-6666-7777-888888888880', '44444444-5555-6666-7777-888888888881',
                   '44444444-5555-6666-7777-888888888882', '44444444-5555-6666-7777-888888888883')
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
# Rich schemaVersion=2 snapshot with groups, metadata, speakers and paragraphs for search/outline/paging.
rich_dir = data_root / 'recordings' / id2; rich_dir.mkdir(parents=True)
rich = dict(schemaVersion=2, id=id2, title='项目周会', createdAt='2026-01-01T08:00:00Z', updatedAt='2026-01-01T08:00:00Z',
            status='completed', language='zh', duration=120, revision=3, contentDigest='rich-digest', transcriptionReady=True,
            speakerAnalysisStatus='completed', ready=True,
            finalText='今天讨论预算和上线计划。\n\n张三负责预算评审。\n\n李四补充了时间安排。\n\n预算评审下周完成。',
            originalSubtitles='', markdown='## 转录正文\n今天讨论预算和上线计划。',
            paragraphs=[
                dict(id=p0, text='今天讨论预算和上线计划。', separator='\n', start=1.5, end=5.2, audioPart=1, localStart=1.5, speakers=['张三', '李四'], speakerIDs=['spk1', 'spk2']),
                dict(id=p1, text='张三负责预算评审。', separator='\n', start=6.0, end=10.0, audioPart=1, localStart=6.0, speakers=['张三'], speakerIDs=['spk1']),
                dict(id=p2, text='李四补充了时间安排。', separator='\n', start=11.0, end=14.0, audioPart=1, localStart=11.0, speakers=['李四'], speakerIDs=['spk2']),
                dict(id=p3, text='预算评审下周完成。', separator='\n', start=15.0, end=19.0, audioPart=1, localStart=15.0, speakers=['张三'], speakerIDs=['spk1']),
            ],
            audioFiles=[dict(part=0, path=audio[0]['path'], mime='audio/wav', duration=.1, available=True)],
            speakers=[dict(id='spk1', name='张三', named=True), dict(id='spk2', name='李四', named=True)],
            organization=dict(revision=1, group=dict(id=group_id, name='项目A')),
            importInfo=dict(originalFileName='周会.m4a', mediaKind='audio', contentHash='richhash', byteSize=2048, sourceURL='https://example.com/meeting', externalID='ext-001'),
            processing=dict(stage='completed'), readiness=dict(transcript=True, speakers='completed', usable=True),
            previewIsFinal=False, legacyContentAvailable=False)
(rich_dir / 'record.json').write_text(json.dumps(rich, ensure_ascii=False))
assert json.loads(run('list', '--group', group_id))[0]['id'] == id2
assert json.loads(run('list', '--ungrouped'))[0]['id'] == id
# Search: title/group/transcript hits with speaker filter, dates and pagination.
found = json.loads(run('search', '预算'))
assert found['total'] >= 3 and found['hasMore'] is False
transcript_hits = [h for h in found['hits'] if h['match'] == 'transcript']
assert transcript_hits[0]['recordingId'] == id2 and transcript_hits[0]['paragraphId'] in (p0, p3)
assert transcript_hits[0]['snippet'] and transcript_hits[0]['speakers'] and 'audioPart' in transcript_hits[0]
assert json.loads(run('search', '周会'))['hits'][0]['match'] == 'title'
assert json.loads(run('search', '项目A'))['hits'][0]['match'] == 'group'
assert json.loads(run('search', '预算', '--speaker', '李四'))['hits'][0]['paragraphId'] == p0
assert json.loads(run('search', '预算', '--from', '2026-12-31'))['total'] == 0
limited = json.loads(run('search', '预算', '--limit', '1', '--offset', '1'))
assert limited['returned'] == 1 and limited['offset'] == 1 and limited['limit'] == 1
# Outline and paragraph paging.
outline = json.loads(run('outline', id2))
assert outline['paragraphCount'] == 4 and outline['charCount'] == sum(len(p['text']) for p in rich['paragraphs'])
assert len(outline['turns']) == 4 and outline['turns'][0]['paragraphStart'] == 0 and outline['turns'][0]['paragraphEnd'] == 0
assert [s['name'] for s in outline['speakers']] == ['张三', '李四']
page = json.loads(run('read', id2, '--paragraphs', '1-2'))
assert 'finalText' not in page and page['page']['totalParagraphs'] == 4 and page['page']['offset'] == 1
assert page['page']['returned'] == 2 and page['page']['hasMore'] is True and page['page']['nextOffset'] == 3
assert [p['id'] for p in page['paragraphs']] == [p1, p2]
last = json.loads(run('read', id2, '--offset', '3', '--limit', '2'))
assert last['page']['returned'] == 1 and last['page']['hasMore'] is False and last['page']['nextOffset'] is None
by_chars = json.loads(run('read', id2, '--max-chars', '15'))
assert by_chars['page']['returned'] == 1 and by_chars['page']['hasMore'] is True
# Jobs list and batch wait.
assert json.loads(run('jobs'))['jobs'] == []
all_jobs = json.loads(run('jobs', '--all'))
assert len(all_jobs['jobs']) == 2 and {j['recordingId'] for j in all_jobs['jobs']} == {id, id2}
batch = json.loads(run('jobs', 'wait', id, id2, '--timeout', '1'))
assert batch['timedOut'] is False and len(batch['recordings']) == 2 and not batch['missing']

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
 {'jsonrpc':'2.0','id':11,'method':'tools/call','params':{'name':'doctor'}},
 {'jsonrpc':'2.0','id':12,'method':'tools/call','params':{'name':'search_recordings','arguments':{'query':'预算','limit':2}}},
 {'jsonrpc':'2.0','id':13,'method':'tools/call','params':{'name':'get_recording_outline','arguments':{'id':id2}}},
 {'jsonrpc':'2.0','id':14,'method':'tools/call','params':{'name':'get_transcript','arguments':{'id':id2,'offset':1,'limit':2}}},
 {'jsonrpc':'2.0','id':15,'method':'tools/call','params':{'name':'list_jobs','arguments':{'includeAll':True}}},
 {'jsonrpc':'2.0','id':16,'method':'tools/call','params':{'name':'wait_for_recordings','arguments':{'ids':[id,id2],'timeoutSeconds':2}}},
]
p = subprocess.run([cli, '--root', str(data_root), 'mcp'],input='\n'.join(map(json.dumps, requests))+'\n',text=True,capture_output=True,check=True,timeout=25)
responses = {x['id']:x for x in map(json.loads,p.stdout.splitlines())}
assert len(responses)==16 and not p.stderr
assert responses[1]['result']['protocolVersion']=='2025-03-26'
tools = responses[2]['result']['tools']
write_tools = {'control_recording','import_media','organize_library','manage_hotwords','cancel_job','retry_job','clip_recording','deliver_recording'}
assert all(x['annotations']['readOnlyHint'] == (x['name'] not in write_tools) for x in tools)
assert {'import_media','wait_for_recording','doctor','search_recordings','get_recording_outline','list_jobs','wait_for_recordings',
        'organize_library','list_hotwords','manage_hotwords','cancel_job','retry_job','clip_recording','deliver_recording'}.issubset({x['name'] for x in tools})
assert json.loads(responses[5]['result']['contents'][0]['text'])['finalText'] == record['finalText']
assert 'livePreview' not in json.loads(responses[3]['result']['content'][0]['text'])
assert json.loads(responses[4]['result']['content'][0]['text'])['previewIsFinal'] is False
assert responses[6]['result']['isError'] is True
assert json.loads(responses[7]['result']['content'][0]['text'])['resyncRequired'] is True
assert responses[8]['error']['code']==-32601
waited = json.loads(responses[9]['result']['content'][0]['text']); assert waited['timedOut'] is False and waited['processing']['stage'] == 'completed'
assert responses[10]['result']['isError'] is True
doctor_before = json.loads(responses[11]['result']['content'][0]['text'])
assert doctor_before['ok'] is False and any(c['id'] == 'app' and c['status'] == 'fail' for c in doctor_before['checks'])
mcp_search = json.loads(responses[12]['result']['content'][0]['text'])
assert mcp_search['returned'] == 2 and mcp_search['total'] >= 3
mcp_outline = json.loads(responses[13]['result']['content'][0]['text'])
assert mcp_outline['paragraphCount'] == 4 and len(mcp_outline['turns']) == 4
assert responses[14]['result']['isError'] is False, responses[14]
mcp_page = json.loads(responses[14]['result']['content'][0]['text'])
assert mcp_page['page']['returned'] == 2 and mcp_page['page']['nextOffset'] == 3 and 'finalText' not in mcp_page
mcp_jobs = json.loads(responses[15]['result']['content'][0]['text'])
assert len(mcp_jobs['jobs']) == 2
mcp_batch = json.loads(responses[16]['result']['content'][0]['text'])
assert mcp_batch['timedOut'] is False and len(mcp_batch['recordings']) == 2

# Import refuses to queue when the App is not running (stale runtime), without creating a Control directory.
stale = subprocess.run([cli, '--root', str(data_root), 'import', str(audio[0]['path'])], text=True, capture_output=True, timeout=15)
assert stale.returncode != 0 and '未运行' in stale.stderr and not (data_root / 'Control').exists()
invalid = subprocess.run([cli, '--root', str(data_root), 'import', str(audio[0]['path']), '--language', 'xx'], text=True, capture_output=True, timeout=15)
assert invalid.returncode != 0 and 'language' in invalid.stderr and not (data_root / 'Control').exists()
# Agent write commands also refuse to queue without a running App.
not_running = subprocess.run([cli, '--root', str(data_root), 'group', 'create', '未启动'], text=True, capture_output=True, timeout=15)
assert not_running.returncode != 0 and '未运行' in not_running.stderr and not (data_root / 'Control').exists()

# Mark the fixture App as running so the CLI/MCP queue paths can be exercised against a simulated result file.
now = datetime.datetime.now(datetime.timezone.utc).isoformat().replace('+00:00', 'Z')
runtime = dict(schemaVersion=1, observedAt=now, processID=os.getpid(), recording=False, paused=False, preparing=False, busy=False, status='空闲', available=True,
               localSpeechModelReady=True, cloudSpeechConfigured=False, runtimeChecked=True, libraryAvailable=True, queueDepth=0)
(data_root / 'runtime.json').write_text(json.dumps(runtime))
doctor = json.loads(run('doctor'))
assert doctor['ok'] is True and {c['id'] for c in doctor['checks']}.issuperset({'app', 'library', 'speech_model', 'engine', 'queue', 'disk'})

def wait_for_command():
    for _ in range(80):
        commands = list((data_root / 'Control/commands').glob('*.json'))
        if commands: return commands[0]
        time.sleep(0.1)
    raise AssertionError('command was not queued')
def finish_command(command, payload=None):
    result = dict(status='accepted', result='ok')
    result.update(payload or {})
    results = data_root / 'Control/results'; results.mkdir(parents=True, exist_ok=True)
    (results / (command['id'] + '.json')).write_text(json.dumps(result, ensure_ascii=False))
def queued_run(args, expected_action, timeout=20):
    proc = subprocess.Popen([cli, '--root', str(data_root), *args], text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    command_file = wait_for_command()
    command = json.loads(command_file.read_text())
    command_file.unlink()  # App claims the command before processing asynchronously.
    assert command['action'] == expected_action, command
    return proc, command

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

# Import metadata + group are queued verbatim; simulated App result reports existing record.
proc, command = queued_run(['import', str(audio[0]['path']), '--title', '客户回访', '--group', group_id, '--source-url', 'https://example.com/call', '--external-id', 'ext-002'], 'import_media')
assert command['importRequest'] == {'paths': [str(audio[0]['path'])], 'force': False, 'title': '客户回访', 'group': group_id,
                                    'sourceURL': 'https://example.com/call', 'externalID': 'ext-002'}
finish_command(command, {'items': [{'path': str(audio[0]['path']), 'status': 'existing', 'recordingId': id2}]})
out, err = proc.communicate(timeout=20)
assert proc.returncode == 0 and not err, (proc.returncode, err)
assert json.loads(out)['accepted'] is True

# Organize group create.
proc, command = queued_run(['group', 'create', '客户项目'], 'organize')
assert command['organizeRequest'] == {'operation': 'group_create', 'name': '客户项目'}
finish_command(command, {'group': {'id': group_id, 'name': '客户项目'}})
out, err = proc.communicate(timeout=20)
assert proc.returncode == 0 and not err and json.loads(out)['accepted'] is True

# Move and rename organize fields.
proc, command = queued_run(['move', id2, '--ungrouped'], 'organize')
assert command['organizeRequest'] == {'operation': 'move', 'recordingIDs': [id2], 'ungrouped': True}
finish_command(command)
assert proc.communicate(timeout=20)[0] and proc.returncode == 0

# Rejected organize command exits non-zero with errorCode.
proc, command = queued_run(['rename', id2, '新标题'], 'organize')
assert command['organizeRequest'] == {'operation': 'rename', 'recordingID': id2, 'title': '新标题'}
finish_command(command, {'status': 'rejected', 'errorCode': 'locked', 'result': '录音已锁定'})
out, err = proc.communicate(timeout=20)
assert proc.returncode != 0 and json.loads(out)['accepted'] is False and json.loads(out)['errorCode'] == 'locked'

# Speaker rename/merge and hotwords.
proc, command = queued_run(['speaker', 'merge', id2, 'spk1', 'spk2'], 'organize')
assert command['organizeRequest'] == {'operation': 'speaker_merge', 'recordingID': id2, 'speakerID': 'spk1', 'targetSpeakerID': 'spk2'}
finish_command(command); proc.communicate(timeout=20); assert proc.returncode == 0
proc, command = queued_run(['hotwords', 'add', '术语一', '术语二'], 'hotwords')
assert command['hotwordsRequest'] == {'operation': 'add', 'words': ['术语一', '术语二']}
finish_command(command, {'words': ['术语一', '术语二'], 'count': 2}); proc.communicate(timeout=20); assert proc.returncode == 0
proc, command = queued_run(['hotwords', 'list'], 'hotwords')
assert command['hotwordsRequest'] == {'operation': 'list'}
finish_command(command, {'words': ['术语一', '术语二'], 'count': 2}); proc.communicate(timeout=20); assert proc.returncode == 0

# Job cancel/retry.
proc, command = queued_run(['jobs', 'cancel', id2], 'job')
assert command['jobRequest'] == {'operation': 'cancel', 'recordingID': id2}
finish_command(command); proc.communicate(timeout=20); assert proc.returncode == 0

# Clip export request.
out_path = str(root / 'clip.m4a')
proc, command = queued_run(['clip', id2, '--part', '1', '--start', '1.5', '--end', '3.25', '--output', out_path, '--timeout', '5'], 'clip')
assert command['clipRequest'] == {'recordingID': id2, 'audioPart': 1, 'start': 1.5, 'end': 3.25, 'outputPath': out_path}
finish_command(command, {'recordingId': id2, 'outputPath': out_path, 'audioPart': 1, 'start': 1.5, 'end': 3.25, 'duration': 1.75, 'bytes': 1234})
out, err = proc.communicate(timeout=20)
assert proc.returncode == 0 and json.loads(out)['outputPath'] == out_path
# Paragraph-mode clip queued with paragraphId only.
proc, command = queued_run(['clip', id2, '--paragraph', p1, '--output', str(root / 'p1.m4a'), '--timeout', '5'], 'clip')
assert command['clipRequest'] == {'recordingID': id2, 'paragraphID': p1, 'outputPath': str(root / 'p1.m4a')}
finish_command(command, {'recordingId': id2, 'outputPath': str(root / 'p1.m4a'), 'audioPart': 1, 'start': 6, 'end': 10, 'duration': 4, 'bytes': 10, 'paragraphId': p1, 'audioPartDuration': 120})
assert proc.communicate(timeout=20)[0] and proc.returncode == 0

# Deliver without wait returns commandId immediately; result can be read later.
proc = subprocess.Popen([cli, '--root', str(data_root), 'deliver', id2, '--to', 'notion_doc'], text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
command_file = wait_for_command()
command = json.loads(command_file.read_text())
assert command['action'] == 'deliver' and command['deliverRequest'] == {'recordingID': id2, 'target': 'notion_doc'}
command_file.unlink()
out, err = proc.communicate(timeout=20)
assert proc.returncode == 0 and not err
queued = json.loads(out); assert queued['accepted'] is True and queued['status'] == 'queued' and queued['commandId'] == command['id']
finish_command(command, {'recordingId': id2, 'target': 'notion_doc', 'tool': 'notion.sync', 'receipt': 'synced', 'remoteURL': 'https://example.com/notion'})
result = json.loads(run('result', command['id']))
assert result['accepted'] is True and result['remoteURL'] == 'https://example.com/notion'
# Deliver with wait blocks for result.
proc, command = queued_run(['deliver', id2, '--to', 'feishu_minutes', '--wait', '--timeout', '5'], 'deliver')
assert command['deliverRequest'] == {'recordingID': id2, 'target': 'feishu_minutes'}
finish_command(command, {'recordingId': id2, 'target': 'feishu_minutes', 'tool': 'feishu.minutes', 'receipt': 'submitted'})
out, err = proc.communicate(timeout=20)
assert proc.returncode == 0 and json.loads(out)['accepted'] is True

# MCP import_media, organize_library and wait_for_recording over stdio with a simulated App result.
mcp = subprocess.Popen([cli, '--root', str(data_root), 'mcp'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
def send(obj):
    mcp.stdin.write(json.dumps(obj) + '\n'); mcp.stdin.flush()
def receive():
    line = mcp.stdout.readline(); assert line, 'MCP stream closed'; return json.loads(line)
send({'jsonrpc':'2.0','id':1,'method':'initialize','params':{'protocolVersion':'2025-03-26'}}); assert receive()['result']['serverInfo']['name'] == 'talktuck'
send({'jsonrpc':'2.0','id':2,'method':'tools/call','params':{'name':'import_media','arguments':{'paths':[str(audio[0]['path'])],'force':True,'title':'MCP导入','group':'项目A','timeoutSeconds':15}}})
command_file = wait_for_command(); command = json.loads(command_file.read_text())
assert command['action'] == 'import_media' and command['importRequest']['force'] is True and command['importRequest']['title'] == 'MCP导入' and command['importRequest']['group'] == '项目A'
command_file.unlink()
simulate_app_result(command, {'items': [{'path': str(audio[0]['path']), 'status': 'failed', 'errorCode': 'unsupported_format', 'message': 'x'}]})
reply = receive(); imported = json.loads(reply['result']['content'][0]['text'])
assert imported['accepted'] is False and imported['items'][0]['errorCode'] == 'unsupported_format'
send({'jsonrpc':'2.0','id':3,'method':'tools/call','params':{'name':'organize_library','arguments':{'operation':'group_rename','groupId':group_id,'name':'新项目名'}}})
command_file = wait_for_command(); command = json.loads(command_file.read_text())
assert command['action'] == 'organize' and command['organizeRequest'] == {'operation': 'group_rename', 'groupID': group_id, 'name': '新项目名'}
command_file.unlink(); finish_command(command)
reply = receive(); organized = json.loads(reply['result']['content'][0]['text'])
assert organized['accepted'] is True
send({'jsonrpc':'2.0','id':4,'method':'tools/call','params':{'name':'wait_for_recording','arguments':{'id':id,'timeoutSeconds':5}}})
reply = receive(); waited = json.loads(reply['result']['content'][0]['text']); assert waited['processing']['stage'] == 'completed' and waited['timedOut'] is False
mcp.stdin.close(); mcp.wait(timeout=10); assert mcp.returncode == 0
shutil.rmtree(data_root / 'Control', ignore_errors=True)  # Leave the shared fixture as callers expect it.
assert hashlib.sha256(metadata.read_bytes()).hexdigest()==before
print('PASS: CLI各格式/音频/游标/等待/schema v1派生、搜索/目录/分页、doctor、jobs与批量等待、import元数据与分组、organize/hotwords/clip/deliver队列、拒绝且不建目录、MCP工具注解与调用、原始会议哈希不变')
