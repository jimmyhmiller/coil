#!/usr/bin/env python3
"""Random Coil programs through the native backend's optimizer and LLVM.

    scripts/native-backend/random-programs.py COMPILER [--kind KIND]... [--seeds A-B] [--jobs N] [--keep DIR]

Each program is built by `--backend native -O0`, by `--backend native -O2
--release` and by LLVM, run, and must print the same from all three. KIND:

  general  nested loops over arrays, branches, integers of every width
  loops    one loop each, of a length only the caller knows: what is done by
           vectors, with sums, conditions, steps, arrays that overlap, floats
  enums    a `match` over a sum against a search of a constant table

The same seed gives the same program. One that differs is kept, with what was
built of it, in DIR/KIND-SEED (default build/random-programs), and the exit
status is 1. A local tool: not part of a test tier.
"""
import argparse
import random
import shutil
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

# ---- general ----

T=['i8','u8','i16','u16','i32','u32','i64','u64']
B=dict(i8=8,u8=8,i16=16,u16=16,i32=32,u32=32,i64=64,u64=64)
def lit(r,t):
    b=B[t]
    v=r.choice([0,1,2,3,4,5,7,8,9,12,15,16,31,63,100,127,r.randrange(0,256),r.randrange(0,1<<(b-1)),(1<<(b-1))-1])
    v%=(1<<(b-1))
    if t[0]=='i' and r.random()<.3: v=-v
    return f'(: {v} {t})'
class G:
    def __init__(s,r): s.r=r; s.n=0
    def name(s,p): s.n+=1; return f'{p}{s.n}'
    def val(s,env,t,d):
        r=s.r; vs=[n for n,x in env['v'].items() if x==t]
        if d<=0 or r.random()<.2: return r.choice(vs) if vs and r.random()<.8 else lit(r,t)
        k=r.random()
        if k<.42: return f"({r.choice(['+','-','*','&','|','^','+','-'])} {s.val(env,t,d-1)} {s.val(env,t,d-1)})"
        if k<.52: return f"({r.choice(['<<','>>'])} {s.val(env,t,d-1)} (: {r.randrange(0,B[t])} {t}))"
        if k<.58: return f"({r.choice(['/','%'])} {s.val(env,t,d-1)} (: {r.choice([1,2,3,4,5,7,8,10,16,100])} {t}))"
        if k<.72: return f"(if {s.cond(env,d-1)} {s.val(env,t,d-1)} {s.val(env,t,d-1)})"
        if k<.84: u=r.choice(T); return f"(cast {t} {s.val(env,u,d-1)})"
        a=[(n,x) for n,x in env['a'].items()]
        if a:
            n,(x,l)=r.choice(a); return f"(cast {t} (load (index {n} {s.idx(env,l,d-1)})))"
        return lit(r,t)
    def idx(s,env,l,d):
        r=s.r; i=[n for n,m in env['i'].items() if m<=l]
        if i and r.random()<.75: return r.choice(i)
        if r.random()<.4: return str(r.randrange(l))
        return f"(& {s.val(env,'i64',min(d,1))} {l-1})"
    def cond(s,env,d):
        r=s.r; k=r.random()
        if d>0 and k<.2: return f"({r.choice(['and','or'])} {s.cond(env,d-1)} {s.cond(env,d-1)})"
        if d>0 and k<.28: return f"(not {s.cond(env,d-1)})"
        if d>0 and k<.38: return f"({r.choice(['=','!='])} {s.cond(env,d-1)} {s.cond(env,d-1)})"
        if d>0 and k<.5 and env['a']:
            n,(x,l)=r.choice(list(env['a'].items())); return f"({s.finder(x)} {n} {r.choice([l,l,l//2,3,2])} {s.val(env,x,d-1)})"
        if d>0 and k<.58:
            t='i32'; p=[r.choice(['true','false']) for _ in range(5)]
            return f"(sw{r.randrange(3)} {s.val(env,'i32',d-1)})"
        t=r.choice(T); return f"({r.choice(['=','!=','<','<=','>','>='])} {s.val(env,t,d-1)} {s.val(env,t,d-1)})"
    def finder(s,t): return 'find-'+t
    def stmt(s,env,d,ind):
        r=s.r; k=r.random(); sp=' '*ind
        ms=list(env['m'].items())
        if k<.4 and ms: n,t=r.choice(ms); return f"{sp}(set! {n} {s.val(env,t,2)})"
        if k<.62 and env['a']:
            n,(x,l)=r.choice(list(env['a'].items())); return f"{sp}(store! (index {n} {s.idx(env,l,1)}) {s.val(env,x,2)})"
        if k<.78 or d<=0: return f"{sp}(when {s.cond(env,2)}\n{s.body(env,max(d-1,0),ind+2,r.randrange(1,3))})"
        i=s.name('i'); l=r.choice([2,3,4,7,8,15,16])
        e={'v':dict(env['v'],**{i:'i64'}),'m':env['m'],'a':env['a'],'i':dict(env['i'],**{i:l})}
        hi=str(l) if r.random()<.7 else f"(& {s.val(env,'i64',1)} {l-1 if (l&(l-1))==0 else 1})"
        if r.random()<.2 and ms:
            n,t=r.choice(ms); br=f"\n{sp}    (when {s.cond(e,1)} (break))"
        else: br=''
        return f"{sp}(for [{i} (range 0 {hi})]{br}\n{s.body(e,d-1,ind+2,r.randrange(1,4))})"
    def body(s,env,d,ind,n): return '\n'.join(s.stmt(env,d,ind) for _ in range(n))
    def fn(s,k):
        r=s.r; ps=[(f'p{i}',r.choice(T)) for i in range(r.randrange(1,4))]; arrs=[(f'a{i}',r.choice(T)) for i in range(r.randrange(1,4))]
        env={'v':dict(ps),'m':{},'a':{n:(t,16) for n,t in arrs},'i':{}}
        lets=[]
        for i in range(r.randrange(2,5)):
            t=r.choice(T); n=f'v{i}'; lets.append(f"(mut {n}) {s.val(env,t,1)}"); env['v'][n]=t; env['m'][n]=t
        sig=' '.join(f'({n} (ptr {t}))' for n,t in arrs)+' '+' '.join(f'({n} {t})' for n,t in ps)
        b=s.body(env,3,4,r.randrange(2,5))
        ret=' '.join(f'(cast u64 {n})' for n in env['m']); e=f'(: 17 u64)'
        for n in env['m']: e=f'(+ (* {e} (: 31 u64)) (cast u64 {n}))'
        c=f"(if {s.cond(env,2)} (: 1 u64) (: 0 u64))"
        return f"(defn f{k} :inline (Never) [{sig}] (-> u64)\n  (let [{(chr(10)+'        ').join(lets)}]\n{b}\n    (+ {e} {c})))",ps,arrs
