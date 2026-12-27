# Regenerates cases.json: Spark-format files decoded by Tuhi, used as the expected results.
# git clone https://github.com/tuhiproject/tuhi && python3 Tests/make_cases.py ./tuhi Tests/cases.json
import sys,types,random,json
tuhi=sys.argv[1]
sys.path.insert(0,tuhi)
from tuhi.protocol import StrokeFile
random.seed(4)
u16=lambda v:[v&255,v>>8]
cases=[]
for c in range(400):
    d=[0x62,0x38,0x62,0x74]
    for s in range(random.randint(1,12)):
        d+=([0x3f,0xff,0xee,0xee,1,2,3] if s==0 else [0xff,0xff,0xee,0xee,1,2,3,0,0])
        x,y,p=random.randint(3000,18000),random.randint(1500,13000),random.randint(50,900)
        d+=[0xff,0xff,0xff]+u16(x)+u16(y)+u16(p)
        for k in range(random.randint(1,60)):
            m=0;b=[]
            for sh,hi in ((2,21000),(4,14800),(6,1023)):
                r=random.random()
                if r<.45: m|=2<<sh; b.append(random.choice([1,2,3,255,254,253]))
                elif r<.6: m|=3<<sh; b+=u16(random.randint(0,hi))
            if random.random()<.1: d+=[m|3,0xff,0xff]+b
            elif random.random()<.05: d+=[0x3f,0xdd,0xdd,1,0,0,0]
            else: d+=[m]+b
        d+=[0xfc]+[0xff]*6
    d+=[0xff]*9
    f=StrokeFile(d)
    cases.append(dict(raw=d,strokes=[[[q.x,q.y,q.p] for q in s.points] for s in f.strokes]))
# Tuhi's own real recordings
import re
src=open(tuhi+'/test/test_strokes.py').read()
for b in re.findall(r"data = '''(.*?)'''",src,re.S):
    d=[int(x,16) for x in b.split()]
    f=StrokeFile(d); cases.append(dict(raw=d,strokes=[[[q.x,q.y,q.p] for q in s.points] for s in f.strokes]))
json.dump(cases,open(sys.argv[2],'w'));print(len(cases))
