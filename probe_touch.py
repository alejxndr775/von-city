import json, math
d=json.load(open('detroit_downtown.json'))
roads=d['roads']
# replicate sample_curve for sharp roads: straight resample at 120
def sample_sharp(pts, step=120.0):
    out=[]
    for i in range(len(pts)-1):
        a=pts[i]; b=pts[i+1]
        dist=math.hypot(b[0]-a[0],b[1]-a[1])
        divs=max(2,int(math.ceil(dist/max(step,1.0))))
        for j in range(divs+1):
            if j==0 and i>0: continue
            t=j/divs
            out.append([a[0]+(b[0]-a[0])*t, a[1]+(b[1]-a[1])*t])
    return out
polys=[sample_sharp(r['points']) for r in roads]
# build segment list
segs=[]
for ri,pts in enumerate(polys):
    for i in range(len(pts)-1):
        segs.append((pts[i],pts[i+1],ri))
def seg_int(p1,p2,p3,p4):
    d_=(p2[0]-p1[0])*(p4[1]-p3[1])-(p2[1]-p1[1])*(p4[0]-p3[0])
    if abs(d_)<1e-9: return None
    t=((p3[0]-p1[0])*(p4[1]-p3[1])-(p3[1]-p1[1])*(p4[0]-p3[0]))/d_
    u=((p3[0]-p1[0])*(p2[1]-p1[1])-(p3[1]-p1[1])*(p2[0]-p1[0]))/d_
    if 0<=t<=1 and 0<=u<=1:
        return (p1[0]+(p2[0]-p1[0])*t, p1[1]+(p2[1]-p1[1])*t, t, u)
    return None
# check first 200 roads pairs for endpoint-touch intersections
import collections
touch=0; cross=0; touch_end=0
examples=[]
for i in range(min(400,len(segs))):
    a,b,ri=segs[i]
    for j in range(i+1,min(i+2000,len(segs))):
        c,e,rj=segs[j]
        if ri==rj: continue
        h=seg_int(a,b,c,e)
        if h:
            x,y,t,u=h
            cross+=1
            # endpoint touch?
            if min(t,1-t)<0.01 or min(u,1-u)<0.01:
                touch+=1
                # both endpoints?
                da=min(math.hypot(x-p[0],y-p[1]) for p in (a,b))
                db=min(math.hypot(x-p[0],y-p[1]) for p in (c,e))
print('sample cross',cross,'endpoint-touch',touch)
# Now check OSM ids: do ways that share endpoint have same name? need raw mapping - skip, use geometry: shared original endpoints
orig_endpoints={}
for ri,r in enumerate(roads):
    for p in (r['points'][0], r['points'][-1]):
        key=(round(p[0]),round(p[1]))
        orig_endpoints.setdefault(key,[]).append(ri)
multi=sum(1 for v in orig_endpoints.values() if len(v)>=2)
print('shared original endpoints (1px):',multi,'of',len(orig_endpoints))
# angle at shared endpoints: continuation vs crossing?
import math as m
cont=0; crossn=0
for key, lst in orig_endpoints.items():
    if len(lst)==2:
        r1=roads[lst[0]]; r2=roads[lst[1]]
        # direction away from shared point
        def away(r, key):
            a=r['points'][0]; b=r['points'][-1]
            if abs(a[0]-key[0])<2 and abs(a[1]-key[1])<2:
                q=r['points'][1]
                return (a[0]-q[0], a[1]-q[1])
            else:
                q=r['points'][-2]
                return (b[0]-q[0], b[1]-q[1])
        v1=away(r1,key); v2=away(r2,key)
        n1=m.hypot(*v1); n2=m.hypot(*v2)
        if n1<1e-6 or n2<1e-6: continue
        dot=(v1[0]*v2[0]+v1[1]*v2[1])/n1/n2
        dot=max(-1,min(1,dot))
        ang=m.degrees(m.acos(dot))
        if ang<25: cont+=1
        else: crossn+=1
print('2-way shared endpoints: continuation(<25deg)',cont,'crossing',crossn)