def general(seed):
    r=random.Random(seed); g=G(r); o=[f'(module fz)\n(import "coil.primitive" :as primitive)']
    for t in T: o.append(f"(defn find-{t} [(p (ptr {t})) (n i64) (w {t})] (-> bool)\n  (block :found (for [i (range 0 n)] (when (= (load (index p i)) w) (return-from :found true))) false))")
    for k in range(3): o.append(f"(defn sw{k} [(x i32)] (-> bool) (cond "+' '.join(f"(= x {i}) {r.choice(['true','false'])}" for i in range(r.randrange(3,7)))+" :else "+r.choice(['true','false'])+"))")
    main=[]
    fs=[g.fn(k) for k in range(5)]
    for k,(t,ps,arrs) in enumerate(fs):
        o.append(t)
        lets=' '.join(f"(mut x{i}) (: [{' '.join(str(r.choice([0,1,2,3,4,5,r.randrange(0,100)])) for _ in range(16))}] (array {t} 16))" for i,(n,t) in enumerate(arrs))
        calls=[]
        for c in range(6): calls.append(f"      (println \"{k}.{c} {{}}\" (f{k} {' '.join(f'(cast (ptr {t}) (mut x{i}))' for i,(n,t) in enumerate(arrs))} {' '.join(lit(r,t) for n,t in ps)}))")
        sums='\n'.join(f"      (let [(mut h) (: 7 u64)] (for [j (range 0 16)] (set! h (+ (* h (: 33 u64)) (cast u64 (load (index (cast (ptr {t}) (mut x{i})) j)))))) (println \"{k}.x{i} {{}}\" h))" for i,(n,t) in enumerate(arrs))
        main.append(f"    (let [{lets}]\n"+'\n'.join(calls)+'\n'+sums+')')
    o.append("(defn main [] (-> i64)\n  (do\n"+'\n'.join(main)+"\n    0))")
    return '\n'.join(o)+'\n'


# ---- loops ----

