"""515 postcondition. The optional side log is mandatory in visit-proof runs."""
import json,collections,sys
from pathlib import Path
CAP,FOR,DONE,PRINT='std.control:capture','std.control:for','input:captured','std.io:print.ln'
COUNTS={CAP:2,FOR:1000,DONE:1000,PRINT:1}
def require(ok,msg):
 if not ok:raise ValueError(msg)
def unique(pairs):
 d=dict(pairs);require(len(d)==len(pairs),'duplicate JSON key');return d
def trace(data):
 obj=json.loads(data,object_pairs_hook=unique,parse_constant=lambda n:require(False,'nonfinite'))
 xs=obj['traceEvents'];require(isinstance(xs,list) and len(xs)>=5,'trace shape')
 a,b,start=xs[:3];end,span=xs[-2:];rows=xs[3:-2]
 for i,lane in enumerate(['transitions','program']):
  require(xs[i]==dict(name='thread_name',ph='M',pid=0,tid=i,args={'name':lane}),'lanes')
 for x,name,ph in [(start,'koru:start','i'),(end,'koru:end','i'),(span,'program','X')]:
  require((x['name'],x['cat'],x['ph'],x['pid'],x['tid'])==(name,'meta',ph,0,1) and type(x['ts'])==int,'envelope')
  if ph=='i':require(x['s']=='g','scope')
 lo,hi=start['ts'],end['ts']
 require(lo==span['ts'] and type(span['dur'])==int and span['dur']==hi-lo>=0,'span')
 last=lo
 for x in rows:
  require((x['cat'],x['ph'],x['pid'],x['tid'])==('transition','X',0,0),'transition lane')
  require(type(x['ts'])==type(x['dur'])==int and x['dur']>=0 and last<=x['ts']<=hi,'timing')
  last=x['ts']
 if rows:require(rows[-1]['dur']==1,'final marker')
 return rows
def evidence(rows,side=None):
 keys=[];tickets=set();offsets=set()
 for r in rows:
  a=r['args'];require(all(type(a[k])==int for k in ('mono_ns','wall_ns','ticket','worker','offset_ns')),'integer provenance')
  keys.append((a['mono_ns'],a['ticket']));tickets.add(a['ticket']);offsets.add(a['offset_ns'])
  require(r['ts']==(a['mono_ns']+a['offset_ns'])//1000,'projection')
 require(len(offsets)<=1 and tickets==set(range(len(rows))),'ticket coverage or epoch')
 require(keys==sorted(keys),'capture order')
 for i in range(len(keys)-1):require(rows[i]['dur']==(keys[i+1][0]-keys[i][0])//1000,'interval')
 if side is None:return []
 inputs=[]
 for j,line in enumerate(side.splitlines()):
  t,w,v,n,wall,stamp=line.split()
  require(int(t)==j,'log ticket')
  inputs.append((int(stamp),j,n,int(w),int(wall),int(v)))
 require(len(inputs)==len(rows),'log length')
 visits=[]
 for row,obs in zip(rows,sorted(inputs)):
  a=row['args']
  require((a['mono_ns'],a['ticket'],row['name'],a['worker'],a['wall_ns'])==obs[:5],'source association')
  visits.append(obs[-1])
 return visits
def stock(rows):
 names=[r['name'] for r in rows]
 require(set(names)==set(COUNTS),'labels')
 require(collections.Counter(names)==COUNTS,'multiplicities')
 require(names[0]==CAP and names[-2:]==[CAP,PRINT],'fork/join')
def gate(data,side=None):
 rows=trace(data);stock(rows)
 ids=evidence(rows,side)
 pairs=collections.defaultdict(list);per_worker=collections.defaultdict(list)
 for i,r in enumerate(rows[1:-2],1):
  w=r['args']['worker'];per_worker[w].append(r['name'])
  if ids:pairs[ids[i]].append((r['name'],w,i))
 for names in per_worker.values():require(names==[FOR,DONE]*(len(names)//2),'worker order')
 if side is not None:
  require(ids[0]==ids[-1]==ids[-2]==0 and set(pairs)==set(range(1,1001)),'visit domain')
  for pair in pairs.values():
   require(len(pair)==2 and [p[0] for p in pair]==[FOR,DONE] and pair[0][1]==pair[1][1],'visit pairing')
 return len(per_worker),sum(p[1][2]!=p[0][2]+1 for p in pairs.values())
if __name__=='__main__':
 if len(sys.argv) not in (2,3):sys.exit('usage: strict.py snapshot.json [entries]')
 try:gate(Path(sys.argv[1]).read_bytes(),Path(sys.argv[2]).read_text() if len(sys.argv)==3 else None)
 except (KeyError,TypeError,ValueError,IndexError,OSError) as e:sys.exit('515 failed: '+str(e))
 print('515 trace valid')
