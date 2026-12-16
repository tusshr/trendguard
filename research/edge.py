"""Is it timing or just gold exposure? And does ONE pre-declared filter (close > 200-day mean, i.e. 200*23 H1 bars) help?"""
import random,statistics as st,datetime as dt
from long import hist,run,ts,U
b=hist(); c=[x[4] for x in b]
# --- timing test: exposure series of the raw rule, unit size in vol-scaled return space
f=s=c[0];w=[0]*len(b);trs=[b[0][2]-b[0][3]]*14
for i in range(1,len(b)-1):
    trs=trs[1:]+[max(b[i][2],c[i-1])-min(b[i][3],c[i-1])]
    f+=(c[i]-f)/5;s+=(c[i]-s)/11;w[i+1]=(f>s)
    b[i]=b[i]+(st.fmean(trs),)
I=[i for i in range(200,len(b)-1) if ts(2005)<=b[i][0]<ts(2024)]
r=[(c[i]-c[i-1])/max(b[i-1][5] if len(b[i-1])>5 else 1,.05) for i in I]; e=[w[i] for i in I]; n=len(r)
real=sum(x for x,k in zip(r,e) if k)/n; rng=random.Random(1); null=[]
pre=e+e
for _ in range(2000):
    o=rng.randrange(500,n-500); null.append(sum(x for x,k in zip(r,pre[o:o+n]) if k)/n)
print(f'in market {sum(e)/n:.0%}; real/bar {real:.5f}; same exposure at random times mean {st.mean(null):.5f}; p={(1+sum(x>=real for x in null))/2001:.4f}')
# --- 200-day filter by making blocked bars non-entries
def filt(b,N=200*23):
    out=[];q=0.;cs=[x[4] for x in b]
    for i,x in enumerate(cs):
        q+=x; 
        if i>=N:q-=cs[i-N]
        out.append(i>=N and x>q/N)
    return out
import long
src=open('long.py').read().replace("act=None if i<100 else ('in' if now==(side>0) else 'out') if now!=was else None","act=None if i<100 else ('in' if now==(side>0) else 'out') if now!=was else None\n        if act=='in' and OK is not None and not OK[i]: act=None")
g={'__name__':'x'};exec(src,g); bb=g['hist']()
for nm,ok in (('frozen v1',None),('v1 + 200d filter',filt(bb))):
    g['OK']=ok; print('\n'+nm)
    for a,z in ((2005,2016),(2016,2024),(2012,2016),(2005,2024),(2024,2026)):
        for k in (.005,.0025): print(' ',a,z,'risk',k,g['run'](bb,t0=ts(a),t1=ts(z),risk=k,maxspread=9,halt=0)[0])
    print('   double spread 2005-2023',g['run'](bb,t0=ts(2005),t1=ts(2024),spread=.6,maxspread=9,halt=0)[0])
    _,m=g['run'](bb,t0=ts(2005),t1=ts(2026),maxspread=9,halt=0); p=1;o=[]
    for y,v in m.items(): o.append(f'{y}:{(v/p-1)*100:+.0f}%');p=v
    print('  ',' '.join(o))