F=['f32','f64']
def el(r,t,vs,d):
    # an element-wise expression of type t over names vs {name:type}
    same=[n for n,x in vs.items() if x==t]
    if d<=0 or r.random()<.2:
        if same and r.random()<.8: return r.choice(same)
        if t in F: return f"(: {r.choice(['0.0','1.0','0.5','2.0','3.25','-1.5','100.0'])} {t})"
        return lit(r,t)
    k=r.random(); a=lambda: el(r,t,vs,d-1)
    if t in F:
        if k<.6: return f"({r.choice(['+','-','*'])} {a()} {a()})"
        if k<.8: return f"(if {cd(r,vs,d-1)} {a()} {a()})"
        o=[x for x in vs.values() if x not in F]
        if k<.9 and o: return f"(cast {t} {el(r,r.choice(o),vs,d-1)})"
        return f"(/ {a()} (: 2.0 {t}))"
    if k<.5: return f"({r.choice(['+','-','*','&','|','^'])} {a()} {a()})"
    if k<.6: return f"({r.choice(['<<','>>'])} {a()} (: {r.randrange(B[t])} {t}))"
    if k<.75: return f"(if {cd(r,vs,d-1)} {a()} {a()})"
    if k<.9:
        u=r.choice([x for x in vs.values() if x not in F] or T); return f"(cast {t} {el(r,u,vs,d-1)})"
    return f"({r.choice(['/','%'])} {a()} (: {r.choice([2,3,4,7,8,10,16,100])} {t}))"
def cd(r,vs,d):
    if d>0 and r.random()<.25: return f"({r.choice(['and','or','=','!='])} {cd(r,vs,d-1)} {cd(r,vs,d-1)})"
    t=r.choice(list(vs.values())); return f"({r.choice(['=','!=','<','<=','>','>='])} {el(r,t,vs,d-1)} {el(r,t,vs,d-1)})"
def loop(r,k):
    ts=T+F if r.random()<.5 else [r.choice(T),r.choice(T+F)]
    na=r.randrange(1,4); at=[r.choice(ts) for _ in range(na)]
    if r.random()<.5: at=[at[0]]*na
    p0=r.choice(at+T); kind=r.random()
    step=r.choice([1,1,1,1,2,3]); off=[r.choice([0,0,0,0,1,2]) for _ in at]; rev=r.random()<.2
    idx=lambda i:f"(index a{i} (+ (* {('i' if not rev else '(- (- n 1) i)')} {step}) {off[i]}))" if (step>1 or off[i] or rev) else f"(index a{i} i)"
    vs={f'e{i}':t for i,t in enumerate(at)}; vs['p']=p0
    ld=' '.join(f"e{i} (load {idx(i)})" for i in range(na))
    sig=' '.join(f'(a{i} (ptr {t}))' for i,t in enumerate(at))+f' (n i64) (p {p0})'
    h=f"(defn g{k} :inline (Never) [{sig}]"
    if kind<.35: # map, perhaps under a condition
        d=r.randrange(na); st=f"(store! {idx(d)} {el(r,at[d],vs,3)})"
        if r.random()<.35: st=f"(when {cd(r,vs,2)} {st})"
        if r.random()<.25: e=r.randrange(na); st+=f" (store! {idx(e)} {el(r,at[e],vs,2)})"
        return h+f" (-> u64)\n  (do (for [i (range 0 n)] (let [{ld}] {st})) (: 0 u64)))",at,p0
    if kind<.7: # reductions
        n=r.randrange(1,4); rt=[r.choice([x for x in at+[r.choice(T)]]) for _ in range(n)]
        acc=' '.join(f"(mut s{j}) {el(r,t,{'p':p0},1)}" for j,t in enumerate(rt)); ups=[]
        for j,t in enumerate(rt):
            x=el(r,t,vs,2); q=r.random()
            if t in F: u=f"(set! s{j} (+ s{j} {x}))"
            elif q<.55: u=f"(set! s{j} ({r.choice(['+','+','-','*','&','|','^'])} s{j} {x}))"
            elif q<.8: u=f"(when ({r.choice(['<','>','<=','>='])} {x} s{j}) (set! s{j} {x}))"
            else: u=f"(set! s{j} {x})"
            if r.random()<.35: u=f"(when {cd(r,vs,2)} {u})"
            ups.append(u)
        if r.random()<.2: ups.append(f"(when {cd(r,vs,1)} (break))")
        res='(: 3 u64)'
        for j,t in enumerate(rt): res=f"(+ (* {res} (: 31 u64)) {bits(f's{j}',t)})"
        return h+f" (-> u64)\n  (let [{acc}] (for [i (range 0 n)] (let [{ld}] {' '.join(ups)})) {res}))",at,p0
    if kind<.85: # searches
        return h+f" (-> u64)\n  (block :f (for [i (range 0 n)] (let [{ld}] (when {cd(r,vs,2)} (return-from :f (cast u64 {r.choice(['i','(+ i 1)','(* i 3)'])}))))) (: {r.choice([0,77])} u64)))",at,p0
    # a search of a constant table against a switch
    t=r.choice(['i32','u8','i64','i16']); m=r.randrange(2,7); tab=[r.randrange(0,8) for _ in range(m)]; sw=r.sample(range(8),r.randrange(2,7))
    arms=' '.join(f"(= w (: {x} {t})) {r.choice(['true','false'])}" for x in sw)
    src='(cast '+t+' '+('e0' if at[0] not in F else 'i')+')'
    return f"(def tab{k} [(: {tab[0]} {t}) {' '.join(map(str,tab[1:]))}])\n"+h+f''' (-> u64)
  (let [(mut c) (: 0 u64)]
    (for [i (range 0 n)] (let [{ld} w (& {src} (: 7 {t}))
        one (cond {arms} :else {r.choice(['true','false'])})
        two (block :f (for [j (range 0 {m})] (when (= (get tab{k} j) w) (return-from :f true))) false)]
      (set! c (+ (* c (: 3 u64)) (if ({r.choice(['=','!=','and','or'])} one two) (: 1 u64) (: 0 u64))))))
    c))''',at,p0
