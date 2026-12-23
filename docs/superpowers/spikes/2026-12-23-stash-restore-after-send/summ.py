import re,glob,os,sys
base=os.path.dirname(os.path.abspath(__file__))
order=[l.split('|')[0] for l in open(base+'/cases.txt')]
for v in ('2.1.353','2.1.357'):
    print('###',v)
    for n in order:
        p=f'{base}/out-{v}/{n}.log'
        if not os.path.exists(p): continue
        reps=re.split(r'(?m)^(?=== )',open(p).read())[1:]
        out=[];esc=[]
        for r in reps:
            lines=r.split('\n'); after=False; t=None; last=None
            for l in lines:
                if 'MARK Enter /' in l or ('MARK Enter plain' in l) or ('MARK Enter ' in l and not after): after=True; continue
                if not after: continue
                if 'MARK settled' in l: break
                m=re.match(r'\s+\+\s*([\d.]+) MARK (Esc|Enter in dialog)',l)
                if m: last=float(m[1])
                m=re.match(r'\s+\+\s*([\d.]+) box=\[STASH',l)
                if m: t=float(m[1]); break
            out.append('-' if t is None else f'{t:.2f}'+(f'(+{t-last:.2f} after close key)' if last else ''))
        ok=sum('restored=True' in r.split('\n')[0] for r in reps)
        print(f'| {n} | {reps[0].split(" rep ")[0][3:]} | {ok}/{len(reps)} | {", ".join(out)} |')
