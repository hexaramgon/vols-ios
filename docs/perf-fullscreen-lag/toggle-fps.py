import sys
pre=sys.argv[1]
L=open(pre+'.txt').read().split('\n'); w,h=map(int,L[0].split()); ts=[float(x) for x in L[1:] if x]
raw=open(pre+'.raw','rb').read(); n=min(len(ts),len(raw)//(w*h))
def diff(i):
    a=raw[(i-1)*w*h:i*w*h]; b=raw[i*w*h:(i+1)*w*h]; s=0;c=0
    for k in range(0,w*h,5): s+=abs(a[k]-b[k]); c+=1
    return s/c
d=[0]+[diff(i) for i in range(1,n)]
dt=[0]+[(ts[i]-ts[i-1])*1000 for i in range(1,n)]
segs=[];cur=None;hole=0
for i in range(1,n):
    if d[i]>1.2:
        if cur is None: cur=[i,i]
        cur[1]=i; hole=0
    elif cur is not None:
        hole+=1
        if hole>4: segs.append(cur); cur=None
if cur: segs.append(cur)
out=[]
for a,b in segs:
    dur=(ts[b]-ts[a])*1000
    if not (220<dur<360): continue
    frames=b-a+1
    fps=(frames-1)/dur*1000
    out.append((ts[a]-ts[0],fps))
s30=sum(1 for t,f in out if f<40); s60=sum(1 for t,f in out if f>=52); mid=len(out)-s30-s60
print(f'{pre:14s} toggles {len(out):2d}:  60fps {s60:2d}   30fps {s30:2d}   mixed {mid:2d}   | '+' '.join(f'{f:.0f}' for t,f in out))