def bits(x,t):
    return f"(cast u64 {x})" if t not in F else f"(bits-{t} {x})"
def loops(seed):
    r=random.Random(seed*7919+1); o=['(module fz)\n(import "coil.primitive" :as primitive)\n(defn bits-f32 :inline (Never) [(x f32)] (-> u64) (let [(mut y) x] (if (!= x x) (: 99 u64) (cast u64 (load (cast (ptr u32) (mut y)))))))\n(defn bits-f64 :inline (Never) [(x f64)] (-> u64) (let [(mut y) x] (if (!= x x) (: 99 u64) (load (cast (ptr u64) (mut y))))))']; main=[]
    for k in range(8):
        t,at,p0=loop(r,k); o.append(t)
        N=160; b=[]
        lets=' '.join(f"(mut x{i}) (: (zeroed (array {t} {N})) (array {t} {N}))" for i,t in enumerate(at))
        fill=' '.join(f"(for [i (range 0 {N})] (store! (index (cast (ptr {t}) (mut x{i})) i) (cast {t} (% (* (+ i {r.randrange(1,9)}) {r.choice([1,3,7,13,37])}) {r.choice([2,5,11,100,127])}))))" for i,t in enumerate(at))
        for n in [0,1,2,3,7,8,9,15,16,17,31,33,40,r.randrange(0,50)]:
            ps=[]
            for i,t in enumerate(at):
                j=i
                if i>0 and at[0]==t and r.random()<.3: j=0  # overlapping
                ps.append(f"(index (cast (ptr {t}) (mut x{j})) {r.choice([0,0,1,2,3,4,8])})")
            p=f"(: {r.choice(['1.5','-2.0','0.0'])} {p0})" if p0 in F else lit(r,p0)
            b.append(f'(println "{k} {n} {{}}" (g{k} {" ".join(ps)} {n} {p}))')
        for i,t in enumerate(at): b.append(f'(let [(mut h) (: 7 u64)] (for [j (range 0 {N})] (set! h (+ (* h (: 33 u64)) {bits(f"(load (index (cast (ptr {t}) (mut x{i})) j))",t)}))) (println "{k} x{i} {{}}" h))')
        o.append(f"(defn m{k} :inline (Never) [] (-> void)\n  (let [{lets}]\n  {fill}\n  "+'\n  '.join(b)+'))'); main.append(f'(m{k})')
    o.append("(defn main [] (-> i64) (do "+' '.join(main)+" 0))")
    return '\n'.join(o)+'\n'


# ---- enums ----

