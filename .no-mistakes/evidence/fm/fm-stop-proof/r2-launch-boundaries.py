import os,subprocess,time,json,pathlib,tempfile,shutil
root=pathlib.Path.cwd(); out=pathlib.Path(__file__).with_suffix('.json');lab=pathlib.Path(tempfile.mkdtemp(prefix='.boundary-',dir=root));log=[]
env=os.environ.copy()
for k in list(env):
 if k.startswith('FM_') or k in ['OMNIGENT','TMUX']:env.pop(k)
env['FM_HOME']=str(lab)
def run(args):
 r=subprocess.run(args,env=env,cwd=root,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=20);log.append(dict(command=args,exit=r.returncode,output=r.stdout));return r
try:
 assert run(['bin/fm-lab-home.sh','create',str(lab)]).returncode==0
 meta=lab/'state/worker.meta';receipt=lab/'state/.worker.omnigent.boundary.1.meta'
 original='harness=codex\nkind=scout\nomnigent=on\nspawn_gen=boundary.1\nomnigent_launch_deadline='+str(int(time.time())+360)+'\n'
 meta.write_text(original)
 def probe(expected):
  r=run(['bin/fm-omnigent.sh','probe','--fresh',str(meta)]);assert r.returncode==0 and r.stdout.strip()==expected
 def launch():
  env.update(FM_OMNIGENT_RECORD_META=str(meta),FM_OMNIGENT_RECORD_GEN='boundary.1',FM_OMNIGENT_PREFLIGHT=str(lab/'state/missing-preflight'))
  return run(['bin/fm-omnigent.sh','run','codex',''])
 probe('unknown');assert launch().returncode!=0
 good=receipt.read_text();assert 'never-attempted:preflight' in good
 log.append(dict(never_attempted_receipt=good));probe('dead')
 assert launch().returncode!=0 and 'never-attempted:preflight' in receipt.read_text();probe('dead')
 assert 'never-attempted' in run(['bin/fm-omnigent.sh','launch-status',str(meta)]).stdout
 meta.write_text(original.replace('spawn_gen=boundary.1','spawn_gen=boundary.2'));probe('unknown');meta.write_text(original)
 sticky=receipt.read_text().replace('never-attempted:preflight','create-possible');receipt.write_text(sticky)
 r=launch();assert r.returncode!=0 and 'earlier attempt may have created a session' in r.stdout and receipt.read_text()==sticky;probe('unknown')
 receipt.write_text('malformed\n');r=launch();assert r.returncode!=0 and receipt.read_text()=='malformed\n';probe('unknown')
 log.append(dict(result='PASS: empty binding refuses; ended preflight failure proves dead; clean retry remains safe; generation mismatch, possible create and malformed receipt refuse'))
finally:
 shutil.rmtree(lab);out.write_text(json.dumps(log,indent=2)+'\n');print(json.dumps(log,indent=2))
