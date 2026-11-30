import os,subprocess,time,json,pathlib,tempfile,shutil
root=pathlib.Path.cwd();p=pathlib.Path(__file__).parent
lab=pathlib.Path(tempfile.mkdtemp(prefix='.fm-native-lab-',dir=root));sock=pathlib.Path(tempfile.mkdtemp(prefix='fml.',dir='/tmp')).resolve();log=[];session=None;server=None
base=os.environ.copy()
for k in list(base):
 if k.startswith('FM_') or k in ['NO_MISTAKES_GATE','OMNIGENT','TMUX','HERDR_SESSION','HERDR_PANE_ID']:base.pop(k)
base.update(FM_HOME=str(lab),TMUX_TMPDIR=str(sock))
def run(args,timeout=20,check=True):
 r=subprocess.run(args,cwd=root,env=base,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=timeout);output=r.stdout
 try:
  v=json.loads(output)
  if 'runner_online' in v:output=json.dumps({k:v.get(k) for k in ['id','status','runner_id','runner_online','active_response_id','archived','labels']},sort_keys=True)
  if v.get('object')=='list':
   for z in v.get('data',[]):z.get('metadata',{}).pop('direct_attach_url',None)
   output=json.dumps(v,sort_keys=True)
 except (ValueError,TypeError,AttributeError):pass
 log.append({'command':args,'exit':r.returncode,'output':output})
 if check and r.returncode:raise RuntimeError(str((args,r.returncode,r.stdout)))
 return r
try:
 run(['bin/fm-lab-home.sh','create',str(lab)])
 meta=lab/'state/live.meta';meta.write_text(f'window=fm-live:fm-live\nendpoint_task_id=live\nworktree={root}\nproject={root}\nharness=codex\nkind=scout\nmode=scout\nyolo=off\nbackend=tmux\nomnigent=on\nspawn_gen=live.1\n')
 run(['tmux','-L','fm-lab','new-session','-d','-s','fm-live','-n','fm-live','-c',str(root),'env',f'FM_OMNIGENT_RECORD_META={meta}','FM_OMNIGENT_RECORD_GEN=live.1','FM_TASK_ID=live',str(root/'bin/fm-omnigent.sh'),'run','codex','--dangerously-bypass-approvals-and-sandbox','--disable','hooks',''])
 base['TMUX']=str(sock/f'tmux-{os.getuid()}'/'fm-lab')+',0,0'
 for _ in range(70):
  fields=dict(line.split('=',1) for line in meta.read_text().splitlines() if '=' in line);session=fields.get('omnigent_session');server=fields.get('omnigent_server')
  if session:break
  time.sleep(1)
 run(['tmux','-L','fm-lab','capture-pane','-p','-t','fm-live'])
 if not session:raise RuntimeError('wrapper did not publish session within 70 seconds')
 run(['curl','--silent','--show-error','--fail','--max-time','5',f'{server}/v1/sessions/{session}'])
 time.sleep(4)
 run(['bin/fm-control.sh','live','exit'],timeout=75)
 receipt=lab/'state/omnigent-retirements/live.stop';log.append({'completed_stop_receipt':json.loads(receipt.read_text())})
 for _ in range(10):
  q=run(['bin/fm-omnigent.sh','probe','--fresh',str(meta)])
  if q.stdout.strip()=='dead':break
  time.sleep(1)
 assert q.stdout.strip()=='dead','later fresh probe rejected stop proof'
 run(['bin/fm-omnigent.sh','archive',str(meta)])
 assert run(['bin/fm-omnigent.sh','probe','--fresh',str(meta)]).stdout.strip()=='dead'
 meta.write_text(meta.read_text().replace('spawn_gen=live.1','spawn_gen=live.2'))
 assert run(['bin/fm-omnigent.sh','probe','--fresh',str(meta)]).stdout.strip()=='unknown'
 log.append({'result':'PASS: real native stop persisted; later probe and archive retained proof; changed generation refused'})
except Exception as exc:log.append({'failure':str(exc)})
finally:
 if session and server:
  r=run(['curl','--silent','--show-error','--fail','--max-time','5',f'{server}/v1/sessions/{session}/resources/terminals'],check=False)
  if r.returncode==0:
   for terminal in json.loads(r.stdout).get('data',[]):
    if terminal.get('session_id')==session:run(['curl','--silent','--show-error','--fail','--max-time','5','-X','DELETE',f'{server}/v1/sessions/{session}/resources/terminals/{terminal["id"]}'],check=False)
  run(['curl','--silent','--show-error','--fail','--max-time','5',f'{server}/v1/sessions/{session}/resources/terminals'],check=False)
 run(['tmux','-L','fm-lab','kill-server'],check=False)
 shutil.rmtree(lab);shutil.rmtree(sock);(p/'live-native-stop-final.json').write_text(json.dumps(log,indent=2,sort_keys=True)+'\n');print(json.dumps(log,indent=2))