def enums(seed):
    r=random.Random(seed*31+5); o=['(module fz)\n(import "coil.slice" :use [subslice])']; main=[]
    for k in range(6):
        n=r.randrange(2,12); V=[f'E{k}x{i}' for i in range(n)]
        o.append(f"(defsum E{k} "+' '.join(f'({v})' for v in V)+f")\n(derive Eq E{k})")
        m=r.randrange(1,9); o.append(f"(def t{k} ["+' '.join(f'({r.choice(V)})' for _ in range(m))+"])\n(def all%d [%s])"%(k,' '.join(f'({v})' for v in V)))
        res=r.choice(['bool','i32','i64','u8'])
        val=(lambda: r.choice(['true','false'])) if res=='bool' else (lambda: f"(: {r.choice([0,1,2,3,4,7,9,100,r.randrange(0,120)])} {res})")
        for f in 'ab':
            arms=list(V); cut=r.randrange(1,n+1); body=' '.join(f"({v} [] {val()})" for v in arms[:cut])+('' if cut==n else f" (_ {val()})")
            o.append(f"(defn {f}{k} [(e E{k})] (-> {res}) (match e {body}))")
        o.append(f"(defn in{k} [(s (slice E{k})) (w E{k})] (-> bool) (block :f (for [x s] (when (= x w) (return-from :f true))) false))")
        o.append(f"(defn at{k} [(s (slice E{k})) (w E{k})] (-> i64) (block :f (for [i (range 0 (len s))] (when (= (get s i) w) (return-from :f i))) -1))")
        lo=r.randrange(0,m); hi=r.randrange(lo,m+1)
        sl=r.choice([f't{k}',f'(subslice t{k} {lo} {hi})'])
        def b(d=1):
            q=r.random(); e=lambda: r.choice(['(load e)','(load e)','(load g)'])
            if d>0 and q<.5: return f"({r.choice(['=','!=','and','or','=','!='])} {b(d-1)} {b(d-1)})"
            if q<.65: return f"(in{k} {sl} {e()})"
            if q<.72: return f"({r.choice(['>=','<','='])} (at{k} {sl} {e()}) {r.randrange(0,3)})"
            if res=='bool': return f"({r.choice('ab')}{k} {e()})"
            return f"({r.choice(['=','<','!='])} ({r.choice('ab')}{k} {e()}) {r.choice([val(),f'(a{k} {e()})'])})"
        o.append(f"(defn q{k} :inline (Never) [(e (ref E{k})) (g (ref E{k}))] (-> i64) (if {b(2)} {r.choice(['1',f'(at{k} {sl} (load e))'])} {r.choice(['0',f'(at{k} {sl} (load g))'])}))")
        o.append(f"(defn r{k} :inline (Never) [(e (ref E{k})) (g (ref E{k}))] (-> bool) {b(2)})")
        main.append(f'(for [(ref e) all{k}] (for [(ref g) all{k}] (print "{{}}{{}} " (q{k} e g) (if (r{k} e g) 1 0)))) (println "")')
    o.append("(defn main [] (-> i64) (do "+'\n  '.join(main)+" 0))"); return '\n'.join(o)+'\n'


KINDS = {"general": general, "loops": loops, "enums": enums}
BUILDS = [("native-O0", ["--backend", "native", "-O0"]),
          ("native-O2", ["--backend", "native", "-O2", "--release"]),
          ("llvm", ["--backend", "llvm", "-O1"])]


def check(compiler, kind, seed, keep):
    """None, or what went wrong with the program of SEED."""
    work = keep / f"{kind}-{seed}"
    work.mkdir(parents=True, exist_ok=True)
    (work / "program.coil").write_text(KINDS[kind](seed))
    said = {}
    for name, flags in BUILDS:
        try:
            built = subprocess.run([compiler, "build", *flags, "program.coil", "-o", name],
                                   cwd=work, capture_output=True, text=True, timeout=120)
            if built.returncode:
                return f"{name} does not compile it: {(built.stdout + built.stderr)[:300]}"
            ran = subprocess.run(["./" + name], cwd=work, capture_output=True, timeout=20)
            said[name] = (ran.returncode, ran.stdout)
        except subprocess.TimeoutExpired:
            said[name] = "timed out"
    wrong = [name for name in said if said[name] != said["llvm"]]
    if wrong:
        return f"{' and '.join(wrong)} not as LLVM"
    shutil.rmtree(work)
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("compiler")
    parser.add_argument("--kind", action="append", choices=list(KINDS))
    parser.add_argument("--seeds", default="0-500", metavar="A-B", help="from A up to, not including, B")
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("--keep", type=Path, default=ROOT / "build/random-programs")
    options = parser.parse_args()
    compiler = str(Path(options.compiler).resolve())
    first, last = map(int, options.seeds.split("-"))
    wrong = 0
    with ThreadPoolExecutor(options.jobs) as pool:
        for kind in options.kind or KINDS:
            seeds = range(first, last)
            for seed, said in zip(seeds, pool.map(lambda s: check(compiler, kind, s, options.keep), seeds)):
                if said:
                    wrong += 1
                    print(f"FAIL {kind}-{seed}: {said}", flush=True)
            print(f"{kind}: {len(seeds)} programs", flush=True)
    print(f"random-programs: {'PASS' if not wrong else f'{wrong} FAILED'}")
    return 1 if wrong else 0


if __name__ == "__main__":
    sys.exit(main())
