import json,lzma,struct,glob,datetime as dt,statistics as st
U=dt.timezone.utc
def hist():
    d={}
    for l in open('hist/XAU_1h.jsonl'):
        x=json.loads(l); d[int(dt.datetime.strptime(x['Date'],'%Y.%m.%d %H:%M').replace(tzinfo=U).timestamp())]=(x['Open'],x['High'],x['Low'],x['Close'])
    return [(t,*d[t]) for t in sorted(d) if t<1742601600]   # file has multi-week holes after 21 Mar 2025; do not trade across them
def run(b,risk=.005,spread=.30,swap=0.,fa=9,sl=21,k=3.,t0=None,t1=None,side=1,relspread=None,maxspread=.10,halt=.10):
    """same filters as the bot: no entry if spread > maxspread*ATR; permanent halt. relspread: cost as share of ATR instead of dollars.
    fractional size, SMA ATR (as MT5 iATR), fresh cross, next-open fill, gap-aware stop. returns per-trade R and equity stats"""
    eq=pk=1.;dd=0;skip=0;hd=None;sp=spread;f=s=b[0][4];trs=[];pos=None;act=None;R=[];peakday=None;mon={}
    for i in range(1,len(b)):
        t,o,h,l,c=b[i]; live=(t0 or 0)<=t<(t1 or 9e12)
        def shut(px):
            nonlocal eq,pos
            u,e,_,tt,rk=pos; p=u*side*(px-e)-u*e*swap*(t-tt)/86400/365; eq+=p; R.append(p/rk); pos=None
        if act=='in' and not pos and live and not hd:
            at=st.fmean(trs[-14:]); sp=spread if relspread is None else relspread*at
            if sp>maxspread*at: skip+=1; act=None
        if act=='in' and not pos and live and not hd:
            d=k*at; rk=eq*risk; e=o+side*sp; pos=(min(rk/d,2*eq/o),e,e-side*d,t,rk)
        elif act=='out' and pos: shut(o)
        if pos and (l<=pos[2] if side>0 else h+sp>=pos[2]): shut(min(o,pos[2]) if side>0 else max(o+sp,pos[2]))
        m=eq+(pos[0]*side*(c-pos[1]) if pos else 0); pk=max(pk,m);dd=max(dd,1-m/pk)
        if live and halt and not hd and 1-m/pk>=halt: hd=dt.datetime.fromtimestamp(t,U).strftime('%Y-%m'); act='out'
        if live: mon[dt.datetime.fromtimestamp(t,U).strftime('%Y')]=m
        trs.append(max(h,b[i-1][4])-min(l,b[i-1][4])); trs=trs[-14:]
        was=f>s; f+=(c-f)*2/(fa+1); s+=(c-s)*2/(sl+1); now=f>s
        act='out' if hd else None if i<100 else ('in' if now==(side>0) else 'out') if now!=was else None
    if pos: shut(b[-1][4])
    w=sum(x for x in R if x>0);L=-sum(x for x in R if x<0)
    a=max(t0 or 0,b[100][0]);z=min(t1 or 9e12,b[-1][0]);y=(z-a)/86400/365.25
    tst=st.mean(R)/st.stdev(R)*len(R)**.5
    return dict(n=len(R),skip=skip,halt=hd,pf=round(w/L,2),avgR=round(st.mean(R),3),t=round(tst,1),cagr=round((eq**(1/y)-1)*100,1),dd=round(dd*100,1),win=round(100*sum(x>0 for x in R)/len(R))),mon
def ts(y,m=1): return dt.datetime(y,m,1,tzinfo=U).timestamp()
def px(b,t): return min(b,key=lambda x:abs(x[0]-t))[4]
if __name__=='__main__':
    b=hist(); gaps=[(dt.datetime.fromtimestamp(p[0],U).date(),round((q[0]-p[0])/86400,1)) for p,q in zip(b,b[1:]) if q[0]-p[0]>4.5*86400]
    print('bars',len(b),'gaps>4.5d',gaps[-12:],'n',len(gaps)); H={x[0]:x for x in b}
    # independent check vs Dukascopy bid candles, best hour offset
    for fn in sorted(glob.glob('duka/cache/XAUUSD_2006_0[1-4]_BID.bi5')):
        y,m=map(int,fn.split('_')[1:3]); B=int(ts(y,m)); d=[(B+t,c/1000) for t,o,c,l,h,v in struct.iter_unpack('>5if',lzma.decompress(open(fn,'rb').read())) if v>0]
        best=min(((st.median(abs(H[t+o*3600][4]-c) for t,c in d if t+o*3600 in H),o) for o in range(-3,5))); print('duka',y,m,'median |diff| $%.2f at offset %dh'%best,len(d))
    P=((2005,2012),(2012,2020),(2020,2024),(2012,2024),(2005,2024),(2024,2025.22))
    def show(nm,**k):
        print('\n'+nm)
        for a,z in P: print(' ',a,z,run(b,t0=ts(a),t1=ts(int(z)) if z==int(z) else None,risk=.0025,**k)[0])
    show('A. research rule only: $0.30 spread, no filter, no halt',maxspread=9,halt=0)
    show('B. the bot as built: $0.30 spread, spread filter, 10% halt')
    show('C. as built, $0.20 spread',spread=.2)
    show("D. today's cost level: spread = 2% of ATR (about $0.35 at ATR $17)",relspread=.02)
    show('E. pessimistic: 5% of ATR plus 4%/yr financing',relspread=.05,swap=.04)
    last=[max(y[2],x[4])-min(y[3],x[4]) for x,y in zip(b,b[1:])][-480:]; print('\nATR early 2025 $%.1f'%st.fmean(last))
